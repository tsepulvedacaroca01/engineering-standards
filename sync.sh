#!/usr/bin/env bash
# Actualiza engineering-standards desde origin/main y re-enlaza / sincroniza copias físicas de todas las skills mediante install.sh.
set -euo pipefail

SOURCE="${BASH_SOURCE[0]}"
while [[ -L "$SOURCE" ]]; do
  DIR="$(cd -P "$(dirname "$SOURCE")" && pwd)"
  SOURCE="$(readlink "$SOURCE")"
  [[ "$SOURCE" != /* ]] && SOURCE="$DIR/$SOURCE"
done
REPO_DIR="$(cd -P "$(dirname "$SOURCE")" && pwd)"

echo "Sincronizando engineering-standards en $REPO_DIR..."

if git -C "$REPO_DIR" remote get-url origin >/dev/null 2>&1; then
  if [[ -n "$(git -C "$REPO_DIR" status --porcelain)" ]]; then
    echo "⚠️  Hay cambios locales sin commitear en $REPO_DIR; se omite git pull."
  else
    git -C "$REPO_DIR" pull --ff-only origin main
  fi
else
  echo "ℹ️  Sin remoto 'origin' configurado aún (modo local); re-enlazando skills."
fi

"$REPO_DIR/install.sh"
