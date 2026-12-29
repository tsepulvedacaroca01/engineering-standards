#!/usr/bin/env python3
"""Verifica que el desarrollador tenga instaladas y al día las skills de engineering-standards.

Pensado para ejecutarse en pre-commit o en un hook SessionStart de Claude/Antigravity.
Soporta tanto el modo `scoped` (store en ~/.agents/standards-store/skills + .agents/skills.json)
como el modo `global` (~/.agents/skills + ~/.gemini/config/skills).
Nunca bloquea offline ni falla por falta de red: solo avisa por stderr si faltan
skills requeridas o si origin/main tiene commits más nuevos (con caché de 24h).

Uso:
    python3 check_standards_sync.py flutter-core flutter-ui
"""

import json
import os
import subprocess
import sys
import time
from pathlib import Path

CANONICAL_SKILLS_DIR = Path.home() / ".agents" / "skills"
STORE_SKILLS_DIR = Path.home() / ".agents" / "standards-store" / "skills"
GEMINI_SKILLS_DIR = Path.home() / ".gemini" / "config" / "skills"
MODE_FILE = Path.home() / ".agents" / ".engineering-standards-mode"
PATH_POINTERS = (
    Path.home() / ".agents" / ".engineering-standards-path",
    Path.home() / ".agents" / ".django-standards-path",
)
CACHE_FILE = Path("/tmp/engineering-standards-sync-check.json")
CHECK_INTERVAL_SECONDS = 24 * 60 * 60


def find_standards_repo() -> Path | None:
    """Resuelve la ruta local del clon de engineering-standards si existe."""
    for pointer in PATH_POINTERS:
        if pointer.is_file():
            candidate = Path(pointer.read_text(encoding="utf-8").strip())

            if (candidate / ".git").exists():
                return candidate

    for skill_name in ("dev-planning", "django-core"):
        link = CANONICAL_SKILLS_DIR / skill_name

        if link.is_symlink():
            resolved = link.resolve()
            candidate = resolved.parent.parent

            if (candidate / ".git").exists():
                return candidate

    return None


def active_install_mode() -> str:
    """Retorna el modo activo ('scoped' o 'global')."""
    if MODE_FILE.is_file():
        value = MODE_FILE.read_text(encoding="utf-8").strip()

        if value in ("scoped", "global"):
            return value

    return "scoped" if STORE_SKILLS_DIR.is_dir() else "global"


def skill_is_available(name: str, mode: str) -> bool:
    """Comprueba disponibilidad en store local o directorio canónico global."""
    if mode == "scoped" and (STORE_SKILLS_DIR / name / "SKILL.md").is_file():
        return True

    return (CANONICAL_SKILLS_DIR / name / "SKILL.md").is_file()


def check_remote_updates(repo_dir: Path) -> str | None:
    """Compara HEAD local con origin/main como máximo una vez cada 24h."""
    now = time.time()

    if CACHE_FILE.is_file():
        try:
            cached = json.loads(CACHE_FILE.read_text(encoding="utf-8"))

            if now - cached.get("ts", 0) < CHECK_INTERVAL_SECONDS:
                return cached.get("warning")
        except (OSError, ValueError):
            pass

    warning: str | None = None

    try:
        remote = subprocess.run(
            ["git", "-C", str(repo_dir), "remote", "get-url", "origin"],
            capture_output=True,
            text=True,
            timeout=3,
        )

        if remote.returncode != 0:
            return None

        local_head = subprocess.run(
            ["git", "-C", str(repo_dir), "rev-parse", "HEAD"],
            capture_output=True,
            text=True,
            timeout=3,
            check=True,
        ).stdout.strip()

        remote_ls = subprocess.run(
            ["git", "-C", str(repo_dir), "ls-remote", "origin", "refs/heads/main"],
            capture_output=True,
            text=True,
            timeout=4,
        )

        if remote_ls.returncode == 0 and remote_ls.stdout.strip():
            remote_head = remote_ls.stdout.split()[0]

            if remote_head != local_head:
                warning = (
                    "⚠️  engineering-standards tiene actualizaciones en origin/main. "
                    "Ejecuta `engineering-standards-sync` (o `npx skills update`) para sincronizar."
                )
    except (subprocess.SubprocessError, OSError):
        return None

    try:
        CACHE_FILE.write_text(
            json.dumps({"ts": now, "warning": warning}),
            encoding="utf-8",
        )
    except OSError:
        pass

    return warning


def main() -> int:
    required = sys.argv[1:] or ["django-core"]
    mode = active_install_mode()
    missing = [name for name in required if not skill_is_available(name, mode)]

    if missing:
        print(
            "\n⚠️  Faltan skills compartidas de engineering-standards: "
            + ", ".join(missing),
            file=sys.stderr,
        )
        print(
            "   Instálalas una sola vez con `./install.sh` desde el repo "
            "engineering-standards.\n",
            file=sys.stderr,
        )

        return 1 if os.environ.get("STANDARDS_STRICT") == "1" else 0

    if mode == "scoped" and not (Path.cwd() / ".agents" / "skills.json").is_file():
        print(
            "\nℹ️  Modo scoped activo pero este proyecto aún no tiene `.agents/skills.json`.\n"
            "   Genera el perfil con `./install.sh --init-project . --profile <perfil>`.\n",
            file=sys.stderr,
        )

    if GEMINI_SKILLS_DIR.is_dir():
        symlinked_gemini = [
            name
            for name in required
            if (GEMINI_SKILLS_DIR / name).is_symlink()
        ]

        if symlinked_gemini:
            print(
                "\n⚠️  Las siguientes skills en ~/.gemini/config/skills/ siguen como symlink: "
                + ", ".join(symlinked_gemini),
                file=sys.stderr,
            )
            print(
                "   Ejecuta `./install.sh` para reemplazarlas por copias físicas compatibles con Antigravity.\n",
                file=sys.stderr,
            )

    repo_dir = find_standards_repo()

    if repo_dir is not None:
        warning = check_remote_updates(repo_dir)

        if warning:
            print(f"\n{warning}\n", file=sys.stderr)

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
