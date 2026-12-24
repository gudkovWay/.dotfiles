#!/usr/bin/env python3
"""Unit tests for history-hygiene (`wt squash`)."""
from __future__ import annotations

import json
import os
from pathlib import Path
import shutil
import stat
import subprocess
import sys
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parent.parent / "history-hygiene"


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


class HistoryHygieneTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = Path(tempfile.mkdtemp(prefix="test-history-hygiene-"))
        self.bare = self.tmp / "origin.git"
        run_cmd(["git", "init", "--bare", "-b", "main", str(self.bare)])

        self.primary = self.tmp / "repo"
        self.primary.mkdir()
        git(self.primary, "init", "-b", "main")
        git(self.primary, "config", "user.name", "Test User")
        git(self.primary, "config", "user.email", "test@example.invalid")
        (self.primary / "README.md").write_text("base\n", encoding="utf-8")
        git(self.primary, "add", "README.md")
        git(self.primary, "commit", "-m", "chore: initial commit")
        git(self.primary, "remote", "add", "origin", str(self.bare))
        git(self.primary, "push", "-u", "origin", "main")

        self.env = {
            **os.environ,
            "HOME": str(self.tmp / "home"),
        }
        (self.tmp / "home").mkdir(exist_ok=True)

    def tearDown(self) -> None:
        shutil.rmtree(self.tmp, ignore_errors=True)

    def make_worktree(self, branch: str = "feat/demo") -> Path:
        wt = self.primary / ".worktrees" / branch.replace("/", "-")
        git(self.primary, "worktree", "add", "-b", branch, str(wt), "main")
        return wt

    def commit_file(self, wt: Path, rel: str, content: str, msg: str) -> str:
        target = wt / rel
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(content, encoding="utf-8")
        git(wt, "add", rel)
        git(wt, "commit", "-m", msg)
        return git(wt, "rev-parse", "HEAD")

    def run_hygiene(
        self, wt: Path, *args: str, extra_env: dict[str, str] | None = None
    ) -> subprocess.CompletedProcess[str]:
        env = dict(self.env)
        if extra_env:
            env.update(extra_env)
        return run_cmd([sys.executable, str(SCRIPT), "--cwd", str(wt), *args], env=env)

    def test_audit_verdicts_clean_warn_bloat_and_env_overrides(self) -> None:
        wt = self.make_worktree("feat/audit-tiers")
        # 2 clean commits -> clean
        self.commit_file(wt, "src/a.py", "v1\n", "feat(src): add a")
        self.commit_file(wt, "src/b.py", "v1\n", "feat(src): add b")
        res = self.run_hygiene(wt, "--audit", "--gate", "--json", "--base", "main")
        self.assertEqual(res.returncode, 0, res.stderr)
        data = json.loads(res.stdout)
        self.assertEqual(data["verdict"], "clean")
        self.assertEqual(data["commit_count"], 2)

        # Add 2 distinct commits (total 4, churn=1.0, noise=0) -> still clean
        self.commit_file(wt, "src/c.py", "v1\n", "feat(src): add c")
        self.commit_file(wt, "src/d.py", "v1\n", "feat(src): add d")
        res = self.run_hygiene(wt, "--audit", "--gate", "--json", "--base", "main")
        self.assertEqual(res.returncode, 0)
        self.assertEqual(json.loads(res.stdout)["verdict"], "clean")

        # Add 1 noise commit (total 5, noise=1) -> warn (gate still 0)
        self.commit_file(wt, "src/a.py", "v2\n", "style: prettier autofix")
        res = self.run_hygiene(wt, "--audit", "--gate", "--json", "--base", "main")
        self.assertEqual(res.returncode, 0)
        data = json.loads(res.stdout)
        self.assertEqual(data["verdict"], "warn")
        self.assertEqual(data["noise_commits"], 1)

        # Env override WT_HYGIENE_MAX_COMMITS=5 turns 5 commits into bloat (exit 2)
        res_env = self.run_hygiene(
            wt, "--audit", "--gate", "--json", "--base", "main",
            extra_env={"WT_HYGIENE_MAX_COMMITS": "5"},
        )
        self.assertEqual(res_env.returncode, 2)
        self.assertEqual(json.loads(res_env.stdout)["verdict"], "bloat")

        # Add 2nd noise commit (follow-up fix touching >=70% seen files) -> bloat (exit 2)
        self.commit_file(wt, "src/a.py", "v3\n", "fix(src): tweak a again")
        res2 = self.run_hygiene(wt, "--audit", "--gate", "--json", "--base", "main")
        self.assertEqual(res2.returncode, 2)
        data2 = json.loads(res2.stdout)
        self.assertEqual(data2["verdict"], "bloat")
        self.assertGreaterEqual(data2["noise_commits"], 2)

    def test_audit_bloat_by_commit_count_and_churn(self) -> None:
        wt = self.make_worktree("feat/churn")
        for i in range(4):
            self.commit_file(wt, "src/only.py", f"v{i}\n", f"feat(src): step {i}")
        # 4 commits on 1 file => churn_ratio = 4.0 >= 2.2 => bloat
        res = self.run_hygiene(wt, "--audit", "--gate", "--json", "--base", "main")
        self.assertEqual(res.returncode, 2)
        data = json.loads(res.stdout)
        self.assertEqual(data["verdict"], "bloat")
        self.assertEqual(data["churn_ratio"], 4.0)

    def test_safety_guards_fail_closed(self) -> None:
        # 1. Primary checkout refused
        res = self.run_hygiene(self.primary, "--auto", "--base", "main")
        self.assertEqual(res.returncode, 2)
        self.assertIn("primary checkout", res.stderr)

        wt = self.make_worktree("feat/guards")
        # 2. merge_base == HEAD refused
        res = self.run_hygiene(wt, "--auto", "--base", "main")
        self.assertEqual(res.returncode, 2)

        self.commit_file(wt, "src/a.py", "1\n", "feat(src): one")
        self.commit_file(wt, "src/a.py", "2\n", "fix(src): two")

        # 3. Dirty tree refused
        (wt / "untracked.txt").write_text("dirty\n", encoding="utf-8")
        res = self.run_hygiene(wt, "--auto", "--base", "main")
        self.assertEqual(res.returncode, 2)
        self.assertIn("dirty", res.stderr)
        (wt / "untracked.txt").unlink()

        # 4. Active rebase marker refused
        git_dir = Path(git(wt, "rev-parse", "--path-format=absolute", "--git-dir"))
        (git_dir / "MERGE_HEAD").write_text("deadbeef\n", encoding="utf-8")
        res = self.run_hygiene(wt, "--auto", "--base", "main")
        self.assertEqual(res.returncode, 2)
        self.assertIn("MERGE_HEAD", res.stderr)
        (git_dir / "MERGE_HEAD").unlink()

        # 5. Detached HEAD refused
        head = git(wt, "rev-parse", "HEAD")
        git(wt, "checkout", "--detach", head)
        res = self.run_hygiene(wt, "--auto", "--base", "main")
        self.assertEqual(res.returncode, 2)
        self.assertIn("detached", res.stderr)
        git(wt, "checkout", "feat/guards")

        # 6. Protected branch name refused (release-1.0)
        rel_wt = self.make_worktree("release-1.0")
        self.commit_file(rel_wt, "src/r.py", "1\n", "feat(src): rel1")
        self.commit_file(rel_wt, "src/r.py", "2\n", "fix(src): rel2")
        res = self.run_hygiene(rel_wt, "--auto", "--base", "main")
        self.assertEqual(res.returncode, 2)
        self.assertIn("protected", res.stderr)

    def test_auto_squash_single_topic_backup_and_restore(self) -> None:
        wt = self.make_worktree("feat/single")
        self.commit_file(wt, "src/a.py", "1\n", "feat(src): implement widget")
        self.commit_file(wt, "src/temp.py", "tmp\n", "chore: temp")
        (wt / "src/temp.py").unlink()
        git(wt, "add", "-A")
        git(wt, "commit", "-m", "style: cleanup temp")
        old_head = self.commit_file(wt, "src/a.py", "2\n", "fix(src): tweak widget")
        old_tree = git(wt, "rev-parse", f"{old_head}^{{tree}}")

        # Dry-run mutates nothing
        dry = self.run_hygiene(wt, "--auto", "--base", "main", "--dry-run", "--json")
        self.assertEqual(dry.returncode, 0, dry.stderr)
        self.assertEqual(git(wt, "rev-parse", "HEAD"), old_head)

        # Real auto squash
        res = self.run_hygiene(wt, "--auto", "--base", "main", "--json")
        self.assertEqual(res.returncode, 0, res.stderr)
        data = json.loads(res.stdout)
        self.assertEqual(data["status"], "squashed")
        self.assertTrue(data["tree_match"])
        self.assertEqual(len(data["commits_created"]), 1)
        self.assertEqual(git(wt, "rev-parse", "HEAD^{tree}"), old_tree)
        self.assertEqual(git(wt, "log", "-1", "--format=%s"), "feat(src): implement widget")
        self.assertEqual(len(git(wt, "rev-list", "main..HEAD").splitlines()), 1)

        # Restore brings back exact old_head
        rest_dry = self.run_hygiene(wt, "--restore", "--dry-run", "--json")
        self.assertEqual(rest_dry.returncode, 0, rest_dry.stderr)
        self.assertEqual(git(wt, "rev-parse", "HEAD"), data["new_head"])

        rest = self.run_hygiene(wt, "--restore", "--json")
        self.assertEqual(rest.returncode, 0, rest.stderr)
        self.assertEqual(git(wt, "rev-parse", "HEAD"), old_head)

    def test_auto_refuses_multi_topic_and_pushed_branch(self) -> None:
        wt = self.make_worktree("feat/multi")
        self.commit_file(wt, "lib/core-layer/a.ts", "1\n", "feat(core-layer): add a")
        self.commit_file(wt, "lib/ui-layer/b.ts", "1\n", "feat(ui-layer): add b")
        self.commit_file(wt, "lib/core-layer/a.ts", "2\n", "fix(core-layer): fix a")

        # Multi-topic refused without --force-single
        res = self.run_hygiene(wt, "--auto", "--base", "main")
        self.assertEqual(res.returncode, 2)
        self.assertIn("topic buckets", res.stderr)

        # Push branch -> --auto refused even with --force-single unless --allow-pushed
        git(wt, "push", "-u", "origin", "feat/multi")
        remote_sha = git(wt, "rev-parse", "HEAD")
        res_pushed = self.run_hygiene(wt, "--auto", "--base", "main", "--force-single")
        self.assertEqual(res_pushed.returncode, 2)
        self.assertIn(f"--force-with-lease=refs/heads/feat/multi:{remote_sha}", res_pushed.stderr)

    def test_remote_unseen_commits_refused(self) -> None:
        wt = self.make_worktree("feat/diverged")
        c1 = self.commit_file(wt, "src/a.py", "1\n", "feat(src): one")
        c2 = self.commit_file(wt, "src/a.py", "2\n", "fix(src): two")
        git(wt, "push", "-u", "origin", "feat/diverged")
        # Move local back to c1 so origin/feat/diverged (c2) is NOT an ancestor of HEAD
        git(wt, "reset", "--hard", c1)
        self.commit_file(wt, "src/a.py", "3\n", "feat(src): local diverge")
        res = self.run_hygiene(wt, "--auto", "--base", "main", "--allow-pushed")
        self.assertEqual(res.returncode, 2)
        self.assertIn("not an ancestor", res.stderr)
        self.assertIn(c2[:10], res.stderr)

    def test_plan_regrouping_validation_and_mixed_layer_rejection(self) -> None:
        wt = self.make_worktree("feat/layers")
        self.commit_file(wt, "lib/core-layer/a.ts", "1\n", "feat(core-layer): a1")
        self.commit_file(wt, "lib/ui-layer/b.ts", "1\n", "feat(ui-layer): b1")
        self.commit_file(wt, "lib/core-layer/a.ts", "2\n", "fix(core-layer): a2")
        self.commit_file(wt, "lib/ui-layer/b.ts", "2\n", "style: fmt")
        git(wt, "push", "-u", "origin", "feat/layers")
        old_head = git(wt, "rev-parse", "HEAD")
        old_tree = git(wt, "rev-parse", f"{old_head}^{{tree}}")

        plan_file = self.tmp / "plan.json"

        # 1. Mixed lib/*-layer rejected
        plan_file.write_text(
            json.dumps(
                {
                    "commits": [
                        {
                            "message": "feat(mixed): both layers",
                            "paths": ["lib/core-layer/a.ts", "lib/ui-layer/b.ts"],
                        }
                    ]
                }
            ),
            encoding="utf-8",
        )
        res = self.run_hygiene(wt, "--plan", str(plan_file), "--base", "main")
        self.assertEqual(res.returncode, 2)
        self.assertIn("mixes multiple lib/*-layer", res.stderr)

        # 2. Missing path rejected
        plan_file.write_text(
            json.dumps({"commits": [{"message": "feat(core-layer): only a", "paths": ["lib/core-layer/a.ts"]}]}),
            encoding="utf-8",
        )
        res = self.run_hygiene(wt, "--plan", str(plan_file), "--base", "main")
        self.assertEqual(res.returncode, 2)
        self.assertIn("missing changed path", res.stderr)

        # 3. Valid 2-commit plan succeeds & emits exact --force-with-lease
        plan_file.write_text(
            json.dumps(
                {
                    "commits": [
                        {"message": "feat(core-layer): add core module", "paths": ["lib/core-layer/a.ts"]},
                        {"message": "feat(ui-layer): add ui module", "paths": ["lib/ui-layer/b.ts"]},
                    ]
                }
            ),
            encoding="utf-8",
        )
        res = self.run_hygiene(wt, "--plan", str(plan_file), "--base", "main", "--json")
        self.assertEqual(res.returncode, 0, res.stderr)
        data = json.loads(res.stdout)
        self.assertTrue(data["tree_match"])
        self.assertEqual(len(data["commits_created"]), 2)
        self.assertEqual(git(wt, "rev-parse", "HEAD^{tree}"), old_tree)
        self.assertEqual(
            data["force_with_lease_cmd"],
            f"git push --force-with-lease=refs/heads/feat/layers:{old_head} origin feat/layers",
        )

    def test_tree_mismatch_rolls_back_and_batch_autofix_opt_in(self) -> None:
        wt = self.make_worktree("feat/batch-hook")
        self.commit_file(wt, "src/x.py", "a=1\n", "feat(src): add x")
        old_head = self.commit_file(wt, "src/x.py", "a=2\n", "fix(src): update x")
        git(wt, "push", "-u", "origin", "feat/batch-hook")

        # Create mock hook_dir with #!/bin/sh `toolchain` + #!/bin/sh `commit` + Python `batch`
        hook_dir = self.tmp / "mock-hooks"
        hook_dir.mkdir()
        batch_log = self.tmp / "batch.log"
        commit_log = self.tmp / "commit.log"
        checked_head_file = self.tmp / "checked_head.txt"

        toolchain_script = hook_dir / "toolchain"
        toolchain_script.write_text(
            "#!/bin/sh\n"
            "export MOCK_TOOLCHAIN_ACTIVE=1\n"
            "exec \"$@\"\n",
            encoding="utf-8",
        )
        batch_script = hook_dir / "batch"
        batch_script.write_text(
            f"#!/usr/bin/env python3\n"
            f"import os, pathlib, subprocess, sys\n"
            f"assert os.environ.get('MOCK_TOOLCHAIN_ACTIVE') == '1', 'toolchain wrapper not used'\n"
            f"with open({str(batch_log)!r}, 'a') as f:\n"
            f"    f.write(' '.join(sys.argv[1:]) + '\\n')\n"
            f"if len(sys.argv) > 1 and sys.argv[1] == 'verify':\n"
            f"    p = pathlib.Path('src/x.py')\n"
            f"    if p.read_text() == 'a=2\\n':\n"
            f"        p.write_text('a = 2\\n')\n"
            f"    else:\n"
            f"        head = subprocess.check_output(['git', 'rev-parse', 'HEAD'], text=True).strip()\n"
            f"        pathlib.Path({str(checked_head_file)!r}).write_text(head)\n",
            encoding="utf-8",
        )
        commit_script = hook_dir / "commit"
        commit_script.write_text(
            "#!/bin/sh\n"
            "set -eu\n"
            "[ \"${MOCK_TOOLCHAIN_ACTIVE:-}\" = '1' ] || { echo 'missing toolchain' >&2; exit 9; }\n"
            f"printf '%s\\n' \"$*\" >> {str(commit_log)!r}\n"
            "exec git commit \"$@\"\n",
            encoding="utf-8",
        )
        for s in (toolchain_script, batch_script, commit_script):
            s.chmod(s.stat().st_mode | stat.S_IEXEC)

        plan_file = self.tmp / "batch-plan.json"
        plan_file.write_text(
            json.dumps({"commits": [{"message": "feat(src): clean x", "paths": ["src/x.py"]}]}),
            encoding="utf-8",
        )

        # Without --allow-autofix: must roll back to old_head and exit non-zero
        res_fail = self.run_hygiene(
            wt, "--plan", str(plan_file), "--base", "main",
            extra_env={"WORKTRUNK_POST_MERGE_HOOK_DIR": str(hook_dir)},
        )
        self.assertNotEqual(res_fail.returncode, 0)
        self.assertEqual(git(wt, "rev-parse", "HEAD"), old_head)
        self.assertEqual((wt / "src/x.py").read_text(encoding="utf-8"), "a=2\n")
        logged = batch_log.read_text(encoding="utf-8")
        self.assertIn("retire --branch feat/batch-hook", logged)
        self.assertIn("begin --base main --allow-dirty", logged)
        self.assertIn("verify", logged)

        # With --allow-autofix: amends via shell commit wrapper, re-runs batch verify to bind final HEAD,
        # and prints `wt push -- --force-with-lease=...`
        batch_log.write_text("", encoding="utf-8")
        commit_log.write_text("", encoding="utf-8")
        res_ok = self.run_hygiene(
            wt, "--plan", str(plan_file), "--base", "main", "--allow-autofix", "--json",
            extra_env={"WORKTRUNK_POST_MERGE_HOOK_DIR": str(hook_dir)},
        )
        self.assertEqual(res_ok.returncode, 0, res_ok.stderr)
        data = json.loads(res_ok.stdout)
        self.assertTrue(data["autofix_applied"])
        self.assertEqual((wt / "src/x.py").read_text(encoding="utf-8"), "a = 2\n")
        self.assertEqual(git(wt, "status", "--porcelain"), "")
        self.assertEqual(checked_head_file.read_text(encoding="utf-8"), data["new_head"])
        self.assertIn("--amend --no-edit", commit_log.read_text(encoding="utf-8"))
        self.assertEqual(batch_log.read_text(encoding="utf-8").splitlines().count("verify"), 2)
        self.assertEqual(
            data["force_with_lease_cmd"],
            f"wt push -- --force-with-lease=refs/heads/feat/batch-hook:{old_head} origin feat/batch-hook",
        )


if __name__ == "__main__":
    unittest.main()
