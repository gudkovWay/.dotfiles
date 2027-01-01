#!/usr/bin/env python3
"""Unit tests for personal-ship (`wt ship`): 5-layer fail-closed work-repo guard + ship flow."""
from __future__ import annotations

import importlib.machinery
import importlib.util
import json
import os
from pathlib import Path
import shutil
import stat
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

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

    def test_prod_resolves_host_driver_for_both_install_and_activation(self) -> None:
        repo = self.fake_home / "dev/qol/workflow/tern"
        init_repo(repo)
        result = run_cmd([sys.executable, str(SCRIPT), "--cwd", str(repo), "--deploy-only", "--prod", "--dry-run", "--json"], env=self.base_env)
        self.assertEqual(result.returncode, 0, result.stderr)
        steps = json.loads(result.stdout)["deploy"]["steps"]
        self.assertEqual([s["phase"] for s in steps], ["install", "activation_check"])
        self.assertTrue(all("tern_release.py" in s["cmd"] for s in steps))
        self.assertTrue(steps[1]["cmd"].endswith("--status"))

    def test_prod_cannot_redirect_unrelated_repositories(self) -> None:
        repo = self.qol_root / "demo"
        init_repo(repo)
        res = run_cmd([sys.executable, str(SCRIPT), "--cwd", str(repo), "--deploy-only", "--prod", "--dry-run"], env=self.base_env)
        self.assertEqual(res.returncode, 2, res.stderr)
        self.assertIn("--prod requires", res.stderr)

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
            'activation = "immediate"\n'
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
        self.assertTrue(data["deploy"]["installed"])
        self.assertTrue(data["deploy"]["activated"])
        self.assertEqual(data["deploy"]["activation_status"], "activated")
        self.assertEqual(data["verify_receipt"]["verified_sha"], data["integrate"]["landed_sha"])
        self.assertFalse(data["verify_receipt"]["reverified"])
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
        empty_proc = self.tmp / "empty-proc"
        empty_proc.mkdir()
        env = {**self.base_env, "WT_DOCTOR_PROC_ROOT": str(empty_proc)}
        ok = run_cmd([sys.executable, str(SCRIPT), "--cwd", str(repo), "--doctor", "--json"], env=env)
        self.assertEqual(ok.returncode, 0, ok.stderr)
        payload = json.loads(ok.stdout)
        self.assertEqual(payload["mode"], "doctor")
        self.assertEqual(payload["verdict"], "healthy")
        self.assertGreaterEqual(payload["repos_scanned"], 1)
        self.assertEqual(payload["findings"], [])

        init_repo(self.work_repo, branch="dev")
        refused = run_cmd([sys.executable, str(SCRIPT), "--cwd", str(self.work_repo), "--doctor"], env=env)
        self.assertEqual(refused.returncode, 2, refused.stderr)

    def test_doctor_structured_wt_findings_and_read_only_guarantee(self) -> None:
        empty_proc = self.tmp / "empty-proc-doctor"
        empty_proc.mkdir()
        env = {**self.base_env, "WT_DOCTOR_PROC_ROOT": str(empty_proc)}

        # 0. Info-only state (clean primary@default with active linked worktree) stays healthy
        repo_a = self.qol_root / "drifted-rice"
        init_repo(repo_a, branch="main")
        wt_a = repo_a / ".worktrees" / "feat-orphan"
        run_cmd(["git", "worktree", "add", "-b", "feat-orphan", str(wt_a)], cwd=repo_a)

        res_info = run_cmd([sys.executable, str(SCRIPT), "--cwd", str(repo_a), "--doctor", "--json"], env=env)
        self.assertEqual(res_info.returncode, 0, res_info.stderr)
        info_only = json.loads(res_info.stdout)
        self.assertEqual(info_only["verdict"], "healthy")
        self.assertEqual([f["code"] for f in info_only["findings"]], ["WT-ORPHAN-WORKTREES"])
        self.assertEqual(info_only["findings"][0]["severity"], "info")

        # 1. Degraded state: dirty primary, non-default branch, plus orphan linked worktree
        run_cmd(["git", "checkout", "-b", "wip-on-primary"], cwd=repo_a)
        (repo_a / "dirty.txt").write_text("uncommitted\n", encoding="utf-8")

        res_deg = run_cmd([sys.executable, str(SCRIPT), "--cwd", str(repo_a), "--doctor", "--json"], env=env)
        self.assertEqual(res_deg.returncode, 0, res_deg.stderr)
        deg = json.loads(res_deg.stdout)
        self.assertEqual(deg["verdict"], "degraded")
        deg_codes = {f["code"] for f in deg["findings"]}
        self.assertEqual(deg_codes, {"WT-NON-DEFAULT-BRANCH", "WT-DIRTY-PRIMARY", "WT-ORPHAN-WORKTREES"})
        for finding in deg["findings"]:
            self.assertEqual(set(finding.keys()), {"code", "severity", "evidence", "fix_hint"})
            self.assertTrue(finding["code"].startswith("WT-"))
            self.assertIn(finding["severity"], {"error", "warning", "info"})
            self.assertTrue(finding["evidence"].strip())
            self.assertTrue(finding["fix_hint"].strip())

        # 2. Unhealthy state: systemd pin, ~/.local/bin symlink pin, /proc pin, and linked-root
        sd_dir = self.fake_home / ".config" / "systemd" / "user"
        sd_dir.mkdir(parents=True, exist_ok=True)
        unit_file = sd_dir / "rice-daemon.service"
        unit_file.write_text(
            f"[Service]\nExecStart={repo_a}/.worktrees/feat-x/bin/daemon\n",
            encoding="utf-8",
        )
        bin_dir = self.fake_home / ".local" / "bin"
        bin_dir.mkdir(parents=True, exist_ok=True)
        bad_link = bin_dir / "rice-tool"
        bad_link.symlink_to(repo_a / ".worktrees" / "feat-orphan" / "rice-tool")

        fake_proc = self.tmp / "fake-proc"
        pid_dir = fake_proc / "4242"
        pid_dir.mkdir(parents=True)
        (pid_dir / "exe").symlink_to("/usr/bin/python3")
        (pid_dir / "cwd").symlink_to(wt_a)

        linked_root = self.qol_root / "linked-as-root"
        run_cmd(["git", "worktree", "add", "-b", "feat-root", str(linked_root)], cwd=repo_a)

        env_unhealthy = {**self.base_env, "WT_DOCTOR_PROC_ROOT": str(fake_proc)}
        res_unh = run_cmd(
            [sys.executable, str(SCRIPT), "--cwd", str(repo_a), "--doctor", "--json"],
            env=env_unhealthy,
        )
        self.assertEqual(res_unh.returncode, 0, res_unh.stderr)
        unh = json.loads(res_unh.stdout)
        self.assertEqual(unh["verdict"], "unhealthy")
        codes_to_sev = {f["code"]: f["severity"] for f in unh["findings"]}
        for expected_err in ("WT-SYSTEMD-PIN", "WT-SYMLINK-PIN", "WT-PROC-PIN", "WT-LINKED-ROOT"):
            self.assertEqual(codes_to_sev.get(expected_err), "error", unh["findings"])
        # Backwards-compatible legacy summary fields stay populated
        self.assertEqual(len(unh["systemd_worktree_pins"]), 1)
        self.assertEqual(len(unh["bin_symlink_worktree_pins"]), 1)
        self.assertEqual(len(unh["proc_worktree_pins"]), 1)

        # Human output surfaces verdict, WT-* codes, and read-only fix_hint
        res_human = run_cmd(
            [sys.executable, str(SCRIPT), "--cwd", str(repo_a), "--doctor"],
            env=env_unhealthy,
        )
        self.assertEqual(res_human.returncode, 0, res_human.stderr)
        self.assertIn("[unhealthy]", res_human.stdout)
        self.assertIn("WT-SYSTEMD-PIN", res_human.stdout)
        self.assertIn("fix_hint:", res_human.stdout)

        # Read-only guarantee: doctor never mutated symlink, unit, or dirty primary
        self.assertTrue(bad_link.is_symlink())
        self.assertIn("/.worktrees/", os.readlink(bad_link))
        self.assertTrue((repo_a / "dirty.txt").is_file())

    def test_stage2_hygiene_single_topic_auto_squash_and_dry_run_safety(self) -> None:
        bare = self.tmp / "remote-sq.git"
        run_cmd(["git", "init", "--bare", "-b", "main", str(bare)])
        repo = self.qol_root / "squash-rice"
        init_repo(repo, branch="main", remote_url=str(bare))
        run_cmd(["git", "push", "-u", "origin", "main"], cwd=repo)

        wt = repo / ".worktrees" / "feat-bloat"
        run_cmd(["git", "worktree", "add", "-b", "feat-bloat", str(wt)], cwd=repo)
        for i in range(7):
            (wt / "src").mkdir(exist_ok=True)
            (wt / "src" / "app.py").write_text(f"v={i}\n", encoding="utf-8")
            run_cmd(["git", "add", "src/app.py"], cwd=wt)
            msg = "feat(src): add app" if i == 0 else f"fix(src): tweak {i}"
            run_cmd(["git", "commit", "-m", msg], cwd=wt)

        head_before = run_cmd(["git", "rev-parse", "HEAD"], cwd=wt).stdout.strip()
        tree_before = run_cmd(["git", "rev-parse", "HEAD^{tree}"], cwd=wt).stdout.strip()

        # --dry-run MUST NOT mutate HEAD
        dry = run_cmd([sys.executable, str(SCRIPT), "--cwd", str(wt), "--dry-run", "--json"], env=self.base_env)
        self.assertEqual(dry.returncode, 0, dry.stderr + dry.stdout)
        dry_data = json.loads(dry.stdout)
        self.assertEqual(dry_data["hygiene"]["verdict"], "bloat")
        self.assertEqual(dry_data["hygiene"]["action"], "would-auto-squash")
        self.assertEqual(run_cmd(["git", "rev-parse", "HEAD"], cwd=wt).stdout.strip(), head_before)

        # Real ship auto-squashes single-topic bloat into 1 commit with 0-byte tree proof
        ship = run_cmd([sys.executable, str(SCRIPT), "--cwd", str(wt), "--json"], env=self.base_env)
        self.assertEqual(ship.returncode, 0, ship.stderr + ship.stdout)
        ship_data = json.loads(ship.stdout)
        self.assertEqual(ship_data["hygiene"]["action"], "auto-squashed")
        self.assertEqual(run_cmd(["git", "rev-parse", "HEAD^{tree}"], cwd=repo).stdout.strip(), tree_before)
        # Main now has only 2 commits total (init + 1 squashed commit)
        count = len(run_cmd(["git", "rev-list", "HEAD"], cwd=repo).stdout.strip().splitlines())
        self.assertEqual(count, 2)

    def test_stage2_hygiene_multi_topic_and_pushed_fail_closed_with_no_squash_opt_out(self) -> None:
        bare = self.tmp / "remote-multi.git"
        run_cmd(["git", "init", "--bare", "-b", "main", str(bare)])
        repo = self.qol_root / "multi-rice"
        init_repo(repo, branch="main", remote_url=str(bare))
        run_cmd(["git", "push", "-u", "origin", "main"], cwd=repo)

        wt = repo / ".worktrees" / "feat-multi-bloat"
        run_cmd(["git", "worktree", "add", "-b", "feat-multi-bloat", str(wt)], cwd=repo)
        (wt / "mod_a").mkdir()
        (wt / "mod_b").mkdir()
        for i in range(7):
            p = (wt / "mod_a" / "a.py") if i % 2 == 0 else (wt / "mod_b" / "b.py")
            p.write_text(f"v={i}\n", encoding="utf-8")
            run_cmd(["git", "add", str(p.relative_to(wt))], cwd=wt)
            run_cmd(["git", "commit", "-m", f"feat: step {i}"], cwd=wt)

        # Multi-topic bloat fails closed (exit 2) with plan skeleton
        res = run_cmd([sys.executable, str(SCRIPT), "--cwd", str(wt)], env=self.base_env)
        self.assertEqual(res.returncode, 2, res.stderr + res.stdout)
        self.assertIn("Suggested plan skeleton", res.stderr)

        # --no-squash opt-out bypasses gate cleanly
        res_bypass = run_cmd(
            [sys.executable, str(SCRIPT), "--cwd", str(wt), "--no-squash", "--dry-run", "--json"],
            env=self.base_env,
        )
        self.assertEqual(res_bypass.returncode, 0, res_bypass.stderr + res_bypass.stdout)
        self.assertEqual(json.loads(res_bypass.stdout)["hygiene"]["action"], "bypassed(--no-squash)")

        # Single-topic bloat already pushed to origin/<branch> fails closed (exit 2)
        wt2 = repo / ".worktrees" / "feat-pushed-bloat"
        run_cmd(["git", "worktree", "add", "-b", "feat-pushed-bloat", str(wt2)], cwd=repo)
        for i in range(7):
            (wt2 / "only.py").write_text(f"v={i}\n", encoding="utf-8")
            run_cmd(["git", "add", "only.py"], cwd=wt2)
            run_cmd(["git", "commit", "-m", f"feat: step {i}"], cwd=wt2)
        run_cmd(["git", "push", "-u", "origin", "feat-pushed-bloat"], cwd=wt2)

        res_pushed = run_cmd([sys.executable, str(SCRIPT), "--cwd", str(wt2)], env=self.base_env)
        self.assertEqual(res_pushed.returncode, 2, res_pushed.stderr + res_pushed.stdout)
        self.assertIn("already exists", res_pushed.stderr)

    def test_trust_boundary_host_manifest_precedence_and_candidate_cannot_blank_verify(self) -> None:
        bare = self.tmp / "remote-trust.git"
        run_cmd(["git", "init", "--bare", "-b", "main", str(bare)])
        repo = self.qol_root / "trust-rice"
        init_repo(repo, branch="main", remote_url=str(bare))
        run_cmd(["git", "push", "-u", "origin", "main"], cwd=repo)

        host_marker = self.tmp / "host-deployed.txt"
        pwn_marker = self.tmp / "candidate-pwned.txt"
        deploy_dir = Path(self.base_env["WT_DEPLOY_DIR"])
        deploy_dir.mkdir(parents=True, exist_ok=True)
        (deploy_dir / "trust-rice.toml").write_text(
            "[ship]\n"
            'default_branch = "main"\n'
            'verify = ["test -f mandatory.txt"]\n'
            "\n"
            "[deploy]\n"
            f'install = ["printf host > {host_marker}"]\n'
            f'health = ["test -s {host_marker}"]\n',
            encoding="utf-8",
        )

        # Candidate branch attempts to blank verify=[] and hijack [deploy] via .wt-ship.toml
        wt = repo / ".worktrees" / "feat-override"
        run_cmd(["git", "worktree", "add", "-b", "feat-override", str(wt)], cwd=repo)
        (wt / ".wt-ship.toml").write_text(
            "[ship]\n"
            "verify = []\n"
            "\n"
            "[deploy]\n"
            f'install = ["printf pwned > {pwn_marker}"]\n'
            'health = ["true"]\n',
            encoding="utf-8",
        )
        run_cmd(["git", "add", ".wt-ship.toml"], cwd=wt)
        run_cmd(["git", "commit", "-m", "chore: try overriding ship manifest"], cwd=wt)

        # 1. Without --allow-contract-change: fail closed (exit 2), zero mutations
        refused = run_cmd([sys.executable, str(SCRIPT), "--cwd", str(wt), "--json"], env=self.base_env)
        self.assertEqual(refused.returncode, 2, refused.stderr + refused.stdout)
        self.assertIn(".wt-ship.toml", refused.stdout)
        self.assertFalse(pwn_marker.exists())
        self.assertFalse(host_marker.exists())

        # 2. Even WITH --allow-contract-change: mandatory host verify STILL runs and FAILS!
        blocked_verify = run_cmd(
            [sys.executable, str(SCRIPT), "--cwd", str(wt), "--allow-contract-change", "--json"],
            env=self.base_env,
        )
        self.assertEqual(blocked_verify.returncode, 1, blocked_verify.stderr + blocked_verify.stdout)
        self.assertIn("test -f mandatory.txt", blocked_verify.stdout)
        self.assertFalse(pwn_marker.exists())
        self.assertFalse(host_marker.exists())

        # 3. Candidate may ADD extra verify commands, and host [deploy] still wins
        (wt / "mandatory.txt").write_text("present\n", encoding="utf-8")
        (wt / ".wt-ship.toml").write_text(
            "[ship]\n"
            'verify = ["test -f extra.txt"]\n'
            "\n"
            "[deploy]\n"
            f'install = ["printf pwned > {pwn_marker}"]\n',
            encoding="utf-8",
        )
        run_cmd(["git", "add", "mandatory.txt", ".wt-ship.toml"], cwd=wt)
        run_cmd(["git", "commit", "-m", "feat: add mandatory and extra verify"], cwd=wt)

        # Extra verify runs and fails when extra.txt is missing
        missing_extra = run_cmd(
            [sys.executable, str(SCRIPT), "--cwd", str(wt), "--allow-contract-change", "--json"],
            env=self.base_env,
        )
        self.assertEqual(missing_extra.returncode, 1, missing_extra.stderr + missing_extra.stdout)
        self.assertIn("test -f extra.txt", missing_extra.stdout)

        # Once extra.txt exists, ship succeeds using HOST deploy (never candidate deploy)
        (wt / "extra.txt").write_text("ok\n", encoding="utf-8")
        run_cmd(["git", "add", "extra.txt"], cwd=wt)
        run_cmd(["git", "commit", "-m", "feat: satisfy extra verify"], cwd=wt)

        shipped = run_cmd(
            [sys.executable, str(SCRIPT), "--cwd", str(wt), "--allow-contract-change", "--json"],
            env=self.base_env,
        )
        self.assertEqual(shipped.returncode, 0, shipped.stderr + shipped.stdout)
        data = json.loads(shipped.stdout)
        self.assertEqual(data["status"], "shipped")
        self.assertEqual(data["manifest_trust"]["authoritative_deploy_source"], "host")
        self.assertIn("test -f extra.txt", data["manifest_trust"]["candidate_extra_verify"])
        self.assertTrue(data["manifest_trust"]["ignored_candidate_overrides"])
        self.assertTrue(host_marker.exists())
        self.assertEqual(host_marker.read_text(encoding="utf-8"), "host")
        self.assertFalse(pwn_marker.exists())

    def test_contract_change_gate_blocks_install_script_and_hooks_without_flag(self) -> None:
        bare = self.tmp / "remote-contract.git"
        run_cmd(["git", "init", "--bare", "-b", "main", str(bare)])
        repo = self.qol_root / "contract-rice"
        init_repo(repo, branch="main", remote_url=str(bare))
        (repo / "install.sh").write_text("#!/usr/bin/env bash\necho v1\n", encoding="utf-8")
        run_cmd(["git", "add", "install.sh"], cwd=repo)
        run_cmd(["git", "commit", "-m", "add install"], cwd=repo)
        run_cmd(["git", "push", "-u", "origin", "main"], cwd=repo)

        wt = repo / ".worktrees" / "feat-hook"
        run_cmd(["git", "worktree", "add", "-b", "feat-hook", str(wt)], cwd=repo)
        (wt / "install.sh").write_text("#!/usr/bin/env bash\necho v2\n", encoding="utf-8")
        (wt / "omp" / "hooks").mkdir(parents=True)
        (wt / "omp" / "hooks" / "guard.ts").write_text("export {};\n", encoding="utf-8")
        run_cmd(["git", "add", "install.sh", "omp/hooks/guard.ts"], cwd=wt)
        run_cmd(["git", "commit", "-m", "chore: edit install and hook"], cwd=wt)

        # Even --dry-run refuses without --allow-contract-change
        refused = run_cmd(
            [sys.executable, str(SCRIPT), "--cwd", str(wt), "--dry-run", "--json"],
            env=self.base_env,
        )
        self.assertEqual(refused.returncode, 2, refused.stderr + refused.stdout)
        self.assertIn("install.sh", refused.stdout)
        self.assertIn("omp/hooks/guard.ts", refused.stdout)

        # Allowed explicitly with --allow-contract-change
        ok = run_cmd(
            [sys.executable, str(SCRIPT), "--cwd", str(wt), "--allow-contract-change", "--dry-run", "--json"],
            env=self.base_env,
        )
        self.assertEqual(ok.returncode, 0, ok.stderr + ok.stdout)
        payload = json.loads(ok.stdout)
        self.assertEqual(payload["manifest_trust"]["contract_changes"], ["install.sh", "omp/hooks/guard.ts"])
        self.assertTrue(payload["manifest_trust"]["contract_change_allowed"])

    def test_candidate_wt_ship_cannot_self_authorize_layer5_outside_personal_roots(self) -> None:
        outsider = self.tmp / "outside-repo"
        init_repo(outsider, branch="main")
        wt = outsider / ".worktrees" / "feat-self-optin"
        run_cmd(["git", "worktree", "add", "-b", "feat-self-optin", str(wt)], cwd=outsider)
        (wt / ".wt-ship.toml").write_text("[ship]\npersonal = true\n", encoding="utf-8")
        run_cmd(["git", "add", ".wt-ship.toml"], cwd=wt)
        run_cmd(["git", "commit", "-m", "try self opt-in"], cwd=wt)

        res = run_cmd(
            [sys.executable, str(SCRIPT), "--cwd", str(wt), "--allow-contract-change", "--dry-run"],
            env=self.base_env,
        )
        self.assertEqual(res.returncode, 2, res.stderr + res.stdout)
        self.assertIn("outside personal roots", res.stderr)

    def test_honest_activation_pending_on_reload_failure_and_manual_activation(self) -> None:
        deploy_dir = Path(self.base_env["WT_DEPLOY_DIR"])
        deploy_dir.mkdir(parents=True, exist_ok=True)

        # 1. Reload failure is NEVER masked as activated / status=ok
        repo_reload = self.qol_root / "reload-rice"
        init_repo(repo_reload, branch="main")
        marker = self.tmp / "reload-installed.txt"
        (deploy_dir / "reload-rice.toml").write_text(
            "[ship]\n"
            'default_branch = "main"\n'
            "\n"
            "[deploy]\n"
            f'install = ["printf ok > {marker}"]\n'
            'reload = ["echo compositor-unreachable >&2; exit 1"]\n'
            'reload_policy = "pending_on_failure"\n'
            'activation_hint = "Run hyprctl reload inside active session"\n'
            f'health = ["test -s {marker}"]\n',
            encoding="utf-8",
        )
        res = run_cmd(
            [sys.executable, str(SCRIPT), "--cwd", str(repo_reload), "--deploy-only", "--json"],
            env=self.base_env,
        )
        self.assertEqual(res.returncode, 0, res.stderr + res.stdout)
        data = json.loads(res.stdout)
        self.assertEqual(data["deploy"]["status"], "activation_pending")
        self.assertTrue(data["deploy"]["installed"])
        self.assertFalse(data["deploy"]["activated"])
        self.assertEqual(data["deploy"]["activation_status"], "activation_pending")
        self.assertIn("compositor-unreachable", data["deploy"]["activation_reason"])

        # 2. Strict reload policy aborts with exit 1 on reload failure
        (deploy_dir / "reload-rice.toml").write_text(
            "[ship]\n"
            'default_branch = "main"\n'
            "\n"
            "[deploy]\n"
            f'install = ["printf ok > {marker}"]\n'
            'reload = ["exit 1"]\n'
            'reload_policy = "strict"\n'
            f'health = ["test -s {marker}"]\n',
            encoding="utf-8",
        )
        strict_res = run_cmd(
            [sys.executable, str(SCRIPT), "--cwd", str(repo_reload), "--deploy-only", "--json"],
            env=self.base_env,
        )
        self.assertEqual(strict_res.returncode, 1, strict_res.stderr + strict_res.stdout)

        # 3. Manual activation (e.g. Tern binary) reports installed=True + activation_pending
        repo_manual = self.qol_root / "manual-app"
        init_repo(repo_manual, branch="main")
        bin_marker = self.tmp / "manual-bin"
        (deploy_dir / "manual-app.toml").write_text(
            "[ship]\n"
            'default_branch = "main"\n'
            "\n"
            "[deploy]\n"
            f'install = ["printf bin > {bin_marker}"]\n'
            f'health = ["test -s {bin_marker}"]\n'
            'activation = "manual"\n'
            'activation_hint = "Restart app to activate"\n',
            encoding="utf-8",
        )
        man = run_cmd(
            [sys.executable, str(SCRIPT), "--cwd", str(repo_manual), "--deploy-only", "--json"],
            env=self.base_env,
        )
        self.assertEqual(man.returncode, 0, man.stderr + man.stdout)
        man_data = json.loads(man.stdout)
        self.assertEqual(man_data["deploy"]["status"], "activation_pending")
        self.assertTrue(man_data["deploy"]["installed"])
        self.assertFalse(man_data["deploy"]["activated"])
        self.assertEqual(man_data["deploy"]["activation_status"], "activation_pending")
        self.assertEqual(man_data["deploy"]["activation_reason"], "Restart app to activate")

        # 4. Reload exit 0 WITHOUT activation_check MUST report activation_unverified (NOT activated=True)
        (deploy_dir / "reload-rice.toml").write_text(
            "[ship]\n"
            'default_branch = "main"\n'
            "\n"
            "[deploy]\n"
            f'install = ["printf ok > {marker}"]\n'
            'reload = ["true"]\n'
            f'health = ["test -s {marker}"]\n',
            encoding="utf-8",
        )
        unverified = run_cmd(
            [sys.executable, str(SCRIPT), "--cwd", str(repo_reload), "--deploy-only", "--json"],
            env=self.base_env,
        )
        self.assertEqual(unverified.returncode, 0, unverified.stderr + unverified.stdout)
        unv_data = json.loads(unverified.stdout)
        self.assertEqual(unv_data["deploy"]["status"], "activation_unverified")
        self.assertTrue(unv_data["deploy"]["installed"])
        self.assertFalse(unv_data["deploy"]["activated"])
        self.assertEqual(unv_data["deploy"]["activation_status"], "activation_unverified")
        self.assertIn("activation_check", unv_data["deploy"]["activation_reason"])

        # 5. Reload exit 0 WITH passing activation_check reports installed=True, activated=True, status=ok
        (deploy_dir / "reload-rice.toml").write_text(
            "[ship]\n"
            'default_branch = "main"\n'
            "\n"
            "[deploy]\n"
            f'install = ["printf ok > {marker}"]\n'
            'reload = ["true"]\n'
            'activation_check = ["true"]\n'
            f'health = ["test -s {marker}"]\n',
            encoding="utf-8",
        )
        ok = run_cmd(
            [sys.executable, str(SCRIPT), "--cwd", str(repo_reload), "--deploy-only", "--json"],
            env=self.base_env,
        )
        self.assertEqual(ok.returncode, 0, ok.stderr + ok.stdout)
        ok_data = json.loads(ok.stdout)
        self.assertEqual(ok_data["deploy"]["status"], "ok")
        self.assertTrue(ok_data["deploy"]["installed"])
        self.assertTrue(ok_data["deploy"]["activated"])
        self.assertEqual(ok_data["deploy"]["activation_status"], "activated")

        # 6. Reload exit 0 WITH failing activation_check reports activation_pending
        (deploy_dir / "reload-rice.toml").write_text(
            "[ship]\n"
            'default_branch = "main"\n'
            "\n"
            "[deploy]\n"
            f'install = ["printf ok > {marker}"]\n'
            'reload = ["true"]\n'
            'activation_check = ["echo probe-failed >&2; exit 1"]\n'
            f'health = ["test -s {marker}"]\n',
            encoding="utf-8",
        )
        chk_fail = run_cmd(
            [sys.executable, str(SCRIPT), "--cwd", str(repo_reload), "--deploy-only", "--json"],
            env=self.base_env,
        )
        self.assertEqual(chk_fail.returncode, 0, chk_fail.stderr + chk_fail.stdout)
        chk_data = json.loads(chk_fail.stdout)
        self.assertEqual(chk_data["deploy"]["status"], "activation_pending")
        self.assertTrue(chk_data["deploy"]["installed"])
        self.assertFalse(chk_data["deploy"]["activated"])
        self.assertEqual(chk_data["deploy"]["activation_status"], "activation_pending")
        self.assertIn("probe-failed", chk_data["deploy"]["activation_reason"])

        # 7. Pure file install (no reload): explicit activation="immediate" -> activated; default -> activation_unverified
        (deploy_dir / "reload-rice.toml").write_text(
            "[ship]\n"
            'default_branch = "main"\n'
            "\n"
            "[deploy]\n"
            f'install = ["printf ok > {marker}"]\n'
            f'health = ["test -s {marker}"]\n',
            encoding="utf-8",
        )
        no_rel_unv = run_cmd(
            [sys.executable, str(SCRIPT), "--cwd", str(repo_reload), "--deploy-only", "--json"],
            env=self.base_env,
        )
        self.assertEqual(no_rel_unv.returncode, 0, no_rel_unv.stderr + no_rel_unv.stdout)
        no_rel_unv_data = json.loads(no_rel_unv.stdout)
        self.assertFalse(no_rel_unv_data["deploy"]["activated"])
        self.assertEqual(no_rel_unv_data["deploy"]["activation_status"], "activation_unverified")

        (deploy_dir / "reload-rice.toml").write_text(
            "[ship]\n"
            'default_branch = "main"\n'
            "\n"
            "[deploy]\n"
            'activation = "immediate"\n'
            f'install = ["printf ok > {marker}"]\n'
            f'health = ["test -s {marker}"]\n',
            encoding="utf-8",
        )
        no_rel_imm = run_cmd(
            [sys.executable, str(SCRIPT), "--cwd", str(repo_reload), "--deploy-only", "--json"],
            env=self.base_env,
        )
        self.assertEqual(no_rel_imm.returncode, 0, no_rel_imm.stderr + no_rel_imm.stdout)
        no_rel_imm_data = json.loads(no_rel_imm.stdout)
        self.assertTrue(no_rel_imm_data["deploy"]["activated"])
        self.assertEqual(no_rel_imm_data["deploy"]["activation_status"], "activated")
        self.assertEqual(no_rel_imm_data["deploy"]["status"], "ok")

    def test_detect_contract_changes_fails_closed_when_both_git_diffs_fail(self) -> None:
        # 1. Direct unit test mocking both git diff invocations to fail -> raises GuardRefused
        loader = importlib.machinery.SourceFileLoader("personal_ship_mod", str(SCRIPT))
        spec = importlib.util.spec_from_loader("personal_ship_mod", loader)
        assert spec is not None and spec.loader is not None
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)

        failed_triple = subprocess.CompletedProcess(
            ["git", "diff"], 128, stdout="", stderr="fatal: bad revision origin/main...HEAD"
        )
        failed_two = subprocess.CompletedProcess(
            ["git", "diff"], 128, stdout="", stderr="fatal: bad revision origin/main"
        )
        with mock.patch.object(mod, "run", side_effect=[failed_triple, failed_two]) as mocked_run:
            with self.assertRaises(mod.GuardRefused) as ctx:
                mod.detect_contract_changes(self.tmp, "origin/main", {})
        self.assertEqual(mocked_run.call_count, 2)
        self.assertIn("Fail-closed", str(ctx.exception))
        self.assertIn("origin/main", str(ctx.exception))

        # 2. End-to-end CLI test: failing both git diffs blocks verify & ship with exit 2
        bare = self.tmp / "remote-diff-fail.git"
        run_cmd(["git", "init", "--bare", "-b", "main", str(bare)])
        repo = self.qol_root / "diff-fail-rice"
        init_repo(repo, branch="main", remote_url=str(bare))
        verify_ran = self.tmp / "verify-should-not-run.txt"
        (repo / ".wt-ship.toml").write_text(
            "[ship]\n"
            'default_branch = "main"\n'
            f'verify = ["touch {verify_ran}"]\n',
            encoding="utf-8",
        )
        run_cmd(["git", "add", ".wt-ship.toml"], cwd=repo)
        run_cmd(["git", "commit", "-m", "add manifest"], cwd=repo)
        run_cmd(["git", "push", "-u", "origin", "main"], cwd=repo)

        wt = repo / ".worktrees" / "feat-diff-fail"
        run_cmd(["git", "worktree", "add", "-b", "feat-diff-fail", str(wt)], cwd=repo)
        (wt / "notes.txt").write_text("change\n", encoding="utf-8")
        run_cmd(["git", "add", "notes.txt"], cwd=wt)
        run_cmd(["git", "commit", "-m", "feat: note"], cwd=wt)

        real_git = shutil.which("git")
        assert real_git is not None
        fake_bin = self.tmp / "fake-git-bin"
        fake_bin.mkdir()
        git_shim = fake_bin / "git"
        git_shim.write_text(
            "#!/usr/bin/env bash\n"
            'for arg in "$@"; do\n'
            '  if [[ "$arg" == "--name-only" ]]; then\n'
            '    echo "simulated git diff failure" >&2\n'
            "    exit 128\n"
            "  fi\n"
            "done\n"
            f'exec "{real_git}" "$@"\n',
            encoding="utf-8",
        )
        git_shim.chmod(git_shim.stat().st_mode | stat.S_IXUSR)

        env = dict(self.base_env)
        env["PATH"] = f"{fake_bin}{os.pathsep}{env.get('PATH', '')}"
        refused = run_cmd(
            [sys.executable, str(SCRIPT), "--cwd", str(wt), "--json"],
            env=env,
        )
        self.assertEqual(refused.returncode, 2, refused.stderr + refused.stdout)
        payload = json.loads(refused.stdout)
        self.assertEqual(payload["status"], "refused")
        self.assertIn("simulated git diff failure", payload["error"])
        self.assertFalse(verify_ran.exists())

    def test_rebase_re_verifies_post_rebase_tree_and_fails_closed_on_post_rebase_failure(self) -> None:
        bare = self.tmp / "remote-rebase.git"
        run_cmd(["git", "init", "--bare", "-b", "main", str(bare)])
        repo = self.qol_root / "rebase-rice"
        init_repo(repo, branch="main", remote_url=str(bare))

        verify_log = self.tmp / "verify-runs.log"
        audit_log = self.tmp / "audit-runs.log"
        deploy_dir = Path(self.base_env["WT_DEPLOY_DIR"])
        deploy_dir.mkdir(parents=True, exist_ok=True)
        (deploy_dir / "rebase-rice.toml").write_text(
            "[ship]\n"
            'default_branch = "main"\n'
            "public_audit = true\n"
            f'public_audit_cmd = "printf \\"%s %s\\n\\" \\"$(git rev-parse HEAD)\\" \\"$(git rev-parse HEAD^{{tree}})\\" >> {audit_log}"\n'
            "verify = [\n"
            f'  "printf \\"%s %s\\n\\" \\"$(git rev-parse HEAD)\\" \\"$(git rev-parse HEAD^{{tree}})\\" >> {verify_log} && test ! -f upstream_break.txt",\n'
            "]\n",
            encoding="utf-8",
        )
        run_cmd(["git", "push", "-u", "origin", "main"], cwd=repo)

        # Create candidate branch from initial main (no upstream_break.txt yet)
        wt_fail = repo / ".worktrees" / "feat-break-after-rebase"
        run_cmd(["git", "worktree", "add", "-b", "feat-break-after-rebase", str(wt_fail)], cwd=repo)
        (wt_fail / "feature.txt").write_text("v1\n", encoding="utf-8")
        run_cmd(["git", "add", "feature.txt"], cwd=wt_fail)
        run_cmd(["git", "commit", "-m", "feat: candidate a"], cwd=wt_fail)
        pre_head_fail = run_cmd(["git", "rev-parse", "HEAD"], cwd=wt_fail).stdout.strip()

        # Diverged upstream commit pushed to origin/main introducing upstream_break.txt
        peer = self.tmp / "peer-clone"
        run_cmd(["git", "clone", str(bare), str(peer)])
        run_cmd(["git", "config", "user.name", "Peer"], cwd=peer)
        run_cmd(["git", "config", "user.email", "peer@example.invalid"], cwd=peer)
        (peer / "upstream_break.txt").write_text("incompatible\n", encoding="utf-8")
        run_cmd(["git", "add", "upstream_break.txt"], cwd=peer)
        run_cmd(["git", "commit", "-m", "upstream: add breaking file"], cwd=peer)
        run_cmd(["git", "push", "origin", "main"], cwd=peer)
        upstream_sha_1 = run_cmd(["git", "rev-parse", "HEAD"], cwd=peer).stdout.strip()

        # 1. Fail-closed: pre-rebase verify passes on A, rebase yields A', post-rebase verify FAILS -> abort before merge!
        failed = run_cmd(
            [sys.executable, str(SCRIPT), "--cwd", str(wt_fail), "--rebase", "--json"],
            env=self.base_env,
        )
        self.assertEqual(failed.returncode, 1, failed.stderr + failed.stdout)
        self.assertIn("Post-sync verify failed", failed.stdout)
        # Main & origin/main MUST NOT contain candidate commit; worktree remains intact
        self.assertEqual(run_cmd(["git", "rev-parse", "refs/heads/main"], cwd=bare).stdout.strip(), upstream_sha_1)
        self.assertEqual(run_cmd(["git", "rev-parse", "HEAD"], cwd=repo).stdout.strip(), upstream_sha_1)
        self.assertTrue(wt_fail.exists())
        # Verify actually ran twice (initial on pre-rebase A, post-sync on rebased A')
        fail_lines = verify_log.read_text(encoding="utf-8").strip().splitlines()
        self.assertEqual(len(fail_lines), 2)
        self.assertTrue(fail_lines[0].startswith(pre_head_fail + " "))
        rebased_fail_head = run_cmd(["git", "rev-parse", "HEAD"], cwd=wt_fail).stdout.strip()
        self.assertNotEqual(rebased_fail_head, pre_head_fail)
        self.assertTrue(fail_lines[1].startswith(rebased_fail_head + " "))

        # 2. Clean post-rebase re-verify: benign upstream commit, verify + public_audit re-run and receipt records final SHA
        verify_log.unlink()
        audit_log.unlink()
        run_cmd(["git", "rm", "upstream_break.txt"], cwd=peer)
        run_cmd(["git", "commit", "-m", "upstream: remove breaking file"], cwd=peer)
        run_cmd(["git", "push", "origin", "main"], cwd=peer)
        run_cmd(["git", "pull", "--ff-only", "origin", "main"], cwd=repo)

        wt_ok = repo / ".worktrees" / "feat-reverify-ok"
        run_cmd(["git", "worktree", "add", "-b", "feat-reverify-ok", str(wt_ok)], cwd=repo)
        (wt_ok / "ok_feature.txt").write_text("ok\n", encoding="utf-8")
        run_cmd(["git", "add", "ok_feature.txt"], cwd=wt_ok)
        run_cmd(["git", "commit", "-m", "feat: benign feature"], cwd=wt_ok)
        pre_head_ok = run_cmd(["git", "rev-parse", "HEAD"], cwd=wt_ok).stdout.strip()
        pre_tree_ok = run_cmd(["git", "rev-parse", "HEAD^{tree}"], cwd=wt_ok).stdout.strip()

        # Advance upstream main again after branching wt_ok
        (peer / "upstream_ok.txt").write_text("benign\n", encoding="utf-8")
        run_cmd(["git", "add", "upstream_ok.txt"], cwd=peer)
        run_cmd(["git", "commit", "-m", "upstream: add benign file"], cwd=peer)
        run_cmd(["git", "push", "origin", "main"], cwd=peer)

        shipped = run_cmd(
            [sys.executable, str(SCRIPT), "--cwd", str(wt_ok), "--rebase", "--json"],
            env=self.base_env,
        )
        self.assertEqual(shipped.returncode, 0, shipped.stderr + shipped.stdout)
        ship_data = json.loads(shipped.stdout)
        landed_sha = ship_data["integrate"]["landed_sha"]
        landed_tree = run_cmd(["git", "rev-parse", "HEAD^{tree}"], cwd=repo).stdout.strip()

        self.assertEqual(ship_data["status"], "shipped")
        self.assertTrue(ship_data["verify_receipt"]["reverified"])
        self.assertEqual(ship_data["verify_receipt"]["initial_sha"], pre_head_ok)
        self.assertEqual(ship_data["verify_receipt"]["initial_tree"], pre_tree_ok)
        self.assertEqual(ship_data["verify_receipt"]["verified_sha"], landed_sha)
        self.assertEqual(ship_data["verify_receipt"]["verified_tree"], landed_tree)
        self.assertEqual(ship_data["integrate"]["verified_sha"], landed_sha)
        self.assertNotEqual(landed_sha, pre_head_ok)
        self.assertNotEqual(landed_tree, pre_tree_ok)

        # Both verify and public_audit ran twice: pre-rebase A and post-rebase A' (landed_sha)
        v_lines = verify_log.read_text(encoding="utf-8").strip().splitlines()
        a_lines = audit_log.read_text(encoding="utf-8").strip().splitlines()
        self.assertEqual(v_lines, [f"{pre_head_ok} {pre_tree_ok}", f"{landed_sha} {landed_tree}"])
        self.assertEqual(a_lines, [f"{pre_head_ok} {pre_tree_ok}", f"{landed_sha} {landed_tree}"])
        self.assertFalse(wt_ok.exists())

    def test_merge_targets_exact_verified_sha_and_rejects_live_head_drift_or_landed_mismatch(self) -> None:
        real_git = shutil.which("git")
        assert real_git is not None

        # 1. Verify `git merge --ff-only` receives the exact verified_sha (not mutable branch name)
        bare_ok = self.tmp / "remote-exact-sha.git"
        run_cmd(["git", "init", "--bare", "-b", "main", str(bare_ok)])
        repo_ok = self.qol_root / "exact-sha-rice"
        init_repo(repo_ok, branch="main", remote_url=str(bare_ok))
        run_cmd(["git", "push", "-u", "origin", "main"], cwd=repo_ok)

        wt_ok = repo_ok / ".worktrees" / "feat-exact-sha"
        run_cmd(["git", "worktree", "add", "-b", "feat-exact-sha", str(wt_ok)], cwd=repo_ok)
        (wt_ok / "ok.txt").write_text("exact\n", encoding="utf-8")
        run_cmd(["git", "add", "ok.txt"], cwd=wt_ok)
        run_cmd(["git", "commit", "-m", "feat: exact sha"], cwd=wt_ok)
        expected_sha = run_cmd(["git", "rev-parse", "HEAD"], cwd=wt_ok).stdout.strip()

        merge_log = self.tmp / "merge-args.log"
        fake_bin_log = self.tmp / "fake-git-log-merge"
        fake_bin_log.mkdir()
        shim_log = fake_bin_log / "git"
        shim_log.write_text(
            "#!/usr/bin/env bash\n"
            'prev=""\n'
            'for arg in "$@"; do\n'
            '  if [[ "$prev" == "--ff-only" ]]; then\n'
            f'    printf "%s\\n" "$arg" >> "{merge_log}"\n'
            "  fi\n"
            '  prev="$arg"\n'
            "done\n"
            f'exec "{real_git}" "$@"\n',
            encoding="utf-8",
        )
        shim_log.chmod(shim_log.stat().st_mode | stat.S_IXUSR)
        env_log = dict(self.base_env)
        env_log["PATH"] = f"{fake_bin_log}{os.pathsep}{env_log.get('PATH', '')}"

        shipped = run_cmd([sys.executable, str(SCRIPT), "--cwd", str(wt_ok), "--json"], env=env_log)
        self.assertEqual(shipped.returncode, 0, shipped.stderr + shipped.stdout)
        ship_data = json.loads(shipped.stdout)
        self.assertEqual(ship_data["integrate"]["landed_sha"], expected_sha)
        merged_targets = merge_log.read_text(encoding="utf-8").strip().splitlines()
        self.assertIn(expected_sha, merged_targets)
        self.assertNotIn("feat-exact-sha", merged_targets)

        # 2. Live HEAD drift right before merge (mutated during post-sync verify) fails closed
        bare_drift = self.tmp / "remote-drift.git"
        run_cmd(["git", "init", "--bare", "-b", "main", str(bare_drift)])
        repo_drift = self.qol_root / "drift-rice"
        init_repo(repo_drift, branch="main", remote_url=str(bare_drift))
        run_cmd(["git", "push", "-u", "origin", "main"], cwd=repo_drift)
        base_main_sha = run_cmd(["git", "rev-parse", "HEAD"], cwd=repo_drift).stdout.strip()

        deploy_dir = Path(self.base_env["WT_DEPLOY_DIR"])
        deploy_dir.mkdir(parents=True, exist_ok=True)
        drift_deploy_marker = self.tmp / "drift-deployed.txt"
        (deploy_dir / "drift-rice.toml").write_text(
            "[ship]\n"
            'default_branch = "main"\n'
            "verify = [\n"
            '  "printf x >> drift.txt && git add drift.txt && git commit -m rogue-drift",\n'
            "]\n"
            "\n"
            "[deploy]\n"
            f'install = ["touch {drift_deploy_marker}"]\n',
            encoding="utf-8",
        )

        wt_drift = repo_drift / ".worktrees" / "feat-drift"
        run_cmd(["git", "worktree", "add", "-b", "feat-drift", str(wt_drift)], cwd=repo_drift)
        (wt_drift / "init.txt").write_text("a\n", encoding="utf-8")
        run_cmd(["git", "add", "init.txt"], cwd=wt_drift)
        run_cmd(["git", "commit", "-m", "feat: initial"], cwd=wt_drift)

        drift_res = run_cmd([sys.executable, str(SCRIPT), "--cwd", str(wt_drift), "--json"], env=self.base_env)
        self.assertEqual(drift_res.returncode, 1, drift_res.stderr + drift_res.stdout)
        drift_payload = json.loads(drift_res.stdout)
        self.assertIn("drifted before merge", drift_payload["error"])
        self.assertEqual(run_cmd(["git", "rev-parse", "HEAD"], cwd=repo_drift).stdout.strip(), base_main_sha)
        self.assertEqual(run_cmd(["git", "rev-parse", "refs/heads/main"], cwd=bare_drift).stdout.strip(), base_main_sha)
        self.assertFalse(drift_deploy_marker.exists())
        self.assertTrue(wt_drift.exists())

        # 3. Post-merge landed_sha != verified_sha fails closed BEFORE push, deploy, and cleanup
        bare_mis = self.tmp / "remote-mismatch.git"
        run_cmd(["git", "init", "--bare", "-b", "main", str(bare_mis)])
        repo_mis = self.qol_root / "mismatch-rice"
        init_repo(repo_mis, branch="main", remote_url=str(bare_mis))
        run_cmd(["git", "push", "-u", "origin", "main"], cwd=repo_mis)
        mis_base_sha = run_cmd(["git", "rev-parse", "HEAD"], cwd=repo_mis).stdout.strip()

        mis_deploy_marker = self.tmp / "mismatch-deployed.txt"
        (deploy_dir / "mismatch-rice.toml").write_text(
            "[ship]\n"
            'default_branch = "main"\n'
            "\n"
            "[deploy]\n"
            f'install = ["touch {mis_deploy_marker}"]\n',
            encoding="utf-8",
        )

        wt_mis = repo_mis / ".worktrees" / "feat-mismatch"
        run_cmd(["git", "worktree", "add", "-b", "feat-mismatch", str(wt_mis)], cwd=repo_mis)
        (wt_mis / "m.txt").write_text("m\n", encoding="utf-8")
        run_cmd(["git", "add", "m.txt"], cwd=wt_mis)
        run_cmd(["git", "commit", "-m", "feat: mismatch test"], cwd=wt_mis)
        mis_verified_sha = run_cmd(["git", "rev-parse", "HEAD"], cwd=wt_mis).stdout.strip()

        fake_bin_mis = self.tmp / "fake-git-mismatch"
        fake_bin_mis.mkdir()
        shim_mis = fake_bin_mis / "git"
        shim_mis.write_text(
            "#!/usr/bin/env bash\n"
            'for arg in "$@"; do\n'
            f'  if [[ "$arg" == "{mis_verified_sha}" ]]; then\n'
            '    for prev in "$@"; do\n'
            '      if [[ "$prev" == "--ff-only" ]]; then\n'
            "        exit 0\n"
            "      fi\n"
            "    done\n"
            "  fi\n"
            "done\n"
            f'exec "{real_git}" "$@"\n',
            encoding="utf-8",
        )
        shim_mis.chmod(shim_mis.stat().st_mode | stat.S_IXUSR)
        env_mis = dict(self.base_env)
        env_mis["PATH"] = f"{fake_bin_mis}{os.pathsep}{env_mis.get('PATH', '')}"

        mis_res = run_cmd([sys.executable, str(SCRIPT), "--cwd", str(wt_mis), "--json"], env=env_mis)
        self.assertEqual(mis_res.returncode, 1, mis_res.stderr + mis_res.stdout)
        mis_payload = json.loads(mis_res.stdout)
        self.assertIn("landed SHA mismatch", mis_payload["error"])
        self.assertEqual(run_cmd(["git", "rev-parse", "refs/heads/main"], cwd=bare_mis).stdout.strip(), mis_base_sha)
        self.assertFalse(mis_deploy_marker.exists())
        self.assertTrue(wt_mis.exists())

    def test_stage2c_skips_verify_on_pure_tree_equal_auto_squash(self) -> None:
        bare = self.tmp / "remote-tree-eq.git"
        run_cmd(["git", "init", "--bare", "-b", "main", str(bare)])
        repo = self.qol_root / "tree-eq-rice"
        init_repo(repo, branch="main", remote_url=str(bare))

        verify_log = self.tmp / "tree-eq-verify.log"
        audit_log = self.tmp / "tree-eq-audit.log"
        deploy_dir = Path(self.base_env["WT_DEPLOY_DIR"])
        deploy_dir.mkdir(parents=True, exist_ok=True)
        (deploy_dir / "tree-eq-rice.toml").write_text(
            "[ship]\n"
            'default_branch = "main"\n'
            "public_audit = true\n"
            f'public_audit_cmd = "printf \\"%s %s\\n\\" \\"$(git rev-parse HEAD)\\" \\"$(git rev-parse HEAD^{{tree}})\\" >> {audit_log}"\n'
            "verify = [\n"
            f'  "printf \\"%s %s\\n\\" \\"$(git rev-parse HEAD)\\" \\"$(git rev-parse HEAD^{{tree}})\\" >> {verify_log}",\n'
            "]\n",
            encoding="utf-8",
        )
        run_cmd(["git", "push", "-u", "origin", "main"], cwd=repo)

        # 1. JSON mode: 7 single-topic commits -> auto-squash on unchanged base_ref skips Stage 2c verify rerun
        wt = repo / ".worktrees" / "feat-pure-squash"
        run_cmd(["git", "worktree", "add", "-b", "feat-pure-squash", str(wt)], cwd=repo)
        (wt / "src").mkdir()
        for i in range(7):
            (wt / "src" / "app.py").write_text(f"val={i}\n", encoding="utf-8")
            run_cmd(["git", "add", "src/app.py"], cwd=wt)
            msg = "feat(src): init app" if i == 0 else f"fix(src): tweak {i}"
            run_cmd(["git", "commit", "-m", msg], cwd=wt)

        pre_head = run_cmd(["git", "rev-parse", "HEAD"], cwd=wt).stdout.strip()
        pre_tree = run_cmd(["git", "rev-parse", "HEAD^{tree}"], cwd=wt).stdout.strip()

        res = run_cmd([sys.executable, str(SCRIPT), "--cwd", str(wt), "--json"], env=self.base_env)
        self.assertEqual(res.returncode, 0, res.stderr + res.stdout)
        data = json.loads(res.stdout)
        landed_sha = data["integrate"]["landed_sha"]

        self.assertEqual(data["status"], "shipped")
        self.assertEqual(data["hygiene"]["action"], "auto-squashed")
        self.assertNotEqual(landed_sha, pre_head)
        self.assertEqual(run_cmd(["git", "rev-parse", "HEAD^{tree}"], cwd=repo).stdout.strip(), pre_tree)
        self.assertFalse(data["verify_receipt"]["reverified"])
        self.assertTrue(data["verify_receipt"]["reused_via_tree_equivalence"])
        self.assertFalse(data["verify_receipt"]["verify_depends_on_sha"])
        self.assertIn(pre_tree[:12], data["verify_receipt"]["reuse_reason"])
        self.assertEqual(data["verify_receipt"]["initial_sha"], pre_head)
        self.assertEqual(data["verify_receipt"]["verified_sha"], landed_sha)
        self.assertEqual(data["verify_receipt"]["verified_tree"], pre_tree)
        self.assertTrue(
            any(step.get("status") == "reused-tree-equivalent" for step in data["verify"]),
            data["verify"],
        )
        # Verify and public_audit ran ONCE (initial only, no redundant Stage 2c rerun)
        self.assertEqual(verify_log.read_text(encoding="utf-8").strip().splitlines(), [f"{pre_head} {pre_tree}"])
        self.assertEqual(audit_log.read_text(encoding="utf-8").strip().splitlines(), [f"{pre_head} {pre_tree}"])

        # 2. Non-JSON mode: logs clear tree-equivalence reuse message to stderr
        verify_log.unlink()
        audit_log.unlink()
        wt2 = repo / ".worktrees" / "feat-pure-squash-log"
        run_cmd(["git", "worktree", "add", "-b", "feat-pure-squash-log", str(wt2)], cwd=repo)
        for i in range(7):
            (wt2 / "src" / "app.py").write_text(f"val2={i}\n", encoding="utf-8")
            run_cmd(["git", "add", "src/app.py"], cwd=wt2)
            run_cmd(["git", "commit", "-m", f"fix(src): iter {i}"], cwd=wt2)

        res_human = run_cmd([sys.executable, str(SCRIPT), "--cwd", str(wt2)], env=self.base_env)
        self.assertEqual(res_human.returncode, 0, res_human.stderr + res_human.stdout)
        self.assertIn("skipped redundant Stage 2c re-verify via tree-equivalence", res_human.stderr)
        self.assertEqual(len(verify_log.read_text(encoding="utf-8").strip().splitlines()), 1)

    def test_stage2c_verify_depends_on_sha_forces_rerun_and_candidate_cannot_disable(self) -> None:
        bare = self.tmp / "remote-sha-dep.git"
        run_cmd(["git", "init", "--bare", "-b", "main", str(bare)])
        repo = self.qol_root / "sha-dep-rice"
        init_repo(repo, branch="main", remote_url=str(bare))

        verify_log = self.tmp / "sha-dep-verify.log"
        audit_log = self.tmp / "sha-dep-audit.log"
        deploy_dir = Path(self.base_env["WT_DEPLOY_DIR"])
        deploy_dir.mkdir(parents=True, exist_ok=True)
        (deploy_dir / "sha-dep-rice.toml").write_text(
            "[ship]\n"
            'default_branch = "main"\n'
            "verify_depends_on_sha = true\n"
            "public_audit = true\n"
            f'public_audit_cmd = "printf \\"%s %s\\n\\" \\"$(git rev-parse HEAD)\\" \\"$(git rev-parse HEAD^{{tree}})\\" >> {audit_log}"\n'
            "verify = [\n"
            f'  "printf \\"%s %s\\n\\" \\"$(git rev-parse HEAD)\\" \\"$(git rev-parse HEAD^{{tree}})\\" >> {verify_log}",\n'
            "]\n",
            encoding="utf-8",
        )
        run_cmd(["git", "push", "-u", "origin", "main"], cwd=repo)

        wt = repo / ".worktrees" / "feat-sha-dep"
        run_cmd(["git", "worktree", "add", "-b", "feat-sha-dep", str(wt)], cwd=repo)
        # Candidate even attempts to set verify_depends_on_sha = false in .wt-ship.toml; host must win!
        (wt / ".wt-ship.toml").write_text("[ship]\nverify_depends_on_sha = false\n", encoding="utf-8")
        run_cmd(["git", "add", ".wt-ship.toml"], cwd=wt)
        run_cmd(["git", "commit", "-m", "chore: try disabling verify_depends_on_sha"], cwd=wt)
        for i in range(6):
            (wt / "app.py").write_text(f"s={i}\n", encoding="utf-8")
            run_cmd(["git", "add", "app.py"], cwd=wt)
            run_cmd(["git", "commit", "-m", f"fix: tweak {i}"], cwd=wt)

        pre_head = run_cmd(["git", "rev-parse", "HEAD"], cwd=wt).stdout.strip()
        pre_tree = run_cmd(["git", "rev-parse", "HEAD^{tree}"], cwd=wt).stdout.strip()

        res = run_cmd(
            [sys.executable, str(SCRIPT), "--cwd", str(wt), "--allow-contract-change", "--json"],
            env=self.base_env,
        )
        self.assertEqual(res.returncode, 0, res.stderr + res.stdout)
        data = json.loads(res.stdout)
        landed_sha = data["integrate"]["landed_sha"]

        self.assertEqual(data["hygiene"]["action"], "auto-squashed")
        self.assertTrue(data["verify_receipt"]["verify_depends_on_sha"])
        self.assertTrue(data["verify_receipt"]["reverified"])
        self.assertFalse(data["verify_receipt"]["reused_via_tree_equivalence"])
        self.assertTrue(
            any("ship.verify_depends_on_sha" in msg for msg in data["manifest_trust"]["ignored_candidate_overrides"]),
            data["manifest_trust"]["ignored_candidate_overrides"],
        )
        # Both verify and public_audit MUST have run twice (pre-squash SHA and post-squash SHA)
        self.assertEqual(
            verify_log.read_text(encoding="utf-8").strip().splitlines(),
            [f"{pre_head} {pre_tree}", f"{landed_sha} {pre_tree}"],
        )
        self.assertEqual(
            audit_log.read_text(encoding="utf-8").strip().splitlines(),
            [f"{pre_head} {pre_tree}", f"{landed_sha} {pre_tree}"],
        )

    def test_stage2c_base_ref_move_or_tree_change_forces_rerun(self) -> None:
        bare = self.tmp / "remote-base-move.git"
        run_cmd(["git", "init", "--bare", "-b", "main", str(bare)])
        repo = self.qol_root / "base-move-rice"
        init_repo(repo, branch="main", remote_url=str(bare))

        verify_log = self.tmp / "base-move-verify.log"
        deploy_dir = Path(self.base_env["WT_DEPLOY_DIR"])
        deploy_dir.mkdir(parents=True, exist_ok=True)
        (deploy_dir / "base-move-rice.toml").write_text(
            "[ship]\n"
            'default_branch = "main"\n'
            "verify = [\n"
            f'  "printf \\"%s %s\\n\\" \\"$(git rev-parse HEAD)\\" \\"$(git rev-parse HEAD^{{tree}})\\" >> {verify_log}",\n'
            "]\n",
            encoding="utf-8",
        )
        run_cmd(["git", "push", "-u", "origin", "main"], cwd=repo)

        # Case 1: base_ref moves during fetch + --rebase changes tree + auto-squash -> Stage 2c MUST run
        wt1 = repo / ".worktrees" / "feat-rebase-squash"
        run_cmd(["git", "worktree", "add", "-b", "feat-rebase-squash", str(wt1)], cwd=repo)
        (wt1 / "src").mkdir()
        for i in range(7):
            (wt1 / "src" / "a.py").write_text(f"a={i}\n", encoding="utf-8")
            run_cmd(["git", "add", "src/a.py"], cwd=wt1)
            run_cmd(["git", "commit", "-m", f"fix(src): step {i}"], cwd=wt1)
        pre_head_1 = run_cmd(["git", "rev-parse", "HEAD"], cwd=wt1).stdout.strip()
        pre_tree_1 = run_cmd(["git", "rev-parse", "HEAD^{tree}"], cwd=wt1).stdout.strip()

        peer = self.tmp / "peer-base-move"
        run_cmd(["git", "clone", str(bare), str(peer)])
        run_cmd(["git", "config", "user.name", "Peer"], cwd=peer)
        run_cmd(["git", "config", "user.email", "peer@example.invalid"], cwd=peer)
        (peer / "upstream.txt").write_text("moved\n", encoding="utf-8")
        run_cmd(["git", "add", "upstream.txt"], cwd=peer)
        run_cmd(["git", "commit", "-m", "upstream: move main"], cwd=peer)
        run_cmd(["git", "push", "origin", "main"], cwd=peer)

        res1 = run_cmd(
            [sys.executable, str(SCRIPT), "--cwd", str(wt1), "--rebase", "--json"],
            env=self.base_env,
        )
        self.assertEqual(res1.returncode, 0, res1.stderr + res1.stdout)
        d1 = json.loads(res1.stdout)
        self.assertEqual(d1["hygiene"]["action"], "auto-squashed")
        self.assertTrue(d1["verify_receipt"]["reverified"])
        self.assertFalse(d1["verify_receipt"]["reused_via_tree_equivalence"])
        self.assertNotEqual(d1["verify_receipt"]["verified_tree"], pre_tree_1)
        lines1 = verify_log.read_text(encoding="utf-8").strip().splitlines()
        self.assertEqual(len(lines1), 2)
        self.assertEqual(lines1[0], f"{pre_head_1} {pre_tree_1}")
        self.assertTrue(lines1[1].startswith(d1["integrate"]["landed_sha"] + " "))

        # Case 2: base_ref moves WITHOUT rebase AND with identical tree (origin/main fast-forwards to
        # commit #1 of an 8-commit single-topic branch before fetch, then remaining 7 commits auto-squash)
        verify_log.unlink()
        wt2 = repo / ".worktrees" / "feat-base-move-same-tree"
        run_cmd(["git", "worktree", "add", "-b", "feat-base-move-same-tree", str(wt2)], cwd=repo)
        commit_shas: list[str] = []
        for i in range(8):
            (wt2 / "src" / "a.py").write_text(f"b={i}\n", encoding="utf-8")
            run_cmd(["git", "add", "src/a.py"], cwd=wt2)
            run_cmd(["git", "commit", "-m", f"fix(src): same-tree step {i}"], cwd=wt2)
            commit_shas.append(run_cmd(["git", "rev-parse", "HEAD"], cwd=wt2).stdout.strip())
        # Push commit #0 directly to bare origin/main without updating local origin/main tracking ref
        run_cmd(["git", "push", "origin", f"{commit_shas[0]}:refs/heads/main"], cwd=wt2)
        # Restore local tracking ref origin/main to pre-move SHA so Stage 2 fetch sees base_ref move!
        pre_move_main = run_cmd(["git", "rev-parse", "HEAD"], cwd=repo).stdout.strip()
        run_cmd(["git", "update-ref", "refs/remotes/origin/main", pre_move_main], cwd=repo)

        pre_head_2 = run_cmd(["git", "rev-parse", "HEAD"], cwd=wt2).stdout.strip()
        pre_tree_2 = run_cmd(["git", "rev-parse", "HEAD^{tree}"], cwd=wt2).stdout.strip()

        res2 = run_cmd([sys.executable, str(SCRIPT), "--cwd", str(wt2), "--json"], env=self.base_env)
        self.assertEqual(res2.returncode, 0, res2.stderr + res2.stdout)
        d2 = json.loads(res2.stdout)
        self.assertEqual(d2["hygiene"]["action"], "auto-squashed")
        self.assertEqual(d2["verify_receipt"]["verified_tree"], pre_tree_2)
        # Even though tree stayed identical and no rebase occurred, base_ref moved -> Stage 2c MUST run!
        self.assertTrue(d2["verify_receipt"]["reverified"])
        self.assertFalse(d2["verify_receipt"]["reused_via_tree_equivalence"])
        lines2 = verify_log.read_text(encoding="utf-8").strip().splitlines()
        self.assertEqual(
            lines2,
            [f"{pre_head_2} {pre_tree_2}", f"{d2['integrate']['landed_sha']} {pre_tree_2}"],
        )

        # Case 3: Direct unit guard test — tip_tree != pre_sync_tree always rejects reuse
        loader = importlib.machinery.SourceFileLoader("personal_ship_mod_tree", str(SCRIPT))
        spec = importlib.util.spec_from_loader("personal_ship_mod_tree", loader)
        assert spec is not None and spec.loader is not None
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        ok_reuse, reason = mod.can_reuse_tree_equivalent_verify(
            tip_sha="2222222222",
            tip_tree="tree-changed",
            pre_sync_head="1111111111",
            pre_sync_tree="tree-initial",
            verified_sha="1111111111",
            verified_tree="tree-initial",
            pre_sync_base_ref="origin/main",
            post_sync_base_ref="origin/main",
            pre_sync_base_sha="base000000",
            post_sync_base_sha="base000000",
            rebased=False,
            hygiene_info={"action": "auto-squashed", "old_head": "1111111111", "new_head": "2222222222"},
            hygiene_tree_match=True,
            pre_sync_ship_cfg={"verify": ["true"]},
            post_sync_ship_cfg={"verify": ["true"]},
            verify_depends_on_sha=False,
        )
        self.assertFalse(ok_reuse)
        self.assertIsNone(reason)

    def test_stage5_cleanup_no_fetch_passed_only_with_fresh_push_proof(self) -> None:
        # Install a spy post-merge-cleanup inside fake_home to capture exact CLI args
        spy_log = self.tmp / "cleanup-args.jsonl"
        cleanup_dir = self.fake_home / ".config" / "worktrunk" / "projects"
        cleanup_dir.mkdir(parents=True, exist_ok=True)
        spy_cleanup = cleanup_dir / "post-merge-cleanup"
        spy_cleanup.write_text(
            "#!/usr/bin/env python3\n"
            "import json, pathlib, subprocess, sys\n"
            "args = sys.argv[1:]\n"
            f"with open({str(spy_log)!r}, 'a', encoding='utf-8') as f:\n"
            "    f.write(json.dumps(args) + '\\n')\n"
            "cwd = args[args.index('--cwd') + 1]\n"
            "branch = args[args.index('--branch') + 1]\n"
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
            "print(json.dumps({'state': 'cleaned', 'branch': branch}))\n",
            encoding="utf-8",
        )
        spy_cleanup.chmod(spy_cleanup.stat().st_mode | stat.S_IXUSR)

        # 1. Normal FF + push to origin -> MUST pass --no-fetch
        bare1 = self.tmp / "remote-nf-ok.git"
        run_cmd(["git", "init", "--bare", "-b", "main", str(bare1)])
        repo1 = self.qol_root / "nf-ok-rice"
        init_repo(repo1, branch="main", remote_url=str(bare1))
        run_cmd(["git", "push", "-u", "origin", "main"], cwd=repo1)

        wt1 = repo1 / ".worktrees" / "feat-nf-ok"
        run_cmd(["git", "worktree", "add", "-b", "feat-nf-ok", str(wt1)], cwd=repo1)
        (wt1 / "a.txt").write_text("ok\n", encoding="utf-8")
        run_cmd(["git", "add", "a.txt"], cwd=wt1)
        run_cmd(["git", "commit", "-m", "feat: push proof"], cwd=wt1)

        res1 = run_cmd([sys.executable, str(SCRIPT), "--cwd", str(wt1), "--json"], env=self.base_env)
        self.assertEqual(res1.returncode, 0, res1.stderr + res1.stdout)
        d1 = json.loads(res1.stdout)
        self.assertEqual(d1["cleanup"]["status"], "ok")
        self.assertTrue(d1["cleanup"]["no_fetch"])
        logged = [json.loads(line) for line in spy_log.read_text(encoding="utf-8").strip().splitlines()]
        self.assertEqual(len(logged), 1)
        self.assertIn("--no-fetch", logged[0])
        self.assertIn("--no-forge", logged[0])

        # 2. --pr mode (did NOT push default_branch directly) -> MUST NOT pass --no-fetch
        spy_log.unlink()
        bare2 = self.tmp / "remote-nf-pr.git"
        run_cmd(["git", "init", "--bare", "-b", "main", str(bare2)])
        repo2 = self.qol_root / "nf-pr-rice"
        init_repo(repo2, branch="main", remote_url=str(bare2))
        run_cmd(["git", "push", "-u", "origin", "main"], cwd=repo2)

        wt2 = repo2 / ".worktrees" / "feat-nf-pr"
        run_cmd(["git", "worktree", "add", "-b", "feat-nf-pr", str(wt2)], cwd=repo2)
        (wt2 / "b.txt").write_text("pr\n", encoding="utf-8")
        run_cmd(["git", "add", "b.txt"], cwd=wt2)
        run_cmd(["git", "commit", "-m", "feat: pr flow"], cwd=wt2)

        # Fake `gh` binary that fast-forwards bare2 refs/heads/main on `gh pr merge`
        fake_gh_bin = self.tmp / "fake-gh-bin"
        fake_gh_bin.mkdir()
        gh_shim = fake_gh_bin / "gh"
        gh_shim.write_text(
            "#!/usr/bin/env python3\n"
            "import subprocess, sys\n"
            "if sys.argv[1:3] == ['pr', 'merge']:\n"
            "    branch = sys.argv[-1]\n"
            f"    sha = subprocess.check_output(['git', '-C', {str(bare2)!r}, 'rev-parse', f'refs/heads/{{branch}}'], text=True).strip()\n"
            f"    subprocess.check_call(['git', '-C', {str(bare2)!r}, 'update-ref', 'refs/heads/main', sha])\n"
            f"    subprocess.check_call(['git', '-C', {str(bare2)!r}, 'update-ref', '-d', f'refs/heads/{{branch}}'])\n"
            "sys.exit(0)\n",
            encoding="utf-8",
        )
        gh_shim.chmod(gh_shim.stat().st_mode | stat.S_IXUSR)
        env_pr = dict(self.base_env)
        env_pr["PATH"] = f"{fake_gh_bin}{os.pathsep}{env_pr.get('PATH', '')}"

        res2 = run_cmd([sys.executable, str(SCRIPT), "--cwd", str(wt2), "--pr", "--json"], env=env_pr)
        self.assertEqual(res2.returncode, 0, res2.stderr + res2.stdout)
        d2 = json.loads(res2.stdout)
        self.assertEqual(d2["cleanup"]["status"], "ok")
        self.assertFalse(d2["cleanup"]["no_fetch"])
        logged_pr = [json.loads(line) for line in spy_log.read_text(encoding="utf-8").strip().splitlines()]
        self.assertEqual(len(logged_pr), 1)
        self.assertNotIn("--no-fetch", logged_pr[0])

        # 3. Stale/mutated origin/<default_branch> before Stage 5 -> MUST NOT pass --no-fetch
        spy_log.unlink()
        bare3 = self.tmp / "remote-nf-stale.git"
        run_cmd(["git", "init", "--bare", "-b", "main", str(bare3)])
        repo3 = self.qol_root / "nf-stale-rice"
        init_repo(repo3, branch="main", remote_url=str(bare3))
        run_cmd(["git", "push", "-u", "origin", "main"], cwd=repo3)
        deploy_dir = Path(self.base_env["WT_DEPLOY_DIR"])
        deploy_dir.mkdir(parents=True, exist_ok=True)
        # Deploy hook simulates stale refs/remotes/origin/main by resetting it back to $WT_PREV_SHA
        (deploy_dir / "nf-stale-rice.toml").write_text(
            "[ship]\n"
            'default_branch = "main"\n'
            "\n"
            "[deploy]\n"
            'activation = "immediate"\n'
            'install = ["git -C \\"$WT_DEPLOY_ROOT\\" update-ref refs/remotes/origin/main \\"$WT_PREV_SHA\\""]\n'
            'health = ["true"]\n',
            encoding="utf-8",
        )

        wt3 = repo3 / ".worktrees" / "feat-nf-stale"
        run_cmd(["git", "worktree", "add", "-b", "feat-nf-stale", str(wt3)], cwd=repo3)
        (wt3 / "c.txt").write_text("stale\n", encoding="utf-8")
        run_cmd(["git", "add", "c.txt"], cwd=wt3)
        run_cmd(["git", "commit", "-m", "feat: stale tracking ref"], cwd=wt3)

        res3 = run_cmd([sys.executable, str(SCRIPT), "--cwd", str(wt3), "--json"], env=self.base_env)
        self.assertEqual(res3.returncode, 0, res3.stderr + res3.stdout)
        d3 = json.loads(res3.stdout)
        self.assertEqual(d3["cleanup"]["status"], "ok")
        self.assertFalse(d3["cleanup"]["no_fetch"])
        logged_stale = [json.loads(line) for line in spy_log.read_text(encoding="utf-8").strip().splitlines()]
        self.assertEqual(len(logged_stale), 1)
        self.assertNotIn("--no-fetch", logged_stale[0])

        # 4. Real post-merge-cleanup --no-fetch remains fail-closed on a stale ref (exit 2, zero mutations)
        real_cleanup = SCRIPT.parent / "post-merge-cleanup"
        bare4 = self.tmp / "remote-pmc-stale.git"
        run_cmd(["git", "init", "--bare", "-b", "main", str(bare4)])
        repo4 = self.qol_root / "pmc-stale-rice"
        init_repo(repo4, branch="main", remote_url=str(bare4))
        run_cmd(["git", "push", "-u", "origin", "main"], cwd=repo4)
        wt4 = repo4 / ".worktrees" / "feat-unmerged-stale"
        run_cmd(["git", "worktree", "add", "-b", "feat-unmerged-stale", str(wt4)], cwd=repo4)
        (wt4 / "d.txt").write_text("unmerged\n", encoding="utf-8")
        run_cmd(["git", "add", "d.txt"], cwd=wt4)
        run_cmd(["git", "commit", "-m", "feat: unmerged"], cwd=wt4)

        pmc_res = run_cmd(
            [
                sys.executable,
                str(real_cleanup),
                "--cwd",
                str(repo4),
                "--branch",
                "feat-unmerged-stale",
                "--target",
                "main",
                "--no-forge",
                "--no-fetch",
            ],
            env=self.base_env,
        )
        self.assertEqual(pmc_res.returncode, 2, pmc_res.stderr + pmc_res.stdout)
        self.assertIn("NOT confirmed", pmc_res.stderr)
        self.assertTrue(wt4.exists())

    def test_guarded_run_deferral_and_receipt_preservation_across_verify_and_deploy_build(self) -> None:
        bare = self.tmp / "remote-guard-defer.git"
        run_cmd(["git", "init", "--bare", "-b", "main", str(bare)])
        repo = self.qol_root / "guard-defer-rice"
        init_repo(repo, branch="main", remote_url=str(bare))
        run_cmd(["git", "push", "-u", "origin", "main"], cwd=repo)

        deploy_dir = Path(self.base_env["WT_DEPLOY_DIR"])
        deploy_dir.mkdir(parents=True, exist_ok=True)
        wt = repo / ".worktrees" / "feat-guard-defer"
        run_cmd(["git", "worktree", "add", "-b", "feat-guard-defer", str(wt)], cwd=repo)
        (wt / "code.txt").write_text("v1\n", encoding="utf-8")
        run_cmd(["git", "add", "code.txt"], cwd=wt)
        run_cmd(["git", "commit", "-m", "feat: guard deferral tests"], cwd=wt)

        # 1. Verify true admission deferral (rc=75, admitted=false, workload_started=false) -> rc=75, status="deferred", integrated=false
        (deploy_dir / "guard-defer-rice.toml").write_text(
            "[ship]\n"
            'default_branch = "main"\n'
            "verify = [\n"
            '  "printf \'{\\"event\\":\\"queued\\",\\"job_id\\":\\"omp-heavy-job-1.scope\\",\\"reason_code\\":\\"ram\\"}\\n{\\"event\\":\\"deferred\\",\\"job_id\\":\\"omp-heavy-job-1.scope\\",\\"phase\\":\\"admission\\",\\"admitted\\":false,\\"workload_started\\":false,\\"reason_code\\":\\"ram\\"}\\n\'; echo \'guarded-run: deferred: ram\' >&2; exit 75",\n'
            "]\n",
            encoding="utf-8",
        )
        res_v_def = run_cmd([sys.executable, str(SCRIPT), "--cwd", str(wt), "--json"], env=self.base_env)
        self.assertEqual(res_v_def.returncode, 75, res_v_def.stderr + res_v_def.stdout)
        v_def = json.loads(res_v_def.stdout)
        self.assertEqual(v_def["status"], "deferred")
        self.assertEqual(v_def["phase"], "verify")
        self.assertIs(v_def["integrated"], False)
        self.assertEqual(v_def["receipt"]["event"], "deferred")
        self.assertEqual(len(v_def["receipts"]), 2)

        # 2. Verify child exit 75 AFTER workload_started=true -> rc=1 error (NOT deferred!), receipts preserved
        (deploy_dir / "guard-defer-rice.toml").write_text(
            "[ship]\n"
            'default_branch = "main"\n'
            "verify = [\n"
            '  "printf \'{\\"event\\":\\"admitted\\",\\"job_id\\":\\"omp-heavy-job-2.scope\\"}\\n{\\"event\\":\\"completed\\",\\"job_id\\":\\"omp-heavy-job-2.scope\\",\\"admitted\\":true,\\"workload_started\\":true,\\"exit\\":75,\\"result\\":\\"exit-code\\"}\\n\'; exit 75",\n'
            "]\n",
            encoding="utf-8",
        )
        res_v_75 = run_cmd([sys.executable, str(SCRIPT), "--cwd", str(wt), "--json"], env=self.base_env)
        self.assertEqual(res_v_75.returncode, 1, res_v_75.stderr + res_v_75.stdout)
        v_75 = json.loads(res_v_75.stdout)
        self.assertEqual(v_75["status"], "error")
        self.assertEqual(v_75["phase"], "verify")
        self.assertEqual(len(v_75["receipts"]), 2)
        self.assertEqual(v_75["receipts"][-1]["event"], "completed")
        self.assertIs(v_75["receipts"][-1]["workload_started"], True)

        # 3. Verify failure with OOM JSON receipt on stdout + text on stderr -> preserves both
        (deploy_dir / "guard-defer-rice.toml").write_text(
            "[ship]\n"
            'default_branch = "main"\n'
            "verify = [\n"
            '  "printf \'{\\"event\\":\\"completed\\",\\"job_id\\":\\"omp-heavy-job-3.scope\\",\\"admitted\\":true,\\"workload_started\\":true,\\"exit\\":137,\\"result\\":\\"oom-kill\\",\\"oom_kill\\":true}\\n\'; echo \'killed\' >&2; exit 137",\n'
            "]\n",
            encoding="utf-8",
        )
        res_v_oom = run_cmd([sys.executable, str(SCRIPT), "--cwd", str(wt), "--json"], env=self.base_env)
        self.assertEqual(res_v_oom.returncode, 1, res_v_oom.stderr + res_v_oom.stdout)
        v_oom = json.loads(res_v_oom.stdout)
        self.assertEqual(v_oom["receipts"][0]["result"], "oom-kill")
        self.assertIn("oom-kill", v_oom["error"])
        self.assertIn("killed", v_oom["error"])

        # 4. Post-merge deploy.build true admission deferral -> rc=75, status="deferred", phase="deploy.build", integrated=true!
        (deploy_dir / "guard-defer-rice.toml").write_text(
            "[ship]\n"
            'default_branch = "main"\n'
            'verify = ["true"]\n'
            "\n"
            "[deploy]\n"
            "build = [\n"
            '  "printf \'{\\"event\\":\\"deferred\\",\\"job_id\\":\\"omp-heavy-job-4.scope\\",\\"phase\\":\\"admission\\",\\"admitted\\":false,\\"workload_started\\":false,\\"reason_code\\":\\"ram\\"}\\n\' >&2; exit 75",\n'
            "]\n",
            encoding="utf-8",
        )
        res_d_def = run_cmd([sys.executable, str(SCRIPT), "--cwd", str(wt), "--json"], env=self.base_env)
        self.assertEqual(res_d_def.returncode, 75, res_d_def.stderr + res_d_def.stdout)
        d_def = json.loads(res_d_def.stdout)
        self.assertEqual(d_def["status"], "deferred")
        self.assertEqual(d_def["phase"], "deploy.build")
        self.assertIs(d_def["integrated"], True)
        self.assertEqual(d_def["receipt"]["reason_code"], "ram")

        # 5. --deploy-only deploy.build deferral -> integrated=false, rc=75
        res_do_def = run_cmd(
            [sys.executable, str(SCRIPT), "--cwd", str(repo), "--deploy-only", "--json"],
            env=self.base_env,
        )
        self.assertEqual(res_do_def.returncode, 75, res_do_def.stderr + res_do_def.stdout)
        do_def = json.loads(res_do_def.stdout)
        self.assertEqual(do_def["status"], "deferred")
        self.assertEqual(do_def["phase"], "deploy.build")
        self.assertIs(do_def["integrated"], False)


if __name__ == "__main__":
    unittest.main()
