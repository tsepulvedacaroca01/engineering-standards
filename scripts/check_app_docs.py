#!/usr/bin/env python3
"""Recuerda (o exige) actualizar docs/apps/<app>.md y runbooks junto al código.

Plantilla reutilizable para hooks de pre-commit en cualquier proyecto Django que siga
el estándar de documentación de negocio de django-standards.

Uso en .pre-commit-config.yaml:
    - id: app-docs-reminder
      name: Recordatorio docs/apps
      entry: python scripts/check_app_docs.py
      language: system
      pass_filenames: false
      always_run: true

Por defecto es un recordatorio NO bloqueante (exit 0).
Exporta APP_DOCS_STRICT=1 para hacerlo bloqueante en CI o localmente.
"""

import fnmatch
import os
import subprocess
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
DOCS_APPS_DIR = REPO_ROOT / "docs" / "apps"

IGNORED_SEGMENTS = ("/migrations/", "/tests/", "/test/", "/__pycache__/")

DEPLOY_PATTERNS = (
    "*/migrations/0*.py",
    "scripts/deploy*.sh",
    "scripts/create-*.sh",
    "scripts/shared/deploy-common.sh",
    "cloudbuild.yaml",
    "docker/production/*",
    ".env.template",
)

RUNBOOK_PATTERNS = (
    "docs/ops/runbooks/*.md",
    "docs/ops/runbooks/*/*.md",
    "docs/ops/production-checklist.md",
)


def staged_files() -> set[str]:
    """Retorna las rutas relativas al repo que están en staging."""
    result = subprocess.run(
        ["git", "diff", "--cached", "--name-only", "--diff-filter=ACMR"],
        capture_output=True,
        text=True,
        check=True,
    )

    return {line.strip() for line in result.stdout.splitlines() if line.strip()}


def documented_apps() -> list[str]:
    """Lista las apps que tienen ficha en docs/apps/ (excluye README.md)."""
    if not DOCS_APPS_DIR.is_dir():
        return []

    return sorted(
        path.stem
        for path in DOCS_APPS_DIR.glob("*.md")
        if path.stem.lower() != "readme"
    )


def is_code_change(path: str, app: str) -> bool:
    if not path.startswith(f"{app}/"):
        return False

    return not any(segment in f"/{path}" for segment in IGNORED_SEGMENTS)


def is_deploy_change(path: str) -> bool:
    return any(fnmatch.fnmatch(path, pattern) for pattern in DEPLOY_PATTERNS)


def deploy_changes_without_runbook(staged: set[str]) -> list[str]:
    """Retorna rutas de despliegue en staging cuando no se actualizó ningún runbook."""
    changes = sorted(path for path in staged if is_deploy_change(path))

    if not changes:
        return []

    for path in staged:
        if any(fnmatch.fnmatch(path, pattern) for pattern in RUNBOOK_PATTERNS):
            return []

    return changes


def main() -> int:
    staged = staged_files()

    if not staged:
        return 0

    missing: list[str] = []

    for app in documented_apps():
        touched = any(is_code_change(path, app) for path in staged)

        if not touched:
            continue

        doc_path = f"docs/apps/{app}.md"

        if doc_path not in staged:
            missing.append(app)

    deploy_missing = deploy_changes_without_runbook(staged)

    if not missing and not deploy_missing:
        return 0

    strict = os.environ.get("APP_DOCS_STRICT") == "1"

    if missing:
        header = (
            "❌ Falta actualizar la ficha de la app"
            if strict
            else "⚠️  Recordatorio: revisa la ficha de la app"
        )
        print(f"\n{header}", file=sys.stderr)
        print(
            "Cambiaste código de estas apps sin actualizar su doc en docs/apps/:",
            file=sys.stderr,
        )

        for app in missing:
            print(f"  • {app}  →  docs/apps/{app}.md", file=sys.stderr)

    if deploy_missing:
        header = (
            "❌ Falta actualizar el runbook del release"
            if strict
            else "⚠️  Recordatorio: actualiza el runbook del release"
        )
        print(f"\n{header}", file=sys.stderr)
        print(
            "Cambiaste archivos de despliegue sin tocar ningún runbook en docs/ops/runbooks/:",
            file=sys.stderr,
        )

        for path in deploy_missing:
            print(f"  • {path}", file=sys.stderr)

    if strict:
        print(
            "\nActualiza la documentación y añádela al commit, o exporta APP_DOCS_STRICT=0.\n",
            file=sys.stderr,
        )
        return 1

    print(
        "\n(Recordatorio no bloqueante. Para exigirlo: APP_DOCS_STRICT=1.)\n",
        file=sys.stderr,
    )

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
