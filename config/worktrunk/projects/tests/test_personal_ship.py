#!/usr/bin/env python3
"""Unit tests for personal-ship (`wt ship`): 5-layer fail-closed work-repo guard + ship flow."""
from __future__ import annotations

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parent.parent / "personal-ship"


def run_cmd(args: list[str], *, cwd: Path | None = None, env: dict[str, str] | None = None) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        args,
        cwd=str(cwd) if cwd else None,
        env=env,
        text=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )


def init_repo(path: Path, *, branch: str = "main", remote_url: str | None = None) -> None:
    path.mkdir(parents=True, exist_ok=True)
    run_cmd(["git", "init", "-b", branch], cwd=path)
    run_cmd(["git", "config", "user.name", "Test User"], cwd=path)
    run_cmd(["git", "config", "user.email", "test@example.invalid"], cwd=path)
    (path / "README.md").write_text("hello\n", encoding="utf-8")
    run_cmd(["git", "add", "README.md"], cwd=path)
    run_cmd(["git", "commit", "-m", "init"], cwd=path)
    if remote_url:
        run_cmd(["git", "remote", "add", "origin", remote_url], cwd=path)


class PersonalShipTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = Path(tempfile.mkdtemp(prefix="test-personal-ship-"))
        self.fake_home = self.tmp / "home"
        self.fake_home.mkdir()
        self.work_root = self.fake_home / "dev" / "work"
        self.qol_root = self.fake_home / "dev" / "qol" / "linux"
        self.reg_file = self.fake_home / ".config" / "agents" / "work-repos.yaml"
        self.reg_file.parent.mkdir(parents=True, exist_ok=True)
        self.work_repo = self.work_root / "corp-app"
        self.reg_file.write_text(
            "version: 1\n"
            "repos:\n"
            f"  - id: corp-app\n"
            f"    path: {self.work_repo}\n"
            "    remote: https://git.corp.invalid/team/corp-app.git\n"
            "    default_branch: dev\n",
            encoding="utf-8",
        )
        self.base_env = {
            **os.environ,
            "HOME": str(self.fake_home),
            "XDG_CONFIG_HOME": str(self.fake_home / ".config"),
            "AGENTS_WORK_REPOS_FILE": str(self.reg_file),
            "WT_WORK_ROOTS": str(self.work_root),
            "WT_PERSONAL_ROOTS": str(self.fake_home / "dev" / "qol"),
            "WT_DEPLOY_DIR": str(self.fake_home / ".config" / "worktrunk" / "deploy"),
        }

    def test_layer1_missing_registry_fails_closed(self) -> None:
        repo = self.qol_root / "demo"
        init_repo(repo)
        env = dict(self.base_env)
        env["AGENTS_WORK_REPOS_FILE"] = str(self.tmp / "does-not-exist.yaml")
        res = run_cmd([sys.executable, str(SCRIPT), "--cwd", str(repo), "--dry-run"], env=env)
        self.assertEqual(res.returncode, 2, res.stderr)
        self.assertIn("Fail-closed", res.stderr)

    def test_layer1_corrupt_registry_fails_closed(self) -> None:
        repo = self.qol_root / "demo"
        init_repo(repo)
        bad_reg = self.tmp / "bad.yaml"
        bad_reg.write_text(":::not valid yaml\n\tbad\n", encoding="utf-8")
        env = dict(self.base_env)
        env["AGENTS_WORK_REPOS_FILE"] = str(bad_reg)
        res = run_cmd([sys.executable, str(SCRIPT), "--cwd", str(repo), "--dry-run"], env=env)
        self.assertEqual(res.returncode, 2, res.stderr)
        self.assertIn("Fail-closed", res.stderr)

    def test_layer2_registered_work_repo_and_worktree_refused(self) -> None:
        init_repo(self.work_repo, branch="dev", remote_url="https://git.corp.invalid/team/corp-app.git")
        wt = self.work_repo / ".worktrees" / "feat-x"
        run_cmd(["git", "worktree", "add", "-b", "feat-x", str(wt)], cwd=self.work_repo)
        for target in (self.work_repo, wt):
            res = run_cmd([sys.executable, str(SCRIPT), "--cwd", str(target), "--dry-run"], env=self.base_env)
            self.assertEqual(res.returncode, 2, res.stderr)

    def test_layer3_corporate_host_cloned_into_qol_refused(self) -> None:
        # Even if someone clones a work forge repo into ~/dev/qol, Layer 3 catches the private host!
        sneaky = self.qol_root / "sneaky-corp"
        init_repo(sneaky, remote_url="https://git.corp.invalid/other/secret-service.git")
        res = run_cmd([sys.executable, str(SCRIPT), "--cwd", str(sneaky), "--dry-run"], env=self.base_env)
        self.assertEqual(res.returncode, 2, res.stderr)
        self.assertIn("git.corp.invalid", res.stderr)

    def test_layer4_unregistered_repo_under_dev_work_refused(self) -> None:
        unreg = self.work_root / "unregistered-project"
        init_repo(unreg, remote_url="git@github.com:example/unregistered.git")
        res = run_cmd([sys.executable, str(SCRIPT), "--cwd", str(unreg), "--dry-run"], env=self.base_env)
        self.assertEqual(res.returncode, 2, res.stderr)
        self.assertIn("protected work root", res.stderr)

    def test_layer5_outside_personal_roots_refused_without_opt_in(self) -> None:
        outsider = self.tmp / "random-repo"
        init_repo(outsider)
        res = run_cmd([sys.executable, str(SCRIPT), "--cwd", str(outsider), "--dry-run"], env=self.base_env)
        self.assertEqual(res.returncode, 2, res.stderr)
        self.assertIn("outside personal roots", res.stderr)

    def test_end_to_end_personal_ship_ff_deploy_and_cleanup(self) -> None:
        bare = self.tmp / "remote.git"
        run_cmd(["git", "init", "--bare", "-b", "main", str(bare)])

        repo = self.qol_root / "my-rice"
        init_repo(repo, branch="main", remote_url=str(bare))
        run_cmd(["git", "push", "-u", "origin", "main"], cwd=repo)

        marker = self.tmp / "deployed.txt"
        (repo / ".wt-ship.toml").write_text(
            "[ship]\n"
            'default_branch = "main"\n'
            'verify = ["test -f feature.txt"]\n'
            "\n"
            "[deploy]\n"
            f'install = ["printf \\"%s:%s\\" \\"$WT_DEPLOY_ROOT\\" \\"$WT_DEPLOY_SHA\\" > {marker}"]\n'
            f'health = ["test -s {marker}"]\n',
            encoding="utf-8",
        )
        run_cmd(["git", "add", ".wt-ship.toml"], cwd=repo)
        run_cmd(["git", "commit", "-m", "add ship manifest"], cwd=repo)
        run_cmd(["git", "push", "origin", "main"], cwd=repo)

        wt = repo / ".worktrees" / "feat-theme"
        run_cmd(["git", "worktree", "add", "-b", "feat-theme", str(wt)], cwd=repo)
        (wt / "feature.txt").write_text("ok\n", encoding="utf-8")
        run_cmd(["git", "add", "feature.txt"], cwd=wt)
        run_cmd(["git", "commit", "-m", "feat: add theme"], cwd=wt)

        # Dry run first: zero mutations
        dry = run_cmd([sys.executable, str(SCRIPT), "--cwd", str(wt), "--dry-run", "--json"], env=self.base_env)
        self.assertEqual(dry.returncode, 0, dry.stderr + dry.stdout)
        dry_data = json.loads(dry.stdout)
        self.assertEqual(dry_data["status"], "dry-run")
        self.assertFalse(marker.exists())

        # Real ship! (Remove wt binary from PATH so fallback git worktree remove is deterministic)
        ship_env = dict(self.base_env)
        res = run_cmd([sys.executable, str(SCRIPT), "--cwd", str(wt), "--json"], env=ship_env)
        self.assertEqual(res.returncode, 0, res.stderr + res.stdout)
        data = json.loads(res.stdout)
        self.assertEqual(data["status"], "shipped")
        self.assertEqual(data["deploy"]["status"], "ok")
        self.assertTrue(marker.exists())
        self.assertTrue(marker.read_text(encoding="utf-8").startswith(str(repo.resolve()) + ":"))
        # Verify origin/main matches primary HEAD
        local_head = run_cmd(["git", "rev-parse", "HEAD"], cwd=repo).stdout.strip()
        remote_head = run_cmd(["git", "rev-parse", "refs/heads/main"], cwd=bare).stdout.strip()
        self.assertEqual(local_head, remote_head)
        # Verify worktree cleaned up
        self.assertFalse(wt.exists())

    def test_doctor_works_in_personal_repo_and_refuses_work_repo(self) -> None:
        repo = self.qol_root / "clean-rice"
        init_repo(repo)
        ok = run_cmd([sys.executable, str(SCRIPT), "--cwd", str(repo), "--doctor", "--json"], env=self.base_env)
        self.assertEqual(ok.returncode, 0, ok.stderr)
        payload = json.loads(ok.stdout)
        self.assertEqual(payload["mode"], "doctor")
        self.assertGreaterEqual(payload["repos_scanned"], 1)

        init_repo(self.work_repo, branch="dev")
        refused = run_cmd([sys.executable, str(SCRIPT), "--cwd", str(self.work_repo), "--doctor"], env=self.base_env)
        self.assertEqual(refused.returncode, 2, refused.stderr)


if __name__ == "__main__":
    unittest.main()
