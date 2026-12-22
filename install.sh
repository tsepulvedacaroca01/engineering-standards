#!/usr/bin/env bash
# Instala y enlaza todas las skills de engineering-standards para uso multi-agente
# (Codex, Gemini/Antigravity, Claude Code, Cursor y cualquier agente compatible)
# desde una única fuente de verdad (Django + Go + React/Next.js + Flutter + Utilitarias).
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SKILLS_SRC="$REPO_DIR/skills"
CANONICAL_DIR="$HOME/.agents/skills"
BIN_DIR="$HOME/.local/bin"

MODE="install"
ALL_AGENTS=0
for arg in "$@"; do
  case "$arg" in
    --check) MODE="check" ;;
    --uninstall) MODE="uninstall" ;;
    --all-agents) ALL_AGENTS=1 ;;
  esac
done

# Directorios destino donde cada agente descubre skills globales.
# ~/.agents/skills es el directorio canónico (leído nativamente por Codex y agentes compatibles).
# ~/.gemini/config/skills (Gemini/Antigravity) recibe copias físicas reales, sin symlinks hacia
# este repo, para evitar el bloqueo por frontera de protección del sistema en read_file(...).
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

sync_skill_copy() {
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

if [[ ! -d "$SKILLS_SRC" ]]; then
  echo "Error: no existe $SKILLS_SRC" >&2
  exit 1
fi

skill_names=()
for d in "$SKILLS_SRC"/*/; do
  [[ -f "$d/SKILL.md" ]] || continue
  skill_names+=("$(basename "$d")")
done

if [[ "$MODE" == "check" ]]; then
  missing=0
  for name in "${skill_names[@]}"; do
    for dir in "$CANONICAL_DIR" "${SYMLINK_AGENT_DIRS[@]}"; do
      target="$dir/$name"
      if [[ ! -e "$target/SKILL.md" ]]; then
        echo "FALTA: $target"
        missing=1
      fi
    done
    for dir in "${COPY_AGENT_DIRS[@]}"; do
      target="$dir/$name"
      if [[ -L "$target" ]]; then
        echo "SYMLINK (Antigravity requiere copia física): $target"
        missing=1
      elif [[ ! -f "$target/SKILL.md" ]]; then
        echo "FALTA: $target"
        missing=1
      elif ! diff -rq "$SKILLS_SRC/$name" "$target" >/dev/null 2>&1; then
        echo "DESFASADA (requiere ./install.sh): $target"
        missing=1
      fi
    done
  done
  if [[ "$missing" -eq 0 ]]; then
    echo "OK: ${#skill_names[@]} skills de engineering-standards instaladas y sincronizadas correctamente."
  fi
  exit "$missing"
fi

if [[ "$MODE" == "uninstall" ]]; then
  for name in "${skill_names[@]}"; do
    for dir in "$CANONICAL_DIR" "${SYMLINK_AGENT_DIRS[@]}"; do
      if [[ -L "$dir/$name" ]]; then
        rm "$dir/$name"
        echo "Eliminado enlace: $dir/$name"
      fi
    done
    for dir in "${COPY_AGENT_DIRS[@]}"; do
      if [[ -L "$dir/$name" ]]; then
        rm -f "$dir/$name"
        echo "Eliminado enlace: $dir/$name"
      elif [[ -d "$dir/$name" ]]; then
        rm -rf "$dir/$name"
        echo "Eliminada copia: $dir/$name"
      fi
    done
  done
  rm -f "$BIN_DIR/engineering-standards-sync" "$BIN_DIR/django-standards-sync"
  echo "Desinstalación completa."
  exit 0
fi

mkdir -p "$CANONICAL_DIR" "$BIN_DIR"
for dir in "${SYMLINK_AGENT_DIRS[@]}" "${COPY_AGENT_DIRS[@]}"; do
  mkdir -p "$dir"
done

for name in "${skill_names[@]}"; do
  src="$SKILLS_SRC/$name"
  canonical_link="$CANONICAL_DIR/$name"

  ln -sfn "$src" "$canonical_link"
  for dir in "${SYMLINK_AGENT_DIRS[@]}"; do
    ln -sfn "$canonical_link" "$dir/$name"
  done
  for dir in "${COPY_AGENT_DIRS[@]}"; do
    sync_skill_copy "$src" "$dir/$name"
  done
  echo "  [OK] $name"
done

# Instalar comando principal + alias retrocompatible django-standards-sync
ln -sfn "$REPO_DIR/sync.sh" "$BIN_DIR/engineering-standards-sync"
ln -sfn "$REPO_DIR/sync.sh" "$BIN_DIR/django-standards-sync"

# Guardar ruta del repo para scripts/check_standards_sync.py
mkdir -p "$HOME/.agents"
printf '%s\n' "$REPO_DIR" > "$HOME/.agents/.engineering-standards-path"
printf '%s\n' "$REPO_DIR" > "$HOME/.agents/.django-standards-path"

echo ""
echo "Instaladas ${#skill_names[@]} skills desde $REPO_DIR"
echo "  Canónico:        $CANONICAL_DIR"
for dir in "${SYMLINK_AGENT_DIRS[@]}"; do
  echo "  Agente (link):   $dir"
done
for dir in "${COPY_AGENT_DIRS[@]}"; do
  echo "  Agente (copia):  $dir"
done
echo "  Comandos:        $BIN_DIR/engineering-standards-sync (alias: django-standards-sync)"
