#!/usr/bin/env python3
"""Unit tests for post-merge-cleanup dev-server classification and teardown."""
from __future__ import annotations

import importlib.machinery
import importlib.util
import json
import os
from pathlib import Path
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock

SCRIPT = Path(__file__).resolve().parent.parent / "post-merge-cleanup"


def run_cmd(
    args: list[str],
    *,
    cwd: Path | None = None,
    env: dict[str, str] | None = None,
) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        args,
        cwd=str(cwd) if cwd else None,
        env=env,
        text=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )


def git(cwd: Path, *args: str) -> str:
    res = run_cmd(["git", "-C", str(cwd), *args])
    if res.returncode != 0:
        raise AssertionError(f"git {' '.join(args)} failed: {res.stderr}")
    return res.stdout.strip()


class PostMergeCleanupDevTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = Path(tempfile.mkdtemp(prefix="test-post-merge-cleanup-"))
        self.bare = self.tmp / "origin.git"
        run_cmd(["git", "init", "--bare", "-b", "main", str(self.bare)])

        self.primary = self.tmp / "repo"
        self.primary.mkdir()
        git(self.primary, "init", "-b", "main")
        git(self.primary, "config", "user.name", "Test User")
        git(self.primary, "config", "user.email", "test@example.invalid")
        (self.primary / "README.md").write_text("base\n", encoding="utf-8")
        git(self.primary, "add", "README.md")
        git(self.primary, "commit", "-m", "init")
        git(self.primary, "remote", "add", "origin", str(self.bare))
        git(self.primary, "push", "-u", "origin", "main")

        # Provide a minimal fake `wt` binary so cleanup tests never touch real user wt config
        self.fake_bin = self.tmp / "bin"
        self.fake_bin.mkdir()
        wt_stub = self.fake_bin / "wt"
        wt_stub.write_text(
            "#!/usr/bin/env python3\n"
            "import json, pathlib, subprocess, sys\n"
            "args = sys.argv[1:]\n"
            "cwd = None\n"
            "if len(args) >= 2 and args[0] == '-C':\n"
            "    cwd = args[1]\n"
            "    args = args[2:]\n"
            "# args: remove <branch> --foreground --format json\n"
            "branch = args[1]\n"
            "out = subprocess.check_output(['git', '-C', cwd, 'worktree', 'list', '--porcelain'], text=True)\n"
            "wt_path = None\n"
            "cur = None\n"
            "for line in out.splitlines():\n"
            "    if line.startswith('worktree '):\n"
            "        cur = line.split(' ', 1)[1]\n"
            "    elif line == f'branch refs/heads/{branch}':\n"
            "        wt_path = cur\n"
            "if wt_path:\n"
            "    subprocess.check_call(['git', '-C', cwd, 'worktree', 'remove', wt_path], stdout=subprocess.DEVNULL)\n"
            "subprocess.check_call(['git', '-C', cwd, 'branch', '-d', branch], stdout=subprocess.DEVNULL)\n"
            "print(json.dumps([{'branch': branch, 'branch_outcome': 'deleted'}]))\n",
            encoding="utf-8",
        )
        wt_stub.chmod(wt_stub.stat().st_mode | stat.S_IEXEC)

        self.env = {
            **os.environ,
            "HOME": str(self.tmp / "home"),
            "PATH": f"{self.fake_bin}:{os.environ.get('PATH', '')}",
        }
        (self.tmp / "home").mkdir(exist_ok=True)

    def tearDown(self) -> None:
        shutil.rmtree(self.tmp, ignore_errors=True)

    def make_branch_wt(self, branch: str, *, merge: bool) -> Path:
        wt = self.primary / ".worktrees" / branch.replace("/", "-")
        git(self.primary, "worktree", "add", "-b", branch, str(wt), "main")
        (wt / "feature.txt").write_text("ok\n", encoding="utf-8")
        git(wt, "add", "feature.txt")
        git(wt, "commit", "-m", "feat: add feature")
        if merge:
            git(self.primary, "merge", "--ff-only", branch)
            git(self.primary, "push", "origin", "main")
        return wt

    def test_shell_still_defers_fail_closed(self) -> None:
        wt = self.make_branch_wt("feat/shell-busy", merge=True)
        shell = subprocess.Popen(["bash", "-c", "sleep 60"], cwd=str(wt), start_new_session=True)
        try:
            time.sleep(0.15)
            res = run_cmd(
                [sys.executable, str(SCRIPT), "--cwd", str(self.primary), "--branch", "feat/shell-busy", "--no-forge"],
                env=self.env,
            )
            self.assertEqual(res.returncode, 2, res.stderr)
            self.assertIn("worktree is in use", res.stderr)
            self.assertIsNone(shell.poll())
        finally:
            if shell.poll() is None:
                os.killpg(shell.pid, signal.SIGKILL)
                shell.wait(timeout=2)

    def test_unmerged_branch_does_not_stop_dev_server(self) -> None:
        wt = self.make_branch_wt("feat/unmerged-dev", merge=False)
        dev = subprocess.Popen(
            [sys.executable, "-c", "import time; time.sleep(60)", str(wt / "node_modules/.bin/vite"), "dev"],
            cwd=str(wt),
            start_new_session=True,
        )
        try:
            time.sleep(0.15)
            res = run_cmd(
                [sys.executable, str(SCRIPT), "--cwd", str(self.primary), "--branch", "feat/unmerged-dev", "--no-forge"],
                env=self.env,
            )
            self.assertEqual(res.returncode, 2, res.stderr)
            self.assertIn("NOT confirmed", res.stderr)
            # Dev server must still be alive because merge-proof failed!
            self.assertIsNone(dev.poll())
        finally:
            if dev.poll() is None:
                os.killpg(dev.pid, signal.SIGKILL)
                dev.wait(timeout=2)

    def test_merged_branch_dry_run_keep_dev_and_real_teardown(self) -> None:
        wt = self.make_branch_wt("feat/merged-dev", merge=True)
        dev = subprocess.Popen(
            [sys.executable, "-c", "import time; time.sleep(60)", str(wt / "node_modules/.bin/vite"), "dev"],
            cwd=str(wt),
            start_new_session=True,
        )
        try:
            time.sleep(0.15)
            # 1. --dry-run detects dev server, never stops it
            dry = run_cmd(
                [
                    sys.executable,
                    str(SCRIPT),
                    "--cwd",
                    str(self.primary),
                    "--branch",
                    "feat/merged-dev",
                    "--no-forge",
                    "--dry-run",
                ],
                env=self.env,
            )
            self.assertEqual(dry.returncode, 0, dry.stderr)
            dry_data = json.loads(dry.stdout)
            self.assertEqual(dry_data["state"], "dry-run-ready")
            self.assertTrue(any(d["pid"] == dev.pid for d in dry_data["dev_servers_detected"]))
            self.assertEqual(dry_data["dev_servers_stopped"], [])
            self.assertIsNone(dev.poll())

            # 2. --keep-dev defers fail-closed and leaves dev server alive
            keep = run_cmd(
                [
                    sys.executable,
                    str(SCRIPT),
                    "--cwd",
                    str(self.primary),
                    "--branch",
                    "feat/merged-dev",
                    "--no-forge",
                    "--keep-dev",
                ],
                env=self.env,
            )
            self.assertEqual(keep.returncode, 2, keep.stderr)
            self.assertIn("worktree is in use", keep.stderr)
            self.assertIsNone(dev.poll())

            # 3. Real cleanup stops dev server after merge-proof, reports it, removes worktree
            clean = run_cmd(
                [
                    sys.executable,
                    str(SCRIPT),
                    "--cwd",
                    str(self.primary),
                    "--branch",
                    "feat/merged-dev",
                    "--no-forge",
                ],
                env=self.env,
            )
            self.assertEqual(clean.returncode, 0, clean.stderr + clean.stdout)
            clean_data = json.loads(clean.stdout)
            self.assertEqual(clean_data["state"], "cleaned")
            self.assertTrue(len(clean_data["dev_servers_stopped"]) >= 1)
            dev.wait(timeout=3)
            self.assertIsNotNone(dev.poll())
            self.assertFalse(wt.exists())
        finally:
            if dev.poll() is None:
                os.killpg(dev.pid, signal.SIGKILL)
                dev.wait(timeout=2)


class PostMergeCleanupHookResolutionTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = Path(tempfile.mkdtemp(prefix="test-post-merge-hooks-"))
        self.fake_home = self.tmp / "home"
        self.projects_dir = self.fake_home / ".config/worktrunk/projects"
        self.projects_dir.mkdir(parents=True)
        self.agents_dir = self.fake_home / ".config/agents"
        self.agents_dir.mkdir(parents=True)

        # Symlink post-merge-cleanup inside fake ~/.config/worktrunk/projects/ pointing to the real script,
        # replicating ~/.config/worktrunk/projects/post-merge-cleanup -> .dotfiles/.../post-merge-cleanup.
        self.symlinked_script = self.projects_dir / "post-merge-cleanup"
        self.symlinked_script.symlink_to(SCRIPT)

        # Private hook dir lives ONLY beside the symlink (not beside the resolved script target).
        self.app_hook_dir = self.projects_dir / "app-frontend"
        self.app_hook_dir.mkdir()
        self.events_log = self.tmp / "events.jsonl"

        self.batch_script = self.app_hook_dir / "batch"
        self.batch_script.write_text(
            "#!/usr/bin/env python3\n"
            "import json, os, sys\n"
            "with open(os.environ['HOOK_EVENTS_LOG'], 'a', encoding='utf-8') as f:\n"
            "    f.write(json.dumps({'hook': 'batch', 'argv': sys.argv[1:]}) + '\\n')\n",
            encoding="utf-8",
        )
        self.batch_script.chmod(0o755)

        self.linear_script = self.app_hook_dir / "linear_workflow.py"
        self.linear_script.write_text(
            "#!/usr/bin/env python3\n"
            "import json, os, sys\n"
            "with open(os.environ['HOOK_EVENTS_LOG'], 'a', encoding='utf-8') as f:\n"
            "    f.write(json.dumps({'hook': 'linear', 'argv': sys.argv[1:]}) + '\\n')\n"
            "branch = sys.argv[sys.argv.index('--branch') + 1] if '--branch' in sys.argv else ''\n"
            "print(json.dumps({'state': 'observed', 'branch': branch}))\n",
            encoding="utf-8",
        )
        self.linear_script.chmod(0o755)

        self.merge_readiness = self.app_hook_dir / "merge_readiness.py"
        self.merge_readiness.write_text(
            "import json, os\n"
            "def assert_ref_idle(primary, branch):\n"
            "    with open(os.environ['HOOK_EVENTS_LOG'], 'a', encoding='utf-8') as f:\n"
            "        f.write(json.dumps({'hook': 'merge_readiness', 'primary': str(primary), 'branch': branch}) + '\\n')\n"
            "    if os.environ.get('FAKE_REF_BUSY') == '1':\n"
            "        raise RuntimeError('active pipeline on ref')\n",
            encoding="utf-8",
        )

        # Fake `wt` binary for deterministic worktree removal
        self.fake_bin = self.tmp / "bin"
        self.fake_bin.mkdir()
        wt_stub = self.fake_bin / "wt"
        wt_stub.write_text(
            "#!/usr/bin/env python3\n"
            "import json, subprocess, sys\n"
            "args = sys.argv[1:]\n"
            "cwd = None\n"
            "if len(args) >= 2 and args[0] == '-C':\n"
            "    cwd = args[1]\n"
            "    args = args[2:]\n"
            "branch = args[1]\n"
            "out = subprocess.check_output(['git', '-C', cwd, 'worktree', 'list', '--porcelain'], text=True)\n"
            "wt_path = None\n"
            "cur = None\n"
            "for line in out.splitlines():\n"
            "    if line.startswith('worktree '):\n"
            "        cur = line.split(' ', 1)[1]\n"
            "    elif line == f'branch refs/heads/{branch}':\n"
            "        wt_path = cur\n"
            "if wt_path:\n"
            "    subprocess.check_call(['git', '-C', cwd, 'worktree', 'remove', wt_path], stdout=subprocess.DEVNULL)\n"
            "subprocess.check_call(['git', '-C', cwd, 'branch', '-d', branch], stdout=subprocess.DEVNULL)\n"
            "print(json.dumps([{'branch': branch, 'branch_outcome': 'deleted'}]))\n",
            encoding="utf-8",
        )
        wt_stub.chmod(wt_stub.stat().st_mode | stat.S_IEXEC)

        # Minimal fake `glab` returning non-zero so merge proof falls through to git-ancestor
        # while keeping forge checks (`merge_readiness.assert_ref_idle`) enabled.
        glab_stub = self.fake_bin / "glab"
        glab_stub.write_text("#!/usr/bin/env python3\nimport sys\nsys.exit(1)\n", encoding="utf-8")
        glab_stub.chmod(0o755)

        self.base_env = {
            **os.environ,
            "HOME": str(self.fake_home),
            "PATH": f"{self.fake_bin}:{os.environ.get('PATH', '')}",
            "HOOK_EVENTS_LOG": str(self.events_log),
        }
        self.base_env.pop("WORKTRUNK_POST_MERGE_HOOK_DIR", None)
        self.base_env.pop("WORKTRUNK_LINEAR_SCRIPT", None)

    def tearDown(self) -> None:
        shutil.rmtree(self.tmp, ignore_errors=True)

    def _load_cleanup_module(self, script_path: Path, name: str):
        loader = importlib.machinery.SourceFileLoader(name, str(script_path))
        spec = importlib.util.spec_from_loader(name, loader)
        assert spec and spec.loader
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        return mod

    def _make_repo_with_merged_branch(self, name: str, branch: str, *, push_branch: bool = True) -> tuple[Path, Path]:
        bare = self.tmp / f"{name}-origin.git"
        run_cmd(["git", "init", "--bare", "-b", "dev", str(bare)])
        primary = self.tmp / name
        primary.mkdir()
        git(primary, "init", "-b", "dev")
        git(primary, "config", "user.name", "Test User")
        git(primary, "config", "user.email", "test@example.invalid")
        (primary / "README.md").write_text("base\n", encoding="utf-8")
        git(primary, "add", "README.md")
        git(primary, "commit", "-m", "init")
        git(primary, "remote", "add", "origin", str(bare))
        git(primary, "push", "-u", "origin", "dev")

        wt = primary / ".worktrees" / branch.replace("/", "-")
        git(primary, "worktree", "add", "-b", branch, str(wt), "dev")
        (wt / "feature.txt").write_text("done\n", encoding="utf-8")
        git(wt, "add", "feature.txt")
        git(wt, "commit", "-m", "feat: done")
        if push_branch:
            git(wt, "push", "-u", "origin", branch)
        git(primary, "merge", "--ff-only", branch)
        git(primary, "push", "origin", "dev")
        return primary, wt

    def _install_fake_work_repos(self, mapping: dict[str, dict]) -> None:
        (self.agents_dir / "work_repos.py").write_text(
            f"MAPPING = {mapping!r}\n"
            "import os\n"
            "def find_repo_for_path(path):\n"
            "    real = os.path.realpath(path)\n"
            "    for root, meta in MAPPING.items():\n"
            "        if real == os.path.realpath(root) or real.startswith(os.path.realpath(root) + os.sep):\n"
            "            return dict(meta)\n"
            "    return None\n",
            encoding="utf-8",
        )

    def test_resolve_hook_dir_and_linear_script_through_symlink(self) -> None:
        with mock.patch.dict(os.environ, {"HOME": str(self.fake_home)}, clear=False):
            os.environ.pop("WORKTRUNK_POST_MERGE_HOOK_DIR", None)
            os.environ.pop("WORKTRUNK_LINEAR_SCRIPT", None)
            mod = self._load_cleanup_module(self.symlinked_script, "post_merge_cleanup_symlink_unit")
            self.assertEqual(mod.SCRIPT_DIR, self.projects_dir)
            self.assertNotEqual(mod.HOOKS_BASE, self.projects_dir)

            # Repo with private hook dir beside symlink resolves cleanly
            app_meta = {"id": "app-frontend", "linear": True, "cleanup": "custom-mr"}
            resolved_dir = mod.resolve_hook_dir(app_meta)
            self.assertEqual(resolved_dir, self.app_hook_dir)
            self.assertEqual(mod.resolve_linear_script(app_meta, resolved_dir), self.linear_script)
            self.assertTrue(mod.should_retire_batch(app_meta, resolved_dir))

            # Non-hook-dir repo with linear:true resolves the shared linear_workflow.py without batch_retire
            docs_meta = {"id": "shared-docs", "linear": True, "cleanup": "wt-remove"}
            self.assertIsNone(mod.resolve_hook_dir(docs_meta))
            self.assertEqual(mod.resolve_linear_script(docs_meta, None), self.linear_script)
            self.assertFalse(mod.should_retire_batch(docs_meta, None))

            # Explicit retire_batch: False overrides non-wt-remove cleanup; explicit True enables for wt-remove
            self.assertFalse(mod.should_retire_batch({**app_meta, "retire_batch": False}, resolved_dir))
            self.assertTrue(mod.should_retire_batch({**app_meta, "cleanup": "wt-remove", "retire_batch": True}, resolved_dir))
            self.assertFalse(mod.should_retire_batch({**app_meta, "cleanup": "wt-remove"}, resolved_dir))

            # Repo with its own hook dir (e.g. override-only) that lacks linear_workflow.py/batch
            # still falls back to the shared linear_workflow.py without triggering batch_retire.
            override_dir = self.projects_dir / "service-override"
            override_dir.mkdir()
            override_meta = {"id": "service-override", "linear": True, "cleanup": "wt-remove"}
            self.assertEqual(mod.resolve_hook_dir(override_meta), override_dir)
            self.assertEqual(mod.resolve_linear_script(override_meta, override_dir), self.linear_script)
            self.assertFalse(mod.should_retire_batch(override_meta, override_dir))

            # Direct (non-symlinked) load still resolves hooks via ~/.config/worktrunk/projects
            direct_mod = self._load_cleanup_module(SCRIPT, "post_merge_cleanup_direct_unit")
            self.assertEqual(direct_mod.resolve_hook_dir(app_meta), self.app_hook_dir)
            self.assertEqual(direct_mod.resolve_linear_script(docs_meta, None), self.linear_script)

            # Explicit meta["linear_script"] takes precedence over shared discovery
            custom_linear = self.tmp / "custom_linear.py"
            custom_linear.write_text("#!/usr/bin/env python3\n", encoding="utf-8")
            self.assertEqual(
                mod.resolve_linear_script({**docs_meta, "linear_script": str(custom_linear)}, None),
                custom_linear,
            )

    def test_symlinked_cleanup_runs_merge_readiness_batch_retire_and_linear_observe(self) -> None:
        branch = "feat/app-icons"
        primary, wt = self._make_repo_with_merged_branch("app-frontend", branch, push_branch=True)
        self._install_fake_work_repos({
            str(primary): {
                "id": "app-frontend",
                "path": str(primary),
                "forge": "gitlab",
                "default_branch": "dev",
                "linear": True,
                "cleanup": "custom-mr",
            }
        })

        # 1. Active pipeline reported by merge_readiness.assert_ref_idle -> must defer (exit 2)
        busy = run_cmd(
            [sys.executable, str(self.symlinked_script), "--cwd", str(primary), "--branch", branch],
            env={**self.base_env, "FAKE_REF_BUSY": "1"},
        )
        self.assertEqual(busy.returncode, 2, busy.stderr + busy.stdout)
        self.assertIn("GitLab ref-consumer check failed", busy.stderr)
        self.assertIn("active pipeline on ref", busy.stderr)
        self.assertTrue(wt.exists())

        # 2. Idle ref -> runs merge_readiness, deletes remote branch, runs batch retire & linear observe
        self.events_log.unlink(missing_ok=True)
        clean = run_cmd(
            [sys.executable, str(self.symlinked_script), "--cwd", str(primary), "--branch", branch],
            env={**self.base_env, "FAKE_REF_BUSY": "0"},
        )
        self.assertEqual(clean.returncode, 0, clean.stderr + clean.stdout)
        out = json.loads(clean.stdout)
        self.assertEqual(out["state"], "cleaned")
        self.assertEqual(out["remote"]["state"], "deleted")
        self.assertIn("post_hooks", out)
        self.assertEqual(out["post_hooks"]["batch_retire"], "ok")
        self.assertEqual(out["post_hooks"]["linear_observe"], {"state": "observed", "branch": branch})
        self.assertFalse(wt.exists())

        events = [json.loads(line) for line in self.events_log.read_text(encoding="utf-8").splitlines() if line.strip()]
        hooks_seen = [e["hook"] for e in events]
        self.assertEqual(hooks_seen, ["merge_readiness", "batch", "linear"])
        self.assertEqual(events[1]["argv"], ["retire", "--branch", branch])
        self.assertEqual(events[2]["argv"], ["observe", "--root", str(primary.resolve()), "--branch", branch])

    def test_symlinked_cleanup_runs_shared_linear_observe_for_non_hook_dir_repo(self) -> None:
        branch = "feat/docs-update"
        primary, wt = self._make_repo_with_merged_branch("shared-docs", branch, push_branch=False)
        self._install_fake_work_repos({
            str(primary): {
                "id": "shared-docs",
                "path": str(primary),
                "forge": "gitlab",
                "default_branch": "dev",
                "linear": True,
                "cleanup": "wt-remove",
            }
        })

        clean = run_cmd(
            [
                sys.executable,
                str(self.symlinked_script),
                "--cwd",
                str(primary),
                "--branch",
                branch,
                "--no-forge",
                "--keep-remote",
            ],
            env=self.base_env,
        )
        self.assertEqual(clean.returncode, 0, clean.stderr + clean.stdout)
        out = json.loads(clean.stdout)
        self.assertEqual(out["state"], "cleaned")
        self.assertIn("post_hooks", out)
        self.assertNotIn("batch_retire", out["post_hooks"])
        self.assertEqual(out["post_hooks"]["linear_observe"], {"state": "observed", "branch": branch})
        self.assertFalse(wt.exists())


if __name__ == "__main__":
    unittest.main()
