#!/usr/bin/env python3
"""Unit tests for public Worktrunk `env-dispatch` and `deps-dispatch`."""
from __future__ import annotations

import json
import os
from pathlib import Path
import stat
import subprocess
import tempfile
import tomllib
import unittest

PROJECTS_DIR = Path(__file__).resolve().parents[1]
WORKTRUNK_DIR = PROJECTS_DIR.parent
ENV_DISPATCH = PROJECTS_DIR / "env-dispatch"
DEPS_DISPATCH = PROJECTS_DIR / "deps-dispatch"
CONFIG_EXAMPLE = WORKTRUNK_DIR / "config.toml.example"


def _make_executable(path: Path, content: str) -> None:
    path.write_text(content, encoding="utf-8")
    path.chmod(path.stat().st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)


class WorktrunkDispatcherTests(unittest.TestCase):
    def _setup_symlinked_projects(self, tmp: Path, *, with_toolchain: bool, toolchain_exec: bool = True):
        """Mimic ~/.config/worktrunk/projects/ where public + private files are symlinked."""
        projects = tmp / "installed-projects"
        projects.mkdir()
        (projects / "env-dispatch").symlink_to(ENV_DISPATCH)
        (projects / "deps-dispatch").symlink_to(DEPS_DISPATCH)

        # Fake project-environment (Python script recording argv and returning TEST_EXIT_CODE).
        _make_executable(
            projects / "project-environment",
            "#!/usr/bin/env python3\n"
            "import json, os, sys\n"
            "print(json.dumps({\n"
            "    'target': 'project-environment',\n"
            "    'wrapped': os.environ.get('TOOLCHAIN_WRAPPED') == '1',\n"
            "    'toolchain_argv': json.loads(os.environ.get('TOOLCHAIN_ARGV', 'null')),\n"
            "    'argv': sys.argv[1:],\n"
            "}))\n"
            "raise SystemExit(int(os.environ.get('TEST_EXIT_CODE', '0')))\n",
        )

        # Fake deps-bootstrap (POSIX sh script delegating to python3 to serialize exact argv).
        _make_executable(
            projects / "deps-bootstrap",
            "#!/bin/sh\n"
            "exec python3 -c '\n"
            "import json, os, sys\n"
            "print(json.dumps({\n"
            "    \"target\": \"deps-bootstrap\",\n"
            "    \"wrapped\": os.environ.get(\"TOOLCHAIN_WRAPPED\") == \"1\",\n"
            "    \"toolchain_argv\": json.loads(os.environ.get(\"TOOLCHAIN_ARGV\", \"null\")),\n"
            "    \"argv\": sys.argv[1:],\n"
            "}))\n"
            "raise SystemExit(int(os.environ.get(\"TEST_EXIT_CODE\", \"0\")))\n"
            "' \"$@\"\n",
        )

        if with_toolchain:
            tc_src = tmp / "private-toolchain-dispatch"
            _make_executable(
                tc_src,
                "#!/usr/bin/env python3\n"
                "import json, os, sys\n"
                "os.environ['TOOLCHAIN_WRAPPED'] = '1'\n"
                "os.environ['TOOLCHAIN_ARGV'] = json.dumps(sys.argv[1:])\n"
                "os.execvp(sys.argv[1], sys.argv[1:])\n",
            )
            if not toolchain_exec:
                tc_src.chmod(0o644)
            (projects / "toolchain-dispatch").symlink_to(tc_src)
        return projects

    def test_dispatchers_are_executable_and_wired_in_config_example(self):
        for script in (ENV_DISPATCH, DEPS_DISPATCH):
            self.assertTrue(script.is_file(), f"missing {script}")
            self.assertTrue(os.access(script, os.X_OK), f"not executable: {script}")
        cfg = tomllib.loads(CONFIG_EXAMPLE.read_text(encoding="utf-8"))
        self.assertIn("env-dispatch", cfg["aliases"]["env"])
        self.assertIn("deps-dispatch", cfg["aliases"]["deps"])

    def test_env_dispatch_direct_without_toolchain_preserves_argv_and_exit_code(self):
        with tempfile.TemporaryDirectory() as tmp:
            projects = self._setup_symlinked_projects(Path(tmp), with_toolchain=False)
            args = ["--profile", "web app", "", "--flag=a b", "--prepare"]
            res = subprocess.run(
                [str(projects / "env-dispatch"), *args],
                capture_output=True,
                text=True,
                env={**os.environ, "TEST_EXIT_CODE": "42"},
            )
            self.assertEqual(res.returncode, 42, res.stderr)
            payload = json.loads(res.stdout)
            self.assertEqual(payload["target"], "project-environment")
            self.assertFalse(payload["wrapped"])
            self.assertIsNone(payload["toolchain_argv"])
            self.assertEqual(payload["argv"], args)

    def test_env_dispatch_with_toolchain_wraps_python3_and_preserves_argv_and_exit_code(self):
        with tempfile.TemporaryDirectory() as tmp:
            projects = self._setup_symlinked_projects(Path(tmp), with_toolchain=True)
            args = ["--profile", "admin panel", "", "--dry-run"]
            res = subprocess.run(
                [str(projects / "env-dispatch"), *args],
                capture_output=True,
                text=True,
                env={**os.environ, "TEST_EXIT_CODE": "17"},
            )
            self.assertEqual(res.returncode, 17, res.stderr)
            payload = json.loads(res.stdout)
            self.assertEqual(payload["target"], "project-environment")
            self.assertTrue(payload["wrapped"])
            self.assertEqual(
                payload["toolchain_argv"],
                ["python3", str(projects / "project-environment"), *args],
            )
            self.assertEqual(payload["argv"], args)

    def test_env_dispatch_ignores_non_executable_toolchain_dispatch(self):
        with tempfile.TemporaryDirectory() as tmp:
            projects = self._setup_symlinked_projects(
                Path(tmp), with_toolchain=True, toolchain_exec=False
            )
            res = subprocess.run(
                [str(projects / "env-dispatch"), "--profile", "p1"],
                capture_output=True,
                text=True,
            )
            self.assertEqual(res.returncode, 0, res.stderr)
            payload = json.loads(res.stdout)
            self.assertFalse(payload["wrapped"])
            self.assertEqual(payload["argv"], ["--profile", "p1"])

    def test_deps_dispatch_direct_without_toolchain_preserves_argv_and_exit_code(self):
        with tempfile.TemporaryDirectory() as tmp:
            projects = self._setup_symlinked_projects(Path(tmp), with_toolchain=False)
            args = ["--profile", "main app", "", "--dry-run"]
            res = subprocess.run(
                [str(projects / "deps-dispatch"), *args],
                capture_output=True,
                text=True,
                env={**os.environ, "TEST_EXIT_CODE": "23"},
            )
            self.assertEqual(res.returncode, 23, res.stderr)
            payload = json.loads(res.stdout)
            self.assertEqual(payload["target"], "deps-bootstrap")
            self.assertFalse(payload["wrapped"])
            self.assertIsNone(payload["toolchain_argv"])
            self.assertEqual(payload["argv"], args)

    def test_deps_dispatch_with_toolchain_wraps_sh_and_preserves_argv_and_exit_code(self):
        with tempfile.TemporaryDirectory() as tmp:
            projects = self._setup_symlinked_projects(Path(tmp), with_toolchain=True)
            args = ["--profile", "form app", "", "--flag=x y"]
            res = subprocess.run(
                [str(projects / "deps-dispatch"), *args],
                capture_output=True,
                text=True,
                env={**os.environ, "TEST_EXIT_CODE": "9"},
            )
            self.assertEqual(res.returncode, 9, res.stderr)
            payload = json.loads(res.stdout)
            self.assertEqual(payload["target"], "deps-bootstrap")
            self.assertTrue(payload["wrapped"])
            self.assertEqual(
                payload["toolchain_argv"],
                ["sh", str(projects / "deps-bootstrap"), *args],
            )
            self.assertEqual(payload["argv"], args)

    def test_deps_dispatch_ignores_non_executable_toolchain_dispatch(self):
        with tempfile.TemporaryDirectory() as tmp:
            projects = self._setup_symlinked_projects(
                Path(tmp), with_toolchain=True, toolchain_exec=False
            )
            res = subprocess.run(
                [str(projects / "deps-dispatch"), "--profile", "p2"],
                capture_output=True,
                text=True,
            )
            self.assertEqual(res.returncode, 0, res.stderr)
            payload = json.loads(res.stdout)
            self.assertFalse(payload["wrapped"])
            self.assertEqual(payload["argv"], ["--profile", "p2"])


if __name__ == "__main__":
    unittest.main(verbosity=2)
