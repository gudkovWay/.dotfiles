#!/usr/bin/env python3
"""Unit tests for post-merge-cleanup dev-server classification and teardown."""
from __future__ import annotations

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


if __name__ == "__main__":
    unittest.main()
