#!/usr/bin/env python3
"""Suite de tests automatizados para engineering-standards.

Valida sin dependencias externas (solo stdlib Python 3):
  1. Estructura, frontmatter y presupuesto anti-bloat de cada SKILL.md.
  2. Integridad de enlaces hacia references/ y ausencia de referencias huérfanas.
  3. Validez de los perfiles en profiles/*.skills.json y profiles/external-skills.json.
  4. Comportamiento end-to-end de install.sh (--scoped, --global, --init-project,
     cambio de perfil, --check, --uninstall) y check_standards_sync.py en un HOME aislado.
  5. Guardia básica de privacidad y formato de VERSION.

Ejecución:
    python3 -m unittest discover -s tests -v
"""

from __future__ import annotations

import json
import os
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
SKILLS_DIR = REPO_ROOT / "skills"
PROFILES_DIR = REPO_ROOT / "profiles"
INSTALL_SH = REPO_ROOT / "install.sh"
CHECK_SYNC_PY = REPO_ROOT / "scripts" / "check_standards_sync.py"

MAX_DESCRIPTION_CHARS = 200
MAX_SKILL_LINES_WITH_REFS = 200
MAX_SKILL_LINES_STANDALONE = 250


def parse_frontmatter(skill_md: Path) -> tuple[str, str]:
    """Extrae (name, description) del bloque frontmatter YAML de SKILL.md."""
    text = skill_md.read_text(encoding="utf-8")
    match = re.match(r"^---\s*\n(.*?)\n---\s*\n", text, re.DOTALL)
    if not match:
        raise AssertionError(f"Falta frontmatter YAML válido en {skill_md}")

    block = match.group(1)
    name_match = re.search(r"^name:\s*(.+?)\s*$", block, re.MULTILINE)
    if not name_match:
        raise AssertionError(f"Falta campo 'name' en {skill_md}")
    name = name_match.group(1).strip().strip("'\"")

    desc_match = re.search(
        r"^description:\s*(?:>-|>|\|)?\s*\n?(.*?)(?=^\w[\w-]*:|\Z)",
        block,
        re.MULTILINE | re.DOTALL,
    )
    if not desc_match:
        raise AssertionError(f"Falta campo 'description' en {skill_md}")
    description = " ".join(desc_match.group(1).split())
    return name, description


class TestSkillsStructure(unittest.TestCase):
    """Valida frontmatter, límites de tamaño e integridad de referencias."""

    def setUp(self) -> None:
        self.skill_dirs = sorted(
            d for d in SKILLS_DIR.iterdir() if d.is_dir() and (d / "SKILL.md").is_file()
        )

    def test_expected_minimum_skills_present(self) -> None:
        self.assertGreaterEqual(len(self.skill_dirs), 15)

    def test_frontmatter_name_and_description_budget(self) -> None:
        for skill_dir in self.skill_dirs:
            skill_md = skill_dir / "SKILL.md"
            with self.subTest(skill=skill_dir.name):
                name, description = parse_frontmatter(skill_md)
                self.assertEqual(
                    name,
                    skill_dir.name,
                    f"name '{name}' no coincide con directorio '{skill_dir.name}'",
                )
                self.assertTrue(description, f"description vacía en {skill_md}")
                self.assertLessEqual(
                    len(description),
                    MAX_DESCRIPTION_CHARS,
                    f"{skill_dir.name} supera {MAX_DESCRIPTION_CHARS} chars ({len(description)})",
                )

    def test_skill_md_line_limits(self) -> None:
        for skill_dir in self.skill_dirs:
            skill_md = skill_dir / "SKILL.md"
            refs_dir = skill_dir / "references"
            has_refs = refs_dir.is_dir() and any(refs_dir.glob("*.md"))
            limit = MAX_SKILL_LINES_WITH_REFS if has_refs else MAX_SKILL_LINES_STANDALONE
            line_count = len(skill_md.read_text(encoding="utf-8").splitlines())
            with self.subTest(skill=skill_dir.name):
                self.assertLessEqual(
                    line_count,
                    limit,
                    f"{skill_dir.name}/SKILL.md tiene {line_count} líneas (máx. {limit})",
                )

    def test_reference_links_exist_and_no_orphans(self) -> None:
        link_re = re.compile(r"\((references/[a-zA-Z0-9._-]+\.md)\)")
        for skill_dir in self.skill_dirs:
            skill_md = skill_dir / "SKILL.md"
            text = skill_md.read_text(encoding="utf-8")
            linked = set(link_re.findall(text))
            refs_dir = skill_dir / "references"
            existing = (
                {f"references/{p.name}" for p in refs_dir.glob("*.md")}
                if refs_dir.is_dir()
                else set()
            )
            with self.subTest(skill=skill_dir.name):
                missing_targets = linked - existing
                self.assertFalse(
                    missing_targets,
                    f"{skill_dir.name}/SKILL.md enlaza archivos inexistentes: {missing_targets}",
                )
                orphans = existing - linked
                self.assertFalse(
                    orphans,
                    f"{skill_dir.name}/references/ tiene archivos huérfanos sin enlazar: {orphans}",
                )


class TestProfiles(unittest.TestCase):
    """Valida todos los manifiestos en profiles/."""

    def test_external_skills_manifest_valid(self) -> None:
        manifest_path = PROFILES_DIR / "external-skills.json"
        self.assertTrue(manifest_path.is_file())
        data = json.loads(manifest_path.read_text(encoding="utf-8"))
        self.assertIn("profiles", data)
        self.assertIsInstance(data["profiles"], dict)
        for profile_name, items in data["profiles"].items():
            self.assertIsInstance(items, list, f"Perfil externo {profile_name} debe ser lista")
            for item in items:
                for key in ("name", "source", "purpose"):
                    self.assertTrue(
                        item.get(key),
                        f"Falta '{key}' en skill externa del perfil '{profile_name}'",
                    )

    def test_stack_profiles_valid_and_skills_exist(self) -> None:
        local_skills = {
            d.name for d in SKILLS_DIR.iterdir() if d.is_dir() and (d / "SKILL.md").is_file()
        }
        ext_data = json.loads((PROFILES_DIR / "external-skills.json").read_text(encoding="utf-8"))
        external_skills = {
            item["name"]
            for items in ext_data.get("profiles", {}).values()
            for item in items
        }

        profile_files = sorted(PROFILES_DIR.glob("*.skills.json"))
        self.assertGreaterEqual(len(profile_files), 9)

        for pf in profile_files:
            with self.subTest(profile=pf.name):
                data = json.loads(pf.read_text(encoding="utf-8"))
                entries = data.get("entries")
                self.assertIsInstance(entries, list)
                self.assertGreaterEqual(len(entries), 1)
                for entry in entries:
                    path = entry.get("path", "")
                    self.assertTrue(
                        path.startswith("~/.agents/standards-store/"),
                        f"Ruta inesperada en {pf.name}: {path}",
                    )
                    include_only = entry.get("include_only")
                    if include_only is None:
                        continue
                    pool = external_skills if "external-skills" in path else local_skills
                    unknown = set(include_only) - pool
                    self.assertFalse(
                        unknown,
                        f"{pf.name} declara skills desconocidas en '{path}': {unknown}",
                    )


class TestInstallAndSync(unittest.TestCase):
    """Pruebas end-to-end de install.sh y check_standards_sync.py en un HOME temporal."""

    def _run(
        self,
        cmd: list[str],
        env: dict[str, str],
        cwd: Path | None = None,
    ) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            cmd,
            cwd=cwd or REPO_ROOT,
            env=env,
            capture_output=True,
            text=True,
            check=False,
        )

    def test_scoped_init_switch_global_and_uninstall(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            fake_home = Path(tmp) / "home"
            fake_project = Path(tmp) / "sample_app"
            fake_home.mkdir()
            fake_project.mkdir()

            env = os.environ.copy()
            env["HOME"] = str(fake_home)

            # 1. Instalación en modo scoped
            res = self._run([str(INSTALL_SH), "--scoped"], env)
            self.assertEqual(res.returncode, 0, res.stderr + res.stdout)

            store_skills = fake_home / ".agents" / "standards-store" / "skills"
            self.assertTrue((store_skills / "flutter-core" / "SKILL.md").is_file())
            self.assertFalse((store_skills / "flutter-core").is_symlink())

            # En global solo deben quedar las 2 utilitarias
            global_agents = fake_home / ".agents" / "skills"
            global_gemini = fake_home / ".gemini" / "config" / "skills"
            self.assertTrue((global_agents / "dev-planning").exists())
            self.assertTrue((global_agents / "docx-user-manual").exists())
            self.assertFalse((global_agents / "django-core").exists())
            self.assertFalse((global_agents / "flutter-core").exists())
            self.assertFalse((global_gemini / "dev-planning").is_symlink())
            self.assertTrue((global_gemini / "dev-planning" / "SKILL.md").is_file())

            # --check debe pasar en modo scoped
            res = self._run([str(INSTALL_SH), "--check"], env)
            self.assertEqual(res.returncode, 0, res.stderr + res.stdout)

            # Simular una skill externa en el store para comprobar enlazado por perfil
            fake_ext = fake_home / ".agents" / "standards-store" / "external-skills" / "ui-ux-pro-max"
            fake_ext.mkdir(parents=True)
            (fake_ext / "SKILL.md").write_text("---\nname: ui-ux-pro-max\ndescription: test\n---\n", encoding="utf-8")

            # 2. Inicializar proyecto con perfil flutter
            res = self._run(
                [str(INSTALL_SH), "--init-project", str(fake_project), "--profile", "flutter"],
                env,
            )
            self.assertEqual(res.returncode, 0, res.stderr + res.stdout)

            skills_json = fake_project / ".agents" / "skills.json"
            agents_gitignore = fake_project / ".agents" / ".gitignore"
            proj_skills = fake_project / ".agents" / "skills"
            self.assertTrue(skills_json.is_file())
            self.assertIn("skills/", agents_gitignore.read_text(encoding="utf-8"))
            self.assertTrue((proj_skills / "flutter-core" / "SKILL.md").is_file())
            self.assertTrue((proj_skills / "flutter-ui" / "SKILL.md").is_file())
            self.assertTrue((proj_skills / "ui-ux-pro-max" / "SKILL.md").is_file())
            self.assertFalse((proj_skills / "django-core").exists())

            # 3. Auto-detección del perfil al omitir --profile
            res = self._run([str(INSTALL_SH), "--init-project", str(fake_project)], env)
            self.assertEqual(res.returncode, 0, res.stderr + res.stdout)
            self.assertTrue((proj_skills / "flutter-core" / "SKILL.md").is_file())

            # 4. check_standards_sync.py en modo scoped dentro del proyecto
            res = self._run(
                [sys.executable, str(CHECK_SYNC_PY), "flutter-core", "flutter-ui"],
                env,
                cwd=fake_project,
            )
            self.assertEqual(res.returncode, 0, res.stderr + res.stdout)
            self.assertNotIn("Faltan skills", res.stderr)

            # 5. Cambiar a perfil go debe limpiar symlinks flutter y preservar skills propias del repo
            custom_skill = proj_skills / "custom-project-skill"
            custom_skill.mkdir()
            (custom_skill / "SKILL.md").write_text("---\nname: custom-project-skill\ndescription: local\n---\n", encoding="utf-8")

            res = self._run(
                [str(INSTALL_SH), "--init-project", str(fake_project), "--profile", "go"],
                env,
            )
            self.assertEqual(res.returncode, 0, res.stderr + res.stdout)
            self.assertFalse((proj_skills / "flutter-core").exists())
            self.assertTrue((proj_skills / "go-core" / "SKILL.md").is_file())
            self.assertTrue((custom_skill / "SKILL.md").is_file())

            # 6. Cambio a modo --global + --check
            res = self._run([str(INSTALL_SH), "--global"], env)
            self.assertEqual(res.returncode, 0, res.stderr + res.stdout)
            self.assertTrue((global_agents / "django-core" / "SKILL.md").is_file())
            self.assertTrue((global_gemini / "flutter-core" / "SKILL.md").is_file())
            self.assertFalse((global_gemini / "flutter-core").is_symlink())
            res = self._run([str(INSTALL_SH), "--check"], env)
            self.assertEqual(res.returncode, 0, res.stderr + res.stdout)

            # 7. Desinstalación limpia
            res = self._run([str(INSTALL_SH), "--uninstall"], env)
            self.assertEqual(res.returncode, 0, res.stderr + res.stdout)
            self.assertFalse((fake_home / ".agents" / "standards-store").exists())
            self.assertFalse((global_agents / "django-core").exists())
            self.assertFalse((global_gemini / "flutter-core").exists())


class TestHygieneAndPrivacy(unittest.TestCase):
    """Verifica VERSION y ausencia de secretos reales en el repositorio público."""

    def test_version_is_valid_semver(self) -> None:
        version = (REPO_ROOT / "VERSION").read_text(encoding="utf-8").strip()
        self.assertRegex(version, r"^\d+\.\d+\.\d+$")

    def test_no_real_secrets_in_tracked_files(self) -> None:
        secret_patterns = (
            re.compile(r"AIza[0-9A-Za-z_-]{20,}"),
            re.compile(r"ghp_[0-9A-Za-z]{20,}"),
            re.compile(r"sk-[0-9A-Za-z]{20,}"),
            re.compile(r"-----BEGIN (?:RSA |EC |OPENSSH )?PRIVATE KEY-----"),
        )
        tracked = subprocess.run(
            ["git", "-C", str(REPO_ROOT), "ls-files"],
            capture_output=True,
            text=True,
            check=True,
        ).stdout.splitlines()

        for rel_path in tracked:
            full_path = REPO_ROOT / rel_path
            if not full_path.is_file():
                continue
            content = full_path.read_text(encoding="utf-8", errors="ignore")
            for pattern in secret_patterns:
                self.assertIsNone(
                    pattern.search(content),
                    f"Posible secreto detectado en {rel_path} con patrón {pattern.pattern}",
                )


if __name__ == "__main__":
    unittest.main()
