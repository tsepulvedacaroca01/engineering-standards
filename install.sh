#!/usr/bin/env bash
# Instala y gestiona las skills de engineering-standards para uso multi-agente
# (Antigravity/Gemini, Claude Code, Codex, Cursor y agentes compatibles).
#
# Modos de instalación:
#   --scoped (recomendado/por defecto):
#       Copia todas las skills y perfiles a ~/.agents/standards-store/ y deja en
#       auto-discovery global solo las utilitarias transversales (dev-planning,
#       docx-user-manual). Cada proyecto activa su stack vía .agents/skills.json
#       con `--init-project <ruta> --profile <perfil>`.
#   --global:
#       Instala las 15 skills globalmente en todos los agentes (modo cross-stack).
#
# Otros comandos:
#   --init-project <ruta> --profile <perfil> [--with-claude-links]
#   --install-external <perfil|all>
#   --list-profiles
#   --check
#   --uninstall
#   --all-agents
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SKILLS_SRC="$REPO_DIR/skills"
PROFILES_SRC="$REPO_DIR/profiles"
CANONICAL_DIR="$HOME/.agents/skills"
STORE_DIR="$HOME/.agents/standards-store"
STORE_SKILLS_DIR="$STORE_DIR/skills"
STORE_EXTERNAL_DIR="$STORE_DIR/external-skills"
STORE_PROFILES_DIR="$STORE_DIR/profiles"
MODE_FILE="$HOME/.agents/.engineering-standards-mode"
BIN_DIR="$HOME/.local/bin"

# Skills utilitarias livianas que permanecen activas globalmente incluso en modo --scoped.
GLOBAL_UTILITY_SKILLS=(
  "dev-planning"
  "docx-user-manual"
)

ACTION="install"
INSTALL_MODE=""
ALL_AGENTS=0
PROJECT_DIR=""
PROFILE_NAME=""
WITH_CLAUDE_LINKS=0
EXTERNAL_TARGET=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --check) ACTION="check" ;;
    --uninstall) ACTION="uninstall" ;;
    --list-profiles) ACTION="list-profiles" ;;
    --scoped) INSTALL_MODE="scoped" ;;
    --global) INSTALL_MODE="global" ;;
    --all-agents) ALL_AGENTS=1 ;;
    --with-claude-links) WITH_CLAUDE_LINKS=1 ;;
    --init-project)
      ACTION="init-project"
      PROJECT_DIR="${2:-}"
      shift
      ;;
    --profile)
      PROFILE_NAME="${2:-}"
      shift
      ;;
    --install-external)
      ACTION="install-external"
      EXTERNAL_TARGET="${2:-all}"
      shift
      ;;
    -h|--help)
      sed -n '2,22p' "${BASH_SOURCE[0]}"
      exit 0
      ;;
    *)
      echo "Opción desconocida: $1 (usa --help para ver opciones)" >&2
      exit 1
      ;;
  esac
  shift
done

if [[ -z "$INSTALL_MODE" ]]; then
  if [[ -f "$MODE_FILE" ]]; then
    INSTALL_MODE="$(tr -d '[:space:]' < "$MODE_FILE")"
  else
    INSTALL_MODE="scoped"
  fi
fi

if [[ "$INSTALL_MODE" != "scoped" && "$INSTALL_MODE" != "global" ]]; then
  INSTALL_MODE="scoped"
fi

# Directorios destino de auto-discovery global por agente.
# ~/.gemini/config/skills recibe copias físicas reales para evitar bloqueos de symlink en Antigravity.
SYMLINK_AGENT_DIRS=(
  "$HOME/.claude/skills"
)
COPY_AGENT_DIRS=(
  "$HOME/.gemini/config/skills"
)

if [[ "$ALL_AGENTS" -eq 1 || -d "$HOME/.codex" ]]; then
  SYMLINK_AGENT_DIRS+=("$HOME/.codex/skills")
fi
if [[ "$ALL_AGENTS" -eq 1 || -d "$HOME/.cursor" ]]; then
  SYMLINK_AGENT_DIRS+=("$HOME/.cursor/skills")
fi

is_global_utility() {
  local needle="$1"
  local item
  for item in "${GLOBAL_UTILITY_SKILLS[@]}"; do
    [[ "$item" == "$needle" ]] && return 0
  done
  return 1
}

sync_dir_copy() {
  local src="$1"
  local dst="$2"

  if [[ -L "$dst" ]]; then
    rm -f "$dst"
  fi

  if command -v rsync >/dev/null 2>&1; then
    mkdir -p "$dst"
    rsync -a --delete "$src/" "$dst/"
  else
    rm -rf "$dst"
    mkdir -p "$dst"
    cp -R "$src/." "$dst/"
  fi
}

remove_path() {
  local target="$1"
  if [[ -L "$target" ]]; then
    rm -f "$target"
  elif [[ -d "$target" ]]; then
    rm -rf "$target"
  fi
}

resolve_npx() {
  if command -v npx >/dev/null 2>&1; then
    command -v npx
    return 0
  fi
  local d
  for d in "$HOME/.nvm/versions/node/"*/bin "$HOME/.fnm/node-versions/"*/installation/bin "$HOME/.volta/bin" /usr/local/bin; do
    if [[ -x "$d/npx" ]]; then
      export PATH="$d:$PATH"
      echo "$d/npx"
      return 0
    fi
  done
  return 1
}

if [[ ! -d "$SKILLS_SRC" ]]; then
  echo "Error: no existe $SKILLS_SRC" >&2
  exit 1
fi

skill_names=()
for d in "$SKILLS_SRC"/*/; do
  [[ -f "$d/SKILL.md" ]] || continue
  skill_names+=("$(basename "$d")")
done

if [[ "$ACTION" == "list-profiles" ]]; then
  echo "Perfiles disponibles en $PROFILES_SRC:"
  for f in "$PROFILES_SRC"/*.skills.json; do
    [[ -f "$f" ]] || continue
    echo "  - $(basename "$f" .skills.json)"
  done
  exit 0
fi

if [[ "$ACTION" == "install-external" ]]; then
  if ! resolve_npx >/dev/null 2>&1; then
    echo "Error: no se encontró 'npx' en PATH (instala Node.js/nvm para bajar skills externas)." >&2
    exit 1
  fi
  mkdir -p "$STORE_EXTERNAL_DIR"
  python3 - "$PROFILES_SRC/external-skills.json" "$EXTERNAL_TARGET" "$STORE_EXTERNAL_DIR" <<'PY'
import json
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

manifest_path = Path(sys.argv[1])
target = sys.argv[2]
store_ext = Path(sys.argv[3])

data = json.loads(manifest_path.read_text(encoding="utf-8"))
profiles = data.get("profiles", {})

if target == "all":
    selected_entries = [item for items in profiles.values() for item in items]
elif target in profiles:
    selected_entries = profiles[target]
else:
    available = ", ".join(sorted(profiles.keys()))
    print(f"Error: perfil externo '{target}' no existe. Disponibles: {available}, all", file=sys.stderr)
    sys.exit(1)

# Agrupar por source preservando orden y sin duplicados
by_source: dict[str, list[str]] = {}
seen: set[str] = set()
for item in selected_entries:
    name = item["name"]
    if name in seen:
        continue
    seen.add(name)
    by_source.setdefault(item["source"], []).append(name)

with tempfile.TemporaryDirectory() as tmp:
    tmp_path = Path(tmp)
    for source, names in by_source.items():
        cmd = [
            "npx", "--yes", "skills", "add", source,
            "--skill", *names,
            "-p", "-a", "antigravity", "--copy", "-y",
            "--no-telemetry", "--no-lockfile",
        ]
        print(f"→ Instalando {', '.join(names)} desde {source}...")
        subprocess.run(cmd, cwd=tmp_path, check=True)

    for candidate_root in (tmp_path / ".agents" / "skills", tmp_path / ".agent" / "skills"):
        if not candidate_root.is_dir():
            continue
        for skill_dir in sorted(candidate_root.iterdir()):
            if not (skill_dir / "SKILL.md").is_file():
                continue
            dst = store_ext / skill_dir.name
            if dst.exists() or dst.is_symlink():
                if dst.is_symlink():
                    dst.unlink()
                else:
                    shutil.rmtree(dst)
            shutil.copytree(skill_dir, dst)
            print(f"  [OK] {skill_dir.name} → {dst}")
PY
  exit 0
fi

if [[ "$ACTION" == "init-project" ]]; then
  if [[ -z "$PROJECT_DIR" ]]; then
    echo "Uso: ./install.sh --init-project <ruta-proyecto> [--profile <perfil>] [--with-claude-links]" >&2
    exit 1
  fi
  if [[ ! -d "$PROJECT_DIR" ]]; then
    echo "Error: el directorio de proyecto no existe: $PROJECT_DIR" >&2
    exit 1
  fi

  # Si se omite --profile pero el proyecto ya tiene .agents/skills.json, deducir el perfil heredado
  if [[ -z "$PROFILE_NAME" && -f "$PROJECT_DIR/.agents/skills.json" ]]; then
    PROFILE_NAME="$(python3 - "$PROJECT_DIR/.agents/skills.json" <<'PY'
import json, sys
from pathlib import Path
try:
    data = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
    for item in data.get("inherits", []):
        p = item.get("path", "")
        if p.endswith(".skills.json"):
            print(Path(p).name[:-len(".skills.json")])
            break
except Exception:
    pass
PY
)"
  fi

  if [[ -z "$PROFILE_NAME" ]]; then
    echo "Error: indica --profile <perfil> (usa './install.sh --list-profiles' para ver opciones)." >&2
    exit 1
  fi

  profile_file="$PROFILES_SRC/$PROFILE_NAME.skills.json"
  if [[ ! -f "$profile_file" ]]; then
    echo "Error: perfil '$PROFILE_NAME' no encontrado en $PROFILES_SRC" >&2
    echo "Usa './install.sh --list-profiles' para ver los perfiles disponibles." >&2
    exit 1
  fi

  # Asegurar que el store local exista antes de enlazar un proyecto
  if [[ ! -d "$STORE_PROFILES_DIR" || ! -f "$STORE_PROFILES_DIR/$PROFILE_NAME.skills.json" ]]; then
    "$REPO_DIR/install.sh" --scoped >/dev/null
  fi

  mkdir -p "$PROJECT_DIR/.agents/skills"
  cat > "$PROJECT_DIR/.agents/skills.json" <<EOF
{
  "inherits": [
    {
      "path": "~/.agents/standards-store/profiles/$PROFILE_NAME.skills.json"
    }
  ]
}
EOF
  cat > "$PROJECT_DIR/.agents/.gitignore" <<'EOF'
# Enlaces locales por perfil generados por engineering-standards (install.sh --init-project).
# Mantener .agents/skills.json versionado en git; skills/ se regenera en cada máquina.
skills/
EOF
  echo "  [OK] Creado $PROJECT_DIR/.agents/skills.json y .agents/.gitignore (perfil: $PROFILE_NAME)"

  # Enlazar solo las skills del perfil en <proyecto>/.agents/skills/ (compatible con
  # JetBrains PyCharm/WebStorm/Android Studio, Antigravity, Claude Code, Codex y Cursor).
  python3 - "$profile_file" "$STORE_DIR" "$STORE_SKILLS_DIR" "$STORE_EXTERNAL_DIR" "$PROJECT_DIR/.agents/skills" <<'PY'
import json
import os
import sys
from pathlib import Path

profile = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
store_root = Path(sys.argv[2]).resolve()
store_skills = Path(sys.argv[3])
store_ext = Path(sys.argv[4])
dst_dir = Path(sys.argv[5])

# Limpiar symlinks previos que apuntaban a standards-store (sin tocar skills propias del repo)
for existing in sorted(dst_dir.iterdir()):
    if existing.is_symlink():
        try:
            target = existing.resolve(strict=False)
            if store_root == target or store_root in target.parents:
                existing.unlink()
        except OSError:
            existing.unlink()

linked = []
missing_ext = []
for entry in profile.get("entries", []):
    is_ext = "external-skills" in entry.get("path", "")
    base = store_ext if is_ext else store_skills
    names = entry.get("include_only")
    if names is None:
        names = [p.name for p in sorted(base.iterdir()) if (p / "SKILL.md").is_file()] if base.is_dir() else []
    for name in names:
        src = base / name
        if not (src / "SKILL.md").is_file():
            if is_ext:
                missing_ext.append(name)
            continue
        link = dst_dir / name
        if link.is_symlink():
            link.unlink()
        elif link.exists():
            # Respetar una skill propia del proyecto con el mismo nombre
            continue
        os.symlink(src, link)
        linked.append(name)

print(f"  [OK] Enlazadas {len(linked)} skills en {dst_dir}: {', '.join(linked)}")
if missing_ext:
    print(f"  [INFO] Skills externas opcionales aún no descargadas: {', '.join(missing_ext)}")
PY

  if [[ "$WITH_CLAUDE_LINKS" -eq 1 ]]; then
    mkdir -p "$PROJECT_DIR/.claude/skills"
    python3 - "$profile_file" "$STORE_SKILLS_DIR" "$STORE_EXTERNAL_DIR" "$PROJECT_DIR/.claude/skills" <<'PY'
import json
import os
import sys
from pathlib import Path

profile = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
store_skills = Path(sys.argv[2])
store_ext = Path(sys.argv[3])
dst_dir = Path(sys.argv[4])

for entry in profile.get("entries", []):
    is_ext = "external-skills" in entry.get("path", "")
    base = store_ext if is_ext else store_skills
    names = entry.get("include_only")
    if names is None:
        names = [p.name for p in sorted(base.iterdir()) if (p / "SKILL.md").is_file()] if base.is_dir() else []
    for name in names:
        src = base / name
        if not (src / "SKILL.md").is_file():
            continue
        link = dst_dir / name
        if link.is_symlink() or link.exists():
            link.unlink()
        os.symlink(src, link)
        print(f"  [OK] Claude link: {link} → {src}")
PY
  fi

  echo ""
  echo "Proyecto configurado con perfil '$PROFILE_NAME'."
  echo "Si este perfil usa skills externas, asegúrate de haber ejecutado:"
  echo "  ./install.sh --install-external $PROFILE_NAME"
  exit 0
fi

if [[ "$ACTION" == "check" ]]; then
  missing=0
  echo "Modo activo: $INSTALL_MODE"

  # 1. Verificar store local (copias físicas)
  for name in "${skill_names[@]}"; do
    target="$STORE_SKILLS_DIR/$name"
    if [[ -L "$target" ]]; then
      echo "SYMLINK (standards-store requiere copia física): $target"
      missing=1
    elif [[ ! -f "$target/SKILL.md" ]]; then
      echo "FALTA en store: $target"
      missing=1
    elif ! diff -rq "$SKILLS_SRC/$name" "$target" >/dev/null 2>&1; then
      echo "DESFASADA en store (requiere ./install.sh): $target"
      missing=1
    fi
  done

  if [[ -d "$PROFILES_SRC" ]]; then
    if [[ ! -d "$STORE_PROFILES_DIR" ]] || ! diff -rq "$PROFILES_SRC" "$STORE_PROFILES_DIR" >/dev/null 2>&1; then
      echo "PERFILES DESFASADOS en $STORE_PROFILES_DIR (requiere ./install.sh)"
      missing=1
    fi
  fi

  # 2. Verificar directorios globales según el modo activo
  for name in "${skill_names[@]}"; do
    should_be_global=1
    if [[ "$INSTALL_MODE" == "scoped" ]] && ! is_global_utility "$name"; then
      should_be_global=0
    fi

    if [[ "$should_be_global" -eq 1 ]]; then
      for dir in "$CANONICAL_DIR" "${SYMLINK_AGENT_DIRS[@]}"; do
        target="$dir/$name"
        if [[ ! -e "$target/SKILL.md" ]]; then
          echo "FALTA global: $target"
          missing=1
        fi
      done
      for dir in "${COPY_AGENT_DIRS[@]}"; do
        target="$dir/$name"
        if [[ -L "$target" ]]; then
          echo "SYMLINK (Antigravity requiere copia física): $target"
          missing=1
        elif [[ ! -f "$target/SKILL.md" ]]; then
          echo "FALTA global: $target"
          missing=1
        elif ! diff -rq "$SKILLS_SRC/$name" "$target" >/dev/null 2>&1; then
          echo "DESFASADA global (requiere ./install.sh): $target"
          missing=1
        fi
      done
    else
      for dir in "$CANONICAL_DIR" "${SYMLINK_AGENT_DIRS[@]}" "${COPY_AGENT_DIRS[@]}"; do
        target="$dir/$name"
        if [[ -e "$target" || -L "$target" ]]; then
          echo "SOBRA en global (modo scoped): $target — ejecuta ./install.sh --scoped"
          missing=1
        fi
      done
    fi
  done

  if [[ "$missing" -eq 0 ]]; then
    echo "OK: ${#skill_names[@]} skills en standards-store y configuración global ($INSTALL_MODE) sincronizadas correctamente."
  fi
  exit "$missing"
fi

if [[ "$ACTION" == "uninstall" ]]; then
  for name in "${skill_names[@]}"; do
    for dir in "$CANONICAL_DIR" "${SYMLINK_AGENT_DIRS[@]}" "${COPY_AGENT_DIRS[@]}"; do
      target="$dir/$name"
      if [[ -L "$target" || -d "$target" ]]; then
        remove_path "$target"
        echo "Eliminada: $target"
      fi
    done
  done
  if [[ -d "$STORE_DIR" ]]; then
    rm -rf "$STORE_DIR"
    echo "Eliminado store: $STORE_DIR"
  fi
  rm -f "$BIN_DIR/engineering-standards-sync" "$BIN_DIR/django-standards-sync" "$MODE_FILE"
  echo "Desinstalación completa."
  exit 0
fi

# --- Instalación (scoped o global) ---
mkdir -p "$CANONICAL_DIR" "$BIN_DIR" "$STORE_SKILLS_DIR" "$STORE_EXTERNAL_DIR" "$STORE_PROFILES_DIR"
for dir in "${SYMLINK_AGENT_DIRS[@]}" "${COPY_AGENT_DIRS[@]}"; do
  mkdir -p "$dir"
done

# 1. Sincronizar copias físicas al store local (siempre disponible para perfiles por proyecto)
for name in "${skill_names[@]}"; do
  sync_dir_copy "$SKILLS_SRC/$name" "$STORE_SKILLS_DIR/$name"
done
if [[ -d "$PROFILES_SRC" ]]; then
  sync_dir_copy "$PROFILES_SRC" "$STORE_PROFILES_DIR"
fi

# 2. Configurar directorios globales según el modo
global_count=0
for name in "${skill_names[@]}"; do
  src="$SKILLS_SRC/$name"
  canonical_link="$CANONICAL_DIR/$name"

  if [[ "$INSTALL_MODE" == "scoped" ]] && ! is_global_utility "$name"; then
    remove_path "$canonical_link"
    for dir in "${SYMLINK_AGENT_DIRS[@]}" "${COPY_AGENT_DIRS[@]}"; do
      remove_path "$dir/$name"
    done
    echo "  [STORE]  $name (carga por perfil)"
  else
    ln -sfn "$src" "$canonical_link"
    for dir in "${SYMLINK_AGENT_DIRS[@]}"; do
      ln -sfn "$canonical_link" "$dir/$name"
    done
    for dir in "${COPY_AGENT_DIRS[@]}"; do
      sync_dir_copy "$src" "$dir/$name"
    done
    global_count=$((global_count + 1))
    echo "  [GLOBAL] $name"
  fi
done

# Instalar comando principal + alias retrocompatible
ln -sfn "$REPO_DIR/sync.sh" "$BIN_DIR/engineering-standards-sync"
ln -sfn "$REPO_DIR/sync.sh" "$BIN_DIR/django-standards-sync"

# Guardar modo y ruta del repo para sync.sh y scripts/check_standards_sync.py
mkdir -p "$HOME/.agents"
printf '%s\n' "$REPO_DIR" > "$HOME/.agents/.engineering-standards-path"
printf '%s\n' "$REPO_DIR" > "$HOME/.agents/.django-standards-path"
printf '%s\n' "$INSTALL_MODE" > "$MODE_FILE"

echo ""
echo "Instalación completada en modo '$INSTALL_MODE' (${#skill_names[@]} skills en store, $global_count globales)."
echo "  Store local:     $STORE_DIR"
echo "  Perfiles:        $STORE_PROFILES_DIR"
echo "  Global canónico: $CANONICAL_DIR"
for dir in "${COPY_AGENT_DIRS[@]}"; do
  echo "  Global copia:    $dir"
done
echo "  Comandos:        $BIN_DIR/engineering-standards-sync"
if [[ "$INSTALL_MODE" == "scoped" ]]; then
  echo ""
  echo "Para activar un stack en un proyecto:"
  echo "  ./install.sh --init-project /ruta/al/proyecto --profile <perfil>"
  echo "  ./install.sh --list-profiles"
fi
