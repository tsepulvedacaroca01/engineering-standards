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
AGENT_DIRS=(
  "$HOME/.claude/skills"
  "$HOME/.gemini/config/skills"
)

if [[ "$ALL_AGENTS" -eq 1 || -d "$HOME/.codex" ]]; then
  AGENT_DIRS+=("$HOME/.codex/skills")
fi
if [[ "$ALL_AGENTS" -eq 1 || -d "$HOME/.cursor" ]]; then
  AGENT_DIRS+=("$HOME/.cursor/skills")
fi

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
    for dir in "$CANONICAL_DIR" "${AGENT_DIRS[@]}"; do
      target="$dir/$name"
      if [[ ! -e "$target/SKILL.md" ]]; then
        echo "FALTA: $target"
        missing=1
      fi
    done
  done
  if [[ "$missing" -eq 0 ]]; then
    echo "OK: ${#skill_names[@]} skills de engineering-standards enlazadas correctamente."
  fi
  exit "$missing"
fi

if [[ "$MODE" == "uninstall" ]]; then
  for name in "${skill_names[@]}"; do
    for dir in "$CANONICAL_DIR" "${AGENT_DIRS[@]}"; do
      if [[ -L "$dir/$name" ]]; then
        rm "$dir/$name"
        echo "Eliminado enlace: $dir/$name"
      fi
    done
  done
  rm -f "$BIN_DIR/engineering-standards-sync" "$BIN_DIR/django-standards-sync"
  echo "Desinstalación completa."
  exit 0
fi

mkdir -p "$CANONICAL_DIR" "$BIN_DIR"
for dir in "${AGENT_DIRS[@]}"; do
  mkdir -p "$dir"
done

for name in "${skill_names[@]}"; do
  src="$SKILLS_SRC/$name"
  canonical_link="$CANONICAL_DIR/$name"

  ln -sfn "$src" "$canonical_link"
  for dir in "${AGENT_DIRS[@]}"; do
    ln -sfn "$canonical_link" "$dir/$name"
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
echo "  Canónico:  $CANONICAL_DIR"
for dir in "${AGENT_DIRS[@]}"; do
  echo "  Agente:    $dir"
done
echo "  Comandos:  $BIN_DIR/engineering-standards-sync (alias: django-standards-sync)"
