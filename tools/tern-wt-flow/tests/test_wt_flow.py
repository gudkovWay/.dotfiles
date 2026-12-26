"""Unit tests for tern_wt_flow backend (registry, git_ops, fail-closed guards)."""

from __future__ import annotations

import os
from pathlib import Path
import subprocess
import tempfile
import tomllib
import unittest
from unittest import mock

import tern_wt_flow.actions as actions_mod
from tern_wt_flow.actions import (
    action_cleanup,
    action_gitlab_merge,
    action_personal_commit,
    action_personal_ship,
)
from tern_wt_flow.git_ops import (
    get_all_patches,
    get_file_patch,
    is_test_file,
    list_branch_commits,
    list_diff_files,
    scan_worktree,
)
from tern_wt_flow.impact import analyze_diff_impact
from tern_wt_flow.registry import classify_repo, load_work_registry


def _git(cwd: Path, *args: str) -> None:
    res = subprocess.run(
        ["git", "-C", str(cwd), *args],
        capture_output=True,
        text=True,
        check=False,
    )
    if res.returncode != 0:
        raise RuntimeError(f"git {args} failed: {res.stderr}")


class RegistryTests(unittest.TestCase):
    def test_fail_closed_when_registry_missing(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            missing = Path(td) / "nope.yaml"
            reg = load_work_registry(missing)
            self.assertFalse(reg.ok)
            cls = classify_repo(td, registry=reg)
            self.assertEqual(cls.repo_class, "unknown")

    def test_classifies_work_and_personal_correctly(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            work_dir = root / "work" / "proj-a"
            personal_dir = root / "qol" / "tool-b"
            work_dir.mkdir(parents=True)
            personal_dir.mkdir(parents=True)
            reg_file = root / "work-repos.yaml"
            reg_file.write_text(
                f"""version: 1
repos:
  - id: proj-a
    path: {work_dir}
    remote: https://git.corp.example/team/proj-a.git
    forge: gitlab
    default_branch: dev
    linear: true
""",
                encoding="utf-8",
            )
            reg = load_work_registry(reg_file)
            self.assertTrue(reg.ok)
            old_personal = os.environ.get("WT_PERSONAL_ROOTS")
            old_work = os.environ.get("WT_WORK_ROOTS")
            os.environ["WT_PERSONAL_ROOTS"] = str(root / "qol")
            os.environ["WT_WORK_ROOTS"] = str(root / "work")
            try:
                c_work = classify_repo(work_dir, origin_url="", registry=reg)
                self.assertEqual(c_work.repo_class, "work")
                self.assertEqual(c_work.repo_id, "proj-a")
                self.assertEqual(c_work.default_branch, "dev")
                self.assertTrue(c_work.to_dict()["isGitlabWork"])
                self.assertFalse(c_work.to_dict()["canPersonalShip"])

                c_corp_remote = classify_repo(
                    personal_dir,
                    origin_url="git@git.corp.example:team/secret.git",
                    registry=reg,
                )
                self.assertEqual(c_corp_remote.repo_class, "work")

                c_personal = classify_repo(
                    personal_dir,
                    origin_url="https://github.com/user/tool-b.git",
                    registry=reg,
                )
                self.assertEqual(c_personal.repo_class, "personal")
                self.assertTrue(c_personal.to_dict()["canPersonalShip"])
            finally:
                if old_personal is None:
                    os.environ.pop("WT_PERSONAL_ROOTS", None)
                else:
                    os.environ["WT_PERSONAL_ROOTS"] = old_personal
                if old_work is None:
                    os.environ.pop("WT_WORK_ROOTS", None)
                else:
                    os.environ["WT_WORK_ROOTS"] = old_work


class GitOpsAndGuardsTests(unittest.TestCase):
    def _init_repo(self, path: Path) -> None:
        path.mkdir(parents=True, exist_ok=True)
        _git(path, "init", "-b", "main")
        _git(path, "config", "user.email", "test@example.com")
        _git(path, "config", "user.name", "Test User")
        (path / "app.txt").write_text("line1\nline2\n", encoding="utf-8")
        _git(path, "add", "app.txt")
        _git(path, "commit", "-m", "initial")

    def test_branch_working_commits_and_untracked_diffs(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            repo = Path(td) / "demo"
            self._init_repo(repo)
            _git(repo, "checkout", "-b", "feat/demo")
            (repo / "app.txt").write_text("line1\nline2-changed\nline3\n", encoding="utf-8")
            _git(repo, "add", "app.txt")
            _git(repo, "commit", "-m", "feat: update app")
            # Uncommitted edit + untracked file
            (repo / "app.txt").write_text("line1\nline2-changed\nline3\nline4\n", encoding="utf-8")
            (repo / "new_file.py").write_text("print('hi')\n", encoding="utf-8")

            branch_list = list_diff_files(repo, "branch", "main")
            paths = [f["path"] for f in branch_list["files"]]
            self.assertIn("app.txt", paths)
            self.assertIn("new_file.py", paths)
            self.assertGreaterEqual(branch_list["totalAdds"], 3)

            working_list = list_diff_files(repo, "working", "main")
            wpaths = [f["path"] for f in working_list["files"]]
            self.assertEqual(set(wpaths), {"app.txt", "new_file.py"})

            commits = list_branch_commits(repo, "main")
            self.assertEqual(len(commits), 1)
            self.assertEqual(commits[0]["subject"], "feat: update app")

            patch_tracked = get_file_patch(repo, "branch", "app.txt", "main")
            self.assertIn("+line4", patch_tracked["patch"])
            self.assertFalse(patch_tracked["binary"])

            patch_untracked = get_file_patch(repo, "working", "new_file.py", "main")
            self.assertIn("+++ b/new_file.py", patch_untracked["patch"])
            self.assertIn("+print('hi')", patch_untracked["patch"])

            whole = get_all_patches(repo, "branch", "main")
            self.assertEqual(len(whole["files"]), 2)
            by_p = {f["path"]: f for f in whole["files"]}
            self.assertIn("+line4", by_p["app.txt"]["patch"])
            self.assertIn("+print('hi')", by_p["new_file.py"]["patch"])
            self.assertFalse(whole["budgetExhausted"])

            scan = scan_worktree(repo)
            self.assertTrue(scan["ok"])
            self.assertEqual(scan["current"]["branch"], "feat/demo")
            self.assertEqual(scan["current"]["ahead"], 1)
            self.assertTrue(scan["current"]["dirty"])

    def test_is_test_file_classifier(self) -> None:
        self.assertTrue(is_test_file("lib/form-layer/entities/stores/markdownHandle.test.ts"))
        self.assertTrue(is_test_file("apps/admin/src/foo.spec.ts"))
        self.assertTrue(is_test_file("tests/test_wt_flow.py"))
        self.assertTrue(is_test_file("src/__tests__/AppealCard.vue"))
        self.assertTrue(is_test_file("pkg/handler_test.go"))
        self.assertTrue(is_test_file("src/button.snap"))
        self.assertFalse(is_test_file("lib/form-layer/entities/stores/markdownHandle.ts"))
        self.assertFalse(is_test_file("docs/form-layer-display-logic.md"))
        self.assertFalse(is_test_file("src/contest/ContestView.vue"))

    def test_fail_closed_refuses_personal_ship_on_work_root(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            work_repo = Path(td) / "work" / "client-app"
            self._init_repo(work_repo)
            old_work = os.environ.get("WT_WORK_ROOTS")
            os.environ["WT_WORK_ROOTS"] = str(Path(td) / "work")
            try:
                res = action_personal_ship(work_repo, dry_run=True)
                self.assertFalse(res["ok"])
                self.assertEqual(res["code"], "work_repo_guard")

                cm = action_personal_commit(work_repo, message="nope")
                self.assertFalse(cm["ok"])
                self.assertEqual(cm["code"], "work_repo_guard")

                cl = action_cleanup(work_repo, branch="main")
                self.assertFalse(cl["ok"])
                self.assertEqual(cl["code"], "protected_branch")
            finally:
                if old_work is None:
                    os.environ.pop("WT_WORK_ROOTS", None)
                else:
                    os.environ["WT_WORK_ROOTS"] = old_work


class ImpactTests(unittest.TestCase):
    def _make_cg_db(self, db_path: Path) -> None:
        import sqlite3

        db_path.parent.mkdir(parents=True, exist_ok=True)
        con = sqlite3.connect(db_path)
        con.executescript(
            """
            CREATE TABLE nodes (id TEXT PRIMARY KEY, kind TEXT, name TEXT, file_path TEXT);
            CREATE TABLE edges (id INTEGER PRIMARY KEY AUTOINCREMENT, source TEXT, target TEXT, kind TEXT);
            INSERT INTO nodes VALUES
                ('n_tbl', 'component', 'AppealTable', 'lib/admin-layer/features/appeals/AppealTable.vue'),
                ('n_page', 'component', 'AppealsPage', 'apps/acme-admin/src/pages/appeals.vue'),
                ('n_beta', 'component', 'BetaAppeals', 'apps/beta-admin/src/pages/appeals.vue'),
                ('n_test', 'function', 'testAppeals', 'lib/admin-layer/features/appeals/AppealTable.test.ts');
            INSERT INTO edges(source, target, kind) VALUES
                ('n_page', 'n_tbl', 'calls'),
                ('n_beta', 'n_tbl', 'imports'),
                ('n_test', 'n_tbl', 'calls');
            """
        )
        con.commit()
        con.close()

    def test_nuxt_layers_codegraph_impact_counts_callers_and_excludes_tests(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            (root / "lib" / "common-layer").mkdir(parents=True)
            for app in (
                "acme-admin",
                "beta-admin",
                "acme-form",
                "beta-form",
                "gamma-form",
                "acme-merchant",
                "beta-merchant",
                "acme-provider",
            ):
                (root / "apps" / app).mkdir(parents=True)
            db = root / ".codegraph" / "codegraph.db"
            self._make_cg_db(db)

            res = analyze_diff_impact(
                root,
                ["lib/admin-layer/features/appeals/AppealTable.vue", "lib/admin-layer/features/appeals/AppealTable.test.ts"],
                repo_id="work-frontend",
            )
            self.assertTrue(res["ok"])
            self.assertTrue(res["available"])
            self.assertEqual(res["source"], "codegraph")
            self.assertEqual(res["totalCallers"], 2)
            self.assertEqual(res["scopeKind"], "apps")
            self.assertEqual(res["scopeTotal"], 8)
            scope_names = {s["name"] for s in res["scopes"]}
            self.assertEqual(scope_names, {"acme-admin", "beta-admin"})
            self.assertIn("2/8 apps", res["summary"])
            self.assertIn("2 callers", res["summary"])

    def test_tern_flags_and_unavailable_generic_repo(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tern_root = Path(td) / "tern"
            (tern_root / "app" / "tern").mkdir(parents=True)
            (tern_root / "lib").mkdir(parents=True)
            (tern_root / "Cargo.toml").write_text("[workspace]\n", encoding="utf-8")

            res = analyze_diff_impact(
                tern_root,
                ["app/tern-surface/src/view.rs", "tools/android/Main.kt"],
                repo_id="tern",
            )
            self.assertTrue(res["available"])
            self.assertEqual(res["scopeKind"], "crates")
            self.assertIn("android", res["flags"])
            self.assertIn("surface", res["flags"])

            generic_root = Path(td) / "small"
            generic_root.mkdir()
            res_gen = analyze_diff_impact(generic_root, ["foo.py"], repo_id="small")
            self.assertFalse(res_gen["available"])


class ActionGuardsAndManifestTests(unittest.TestCase):
    def _init_repo(self, path: Path, *, branch: str = "main", remote: str | None = None) -> None:
        path.mkdir(parents=True, exist_ok=True)
        _git(path, "init", "-b", branch)
        _git(path, "config", "user.email", "test@example.com")
        _git(path, "config", "user.name", "Test User")
        if remote:
            _git(path, "remote", "add", "origin", remote)
        (path / "app.txt").write_text("line1\n", encoding="utf-8")
        _git(path, "add", "app.txt")
        _git(path, "commit", "-m", "initial")

    def _make_registry(self, path: Path, entries_yaml: str):
        reg_file = path / "work-repos.yaml"
        reg_file.write_text(f"version: 1\nrepos:\n{entries_yaml}", encoding="utf-8")
        reg = load_work_registry(reg_file)
        self.assertTrue(reg.ok)
        return reg

    def test_personal_ship_fails_closed_when_guarded_run_missing_or_non_executable(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            personal_repo = root / "qol" / "tool-x"
            self._init_repo(personal_repo, remote="https://github.com/user/tool-x.git")
            fake_ship = root / "personal-ship"
            fake_ship.write_text("#!/usr/bin/env python3\n", encoding="utf-8")
            fake_ship.chmod(0o755)
            missing_guard = root / "missing-guarded-run"
            non_exec_guard = root / "non-exec-guarded-run"
            non_exec_guard.write_text("#!/bin/sh\n", encoding="utf-8")
            non_exec_guard.chmod(0o644)
            exec_guard = root / "exec-guarded-run"
            exec_guard.write_text("#!/bin/sh\n", encoding="utf-8")
            exec_guard.chmod(0o755)

            reg_file = root / "work-repos.yaml"
            reg_file.write_text("version: 1\nrepos: []\n", encoding="utf-8")
            reg = load_work_registry(reg_file)
            self.assertTrue(reg.ok)

            called: list[list[str]] = []

            def fake_run(argv: list[str], *, cwd: str | Path, timeout: float = 300.0):
                called.append(list(argv))
                return subprocess.CompletedProcess(argv, 0, '{"status":"shipped"}\n', "")

            with (
                mock.patch.dict(
                    os.environ,
                    {"WT_PERSONAL_ROOTS": str(root / "qol"), "WT_WORK_ROOTS": str(root / "work")},
                ),
                mock.patch.object(actions_mod, "load_work_registry", return_value=reg),
                mock.patch.object(actions_mod, "PERSONAL_SHIP", fake_ship),
                mock.patch.object(actions_mod, "_run", side_effect=fake_run),
            ):
                # Missing guarded-run: MUST fail closed without running personal-ship
                with mock.patch.object(actions_mod, "GUARDED_RUN", missing_guard):
                    res = action_personal_ship(personal_repo, dry_run=False)
                self.assertFalse(res["ok"])
                self.assertEqual(res["code"], "missing_guarded_run")
                self.assertEqual(called, [])

                # Non-executable guarded-run: MUST fail closed without running personal-ship
                with mock.patch.object(actions_mod, "GUARDED_RUN", non_exec_guard):
                    res_ne = action_personal_ship(personal_repo, dry_run=False)
                self.assertFalse(res_ne["ok"])
                self.assertEqual(res_ne["code"], "missing_guarded_run")
                self.assertEqual(called, [])

                # Dry-run still works without guarded-run (read-only plan)
                with mock.patch.object(actions_mod, "GUARDED_RUN", missing_guard):
                    res_dry = action_personal_ship(personal_repo, dry_run=True)
                self.assertTrue(res_dry["ok"])
                self.assertEqual(len(called), 1)
                self.assertEqual(called[0][0], "python3")

                # Executable guarded-run: wraps personal-ship with guarded-run
                called.clear()
                with mock.patch.object(actions_mod, "GUARDED_RUN", exec_guard):
                    res_ok = action_personal_ship(personal_repo, dry_run=False)
                self.assertTrue(res_ok["ok"])
                self.assertEqual(len(called), 1)
                self.assertEqual(
                    called[0][:6],
                    [str(exec_guard), "--need", "4G", "--wait", "60", "--"],
                )
                self.assertEqual(called[0][6:8], ["python3", str(fake_ship)])

    def test_gitlab_merge_routes_guarded_mr_cleanup_through_wt_mr_never_raw_glab(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            work_repo = root / "work" / "work-frontend"
            self._init_repo(
                work_repo,
                branch="DEV-csw-guard-test",
                remote="https://git.corp.example/common/frontend/frontend.git",
            )
            reg = self._make_registry(
                root,
                f"""  - id: work-frontend
    path: {work_repo}
    remote: https://git.corp.example/common/frontend/frontend.git
    forge: gitlab
    default_branch: dev
    linear: true
    cleanup: guarded-mr
""",
            )
            full_sha = "a" * 40
            mr_payload = {
                "ok": True,
                "mr": {
                    "iid": 42,
                    "state": "opened",
                    "draft": False,
                    "headSha": full_sha,
                    "pipelineStatus": "success",
                    "targetBranch": "dev",
                },
            }
            captured: list[list[str]] = []

            def fake_run(argv: list[str], *, cwd: str | Path, timeout: float = 300.0):
                if argv[:2] == ["git", "branch"]:
                    return subprocess.CompletedProcess(argv, 0, "DEV-csw-guard-test\n", "")
                captured.append(list(argv))
                return subprocess.CompletedProcess(argv, 0, '{"state":"merged"}\n', "")

            def fake_which(name: str) -> str | None:
                return f"/usr/local/bin/{name}" if name in {"wt", "glab"} else None

            with (
                mock.patch.object(actions_mod, "load_work_registry", return_value=reg),
                mock.patch.object(actions_mod, "fetch_gitlab_mr", return_value=mr_payload),
                mock.patch.object(actions_mod, "WORKTRUNK_CONFIG", root / "no-config.toml"),
                mock.patch.object(actions_mod, "WORKTRUNK_PROJECTS_DIR", root / "no-projects"),
                mock.patch.object(actions_mod.shutil, "which", side_effect=fake_which),
                mock.patch.object(actions_mod, "_run", side_effect=fake_run),
            ):
                res = action_gitlab_merge(work_repo, iid=42, expected_head_sha=full_sha)
                self.assertTrue(res["ok"])
                self.assertEqual(res["via"], "wt-mr")
                self.assertEqual(
                    captured,
                    [["/usr/local/bin/wt", "mr", "--", "merge", "42", "--sha", full_sha, "--yes"]],
                )

                # Fail closed if wt is missing even when glab is present (no silent fallback to raw glab)
                captured.clear()
                with mock.patch.object(
                    actions_mod.shutil,
                    "which",
                    side_effect=lambda name: "/usr/local/bin/glab" if name == "glab" else None,
                ):
                    res_no_wt = action_gitlab_merge(work_repo, iid=42, expected_head_sha=full_sha)
                self.assertFalse(res_no_wt["ok"])
                self.assertEqual(res_no_wt["code"], "missing_tool")
                self.assertEqual(captured, [])

    def test_gitlab_merge_routes_project_scoped_wt_mr_alias_and_keeps_plain_gitlab_on_glab(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            scoped_repo = root / "work" / "guarded-proj"
            plain_repo = root / "work" / "plain-proj"
            self._init_repo(
                scoped_repo,
                branch="feat/scoped",
                remote="https://git.corp.example/team/guarded-proj.git",
            )
            self._init_repo(
                plain_repo,
                branch="feat/plain",
                remote="https://git.corp.example/team/plain-proj.git",
            )
            reg = self._make_registry(
                root,
                f"""  - id: guarded-proj
    path: {scoped_repo}
    remote: https://git.corp.example/team/guarded-proj.git
    forge: gitlab
    default_branch: dev
  - id: plain-proj
    path: {plain_repo}
    remote: https://git.corp.example/team/plain-proj.git
    forge: gitlab
    default_branch: main
""",
            )
            wt_cfg = root / "wt-config.toml"
            wt_cfg.write_text(
                '[projects."git.corp.example/team/guarded-proj".aliases]\n'
                'mr = "/tmp/fake/mr {{ args }}"\n',
                encoding="utf-8",
            )
            full_sha = "b" * 40
            mr_payload = {
                "ok": True,
                "mr": {
                    "iid": 77,
                    "state": "opened",
                    "draft": False,
                    "headSha": full_sha,
                    "pipelineStatus": "success",
                    "targetBranch": "dev",
                },
            }
            captured: list[list[str]] = []

            def fake_run(argv: list[str], *, cwd: str | Path, timeout: float = 300.0):
                if argv[:2] == ["git", "branch"]:
                    return subprocess.CompletedProcess(argv, 0, "feat/test\n", "")
                captured.append(list(argv))
                return subprocess.CompletedProcess(argv, 0, "merged\n", "")

            with (
                mock.patch.object(actions_mod, "load_work_registry", return_value=reg),
                mock.patch.object(actions_mod, "fetch_gitlab_mr", return_value=mr_payload),
                mock.patch.object(actions_mod, "WORKTRUNK_CONFIG", wt_cfg),
                mock.patch.object(actions_mod, "WORKTRUNK_PROJECTS_DIR", root / "no-projects"),
                mock.patch.object(
                    actions_mod.shutil,
                    "which",
                    side_effect=lambda name: f"/usr/local/bin/{name}",
                ),
                mock.patch.object(actions_mod, "_run", side_effect=fake_run),
            ):
                res_scoped = action_gitlab_merge(scoped_repo, iid=77, expected_head_sha=full_sha)
                self.assertTrue(res_scoped["ok"])
                self.assertEqual(res_scoped["via"], "wt-mr")
                self.assertEqual(
                    captured[-1],
                    ["/usr/local/bin/wt", "mr", "--", "merge", "77", "--sha", full_sha, "--yes"],
                )

                res_plain = action_gitlab_merge(plain_repo, iid=77, expected_head_sha=full_sha)
                self.assertTrue(res_plain["ok"])
                self.assertEqual(res_plain["via"], "glab")
                self.assertEqual(
                    captured[-1],
                    ["/usr/local/bin/glab", "mr", "merge", "77", "--sha", full_sha, "--yes"],
                )

    def test_wt_ship_manifest_honest_reload_and_health_contract(self) -> None:
        manifest_path = Path(__file__).resolve().parents[3] / "config/worktrunk/deploy.example/dotfiles.toml"
        data = tomllib.loads(manifest_path.read_text(encoding="utf-8"))
        deploy = data["deploy"]
        reload_cmds = deploy["reload"]
        self.assertIn("tern plugin reload wt-flow", reload_cmds)
        for cmd in reload_cmds:
            self.assertNotIn("|| true", cmd)
            self.assertNotIn("; true", cmd)
            self.assertNotIn("|| :", cmd)
        self.assertEqual(deploy.get("reload_policy"), "pending_on_failure")
        self.assertTrue(str(deploy.get("activation_hint") or "").strip())
        health_cmds = deploy["health"]
        self.assertTrue(any("tern-wt-flow" in c for c in health_cmds))
        self.assertTrue(any("wt-flow" in c for c in health_cmds))
        act_cmds = deploy.get("activation_check") or []
        self.assertTrue(any("tern plugin list" in c and "wt-flow" in c for c in act_cmds))


if __name__ == "__main__":
    unittest.main()
