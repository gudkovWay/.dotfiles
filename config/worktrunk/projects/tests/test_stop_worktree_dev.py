#!/usr/bin/env python3
"""Unit tests for stop-worktree-dev."""
from __future__ import annotations

import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unittest

SCRIPT = Path(__file__).resolve().parent.parent / "stop-worktree-dev"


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


def make_fake_proc_entry(
    proc_root: Path,
    pid: int,
    *,
    cwd: Path,
    comm: str,
    argv: list[str],
    pgid: int | None = None,
    cgroup: str = "0::/user.slice/user-1000.slice/session-1.scope\n",
    fd_targets: list[str] | None = None,
) -> None:
    p = proc_root / str(pid)
    p.mkdir(parents=True)
    os.symlink(str(cwd), p / "cwd")
    (p / "comm").write_text(comm + "\n", encoding="utf-8")
    (p / "cmdline").write_bytes(b"\0".join(a.encode("utf-8") for a in argv) + b"\0")
    pg = pgid if pgid is not None else pid
    (p / "stat").write_text(f"{pid} ({comm}) S 1 {pg} {pg} 0 -1 0 0 0 0 0 0 0\n", encoding="utf-8")
    (p / "cgroup").write_text(cgroup, encoding="utf-8")
    fd_dir = p / "fd"
    fd_dir.mkdir()
    for idx, target in enumerate(fd_targets or [], 3):
        os.symlink(target, fd_dir / str(idx))


class StopWorktreeDevTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = Path(tempfile.mkdtemp(prefix="test-stop-dev-"))
        self.wt = self.tmp / "repo" / ".worktrees" / "feat-ui"
        (self.wt / "apps" / "web").mkdir(parents=True)
        self.other = self.tmp / "other"
        self.other.mkdir()

    def tearDown(self) -> None:
        shutil.rmtree(self.tmp, ignore_errors=True)

    def test_classification_matches_dev_servers_and_protects_shells_editors_agents(self) -> None:
        fake_proc = self.tmp / "proc"
        fake_proc.mkdir()
        rt_dir = self.tmp / "run"

        # Should MATCH (disposable dev servers)
        make_fake_proc_entry(
            fake_proc, 1001, cwd=self.wt, comm="python3",
            argv=["python3", "/home/user/.config/worktrunk/projects/dev-session", "--app", "web"],
            cgroup="0::/user.slice/omp-heavy-job-abc123.scope\n",
        )
        make_fake_proc_entry(
            fake_proc, 1002, cwd=self.wt / "apps" / "web", comm="npm",
            argv=["npm", "run", "dev", "-w", "web"],
        )
        make_fake_proc_entry(
            fake_proc, 1003, cwd=self.wt, comm="node",
            argv=["node", str(self.wt / "node_modules/.bin/nuxt"), "dev", "--port", "3000"],
        )
        make_fake_proc_entry(
            fake_proc, 1004, cwd=self.wt, comm="esbuild",
            argv=["/path/@esbuild/linux-x64/bin/esbuild", "--service=0.21.0"],
        )
        make_fake_proc_entry(
            fake_proc, 1005, cwd=self.wt, comm="node",
            argv=["node", "custom-worker.mjs"],
            cgroup="0::/user.slice/omp-heavy-job-def456.scope\n",
        )
        make_fake_proc_entry(
            fake_proc, 1006, cwd=self.wt, comm="python3",
            argv=["python3", "custom-server.py"],
            fd_targets=[str(rt_dir / "wt-demo-localhost" / "3000.lock")],
        )

        # Should NOT MATCH (protected shells, editors, agents, unrelated processes)
        make_fake_proc_entry(fake_proc, 2001, cwd=self.wt, comm="fish", argv=["-fish"])
        make_fake_proc_entry(fake_proc, 2002, cwd=self.wt, comm="bash", argv=["bash"])
        make_fake_proc_entry(fake_proc, 2003, cwd=self.wt, comm="zsh", argv=["zsh"])
        make_fake_proc_entry(fake_proc, 2004, cwd=self.wt, comm="nvim", argv=["nvim", "README.md"])
        make_fake_proc_entry(fake_proc, 2005, cwd=self.wt, comm="vim", argv=["vim", "foo.ts"])
        make_fake_proc_entry(fake_proc, 2006, cwd=self.wt, comm="omp", argv=["omp"])
        make_fake_proc_entry(fake_proc, 2007, cwd=self.wt, comm="agy", argv=["agy"])
        make_fake_proc_entry(fake_proc, 2008, cwd=self.wt, comm="node", argv=["node", "/usr/bin/claude", "--print"])
        make_fake_proc_entry(fake_proc, 2009, cwd=self.wt, comm="codex", argv=["codex"])
        make_fake_proc_entry(fake_proc, 2010, cwd=self.wt, comm="python3", argv=["python3", "train.py"])

        # Outside worktree -> ignored completely
        make_fake_proc_entry(
            fake_proc, 3001, cwd=self.other, comm="npm", argv=["npm", "run", "dev"]
        )

        res = run_cmd(
            [
                sys.executable,
                str(SCRIPT),
                "--worktree",
                str(self.wt),
                "--dry-run",
                "--json",
                "--proc-root",
                str(fake_proc),
                "--runtime-dir",
                str(rt_dir),
            ]
        )
        self.assertEqual(res.returncode, 0, res.stderr)
        data = json.loads(res.stdout)
        matched_pids = {r["pid"] for r in data["matched"]}
        non_dev_pids = {r["pid"] for r in data["non_dev"]}

        self.assertEqual(matched_pids, {1001, 1002, 1003, 1004, 1005, 1006})
        self.assertEqual(non_dev_pids, {2001, 2002, 2003, 2004, 2005, 2006, 2007, 2008, 2009, 2010})
        self.assertNotIn(3001, matched_pids | non_dev_pids)

    def test_zero_stdout_in_default_hook_mode_when_empty(self) -> None:
        res = run_cmd([sys.executable, str(SCRIPT), "--worktree", str(self.wt)])
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual(res.stdout, "")

    def test_real_subprocess_teardown_kills_dev_spares_shell_and_silent_stdout(self) -> None:
        # Spawn a disposable fake vite dev process in its own session inside self.wt
        dev_proc = subprocess.Popen(
            [sys.executable, "-c", "import time; time.sleep(60)", str(self.wt / "node_modules/.bin/vite"), "dev"],
            cwd=str(self.wt),
            start_new_session=True,
        )
        # Spawn a protected bash process in its own session inside self.wt
        shell_proc = subprocess.Popen(
            ["bash", "-c", "sleep 60"],
            cwd=str(self.wt),
            start_new_session=True,
        )
        try:
            time.sleep(0.15)
            # Dry run classifies both accurately without killing either
            dry = run_cmd(
                [sys.executable, str(SCRIPT), "--worktree", str(self.wt), "--dry-run", "--json"]
            )
            self.assertEqual(dry.returncode, 0, dry.stderr)
            dry_data = json.loads(dry.stdout)
            self.assertIn(dev_proc.pid, {r["pid"] for r in dry_data["matched"]})
            self.assertIn(shell_proc.pid, {r["pid"] for r in dry_data["non_dev"]})
            self.assertIsNone(dev_proc.poll())
            self.assertIsNone(shell_proc.poll())

            # Default hook mode: silent stdout, kills dev_proc, spares shell_proc
            stop = run_cmd(
                [sys.executable, str(SCRIPT), "--worktree", str(self.wt), "--timeout", "1.0"]
            )
            self.assertEqual(stop.returncode, 0, stop.stderr)
            self.assertEqual(stop.stdout, "")
            dev_proc.wait(timeout=3)
            self.assertIsNotNone(dev_proc.poll())
            self.assertIsNone(shell_proc.poll())
        finally:
            for p in (dev_proc, shell_proc):
                if p.poll() is None:
                    try:
                        os.killpg(p.pid, signal.SIGKILL)
                    except OSError:
                        p.kill()
                    p.wait(timeout=2)

    def test_sigkill_fallback_when_sigterm_ignored(self) -> None:
        stubborn = subprocess.Popen(
            [
                sys.executable,
                "-c",
                "import signal, time; signal.signal(signal.SIGTERM, signal.SIG_IGN); time.sleep(60)",
                "nuxt dev",
            ],
            cwd=str(self.wt),
            start_new_session=True,
        )
        try:
            time.sleep(0.15)
            res = run_cmd(
                [sys.executable, str(SCRIPT), "--worktree", str(self.wt), "--timeout", "0.2", "--json"]
            )
            self.assertEqual(res.returncode, 0, res.stderr)
            data = json.loads(res.stdout)
            self.assertTrue(any(s["method"] == "SIGTERM+SIGKILL" for s in data["stopped"]))
            stubborn.wait(timeout=3)
            self.assertIsNotNone(stubborn.poll())
        finally:
            if stubborn.poll() is None:
                stubborn.kill()
                stubborn.wait(timeout=2)


if __name__ == "__main__":
    unittest.main()
