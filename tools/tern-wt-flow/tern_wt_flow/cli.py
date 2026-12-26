"""CLI entry point for tern-wt-flow (strict JSON output for Tern Luau plugin)."""

from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import sys
from typing import Any

from .actions import (
    action_cleanup,
    action_gitlab_merge,
    action_personal_commit,
    action_personal_ship,
    action_work_ship,
)
from .git_ops import (
    detect_default_branch,
    get_all_patches,
    get_file_patch,
    list_diff_files,
    resolve_repo_roots,
    scan_worktree,
)
from .impact import analyze_diff_impact
from .integrations import build_overview, fetch_extras, map_agents_by_worktree
from .registry import classify_repo, load_work_registry


def _emit(payload: dict[str, Any], exit_code: int = 0) -> int:
    sys.stdout.write(json.dumps(payload, ensure_ascii=False) + "\n")
    sys.stdout.flush()
    return exit_code


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="tern-wt-flow", description="Worktrunk Flow CLI for Tern")
    sub = parser.add_subparsers(dest="cmd", required=True)

    p_scan = sub.add_parser("scan")
    p_scan.add_argument("--cwd", default=os.getcwd())
    p_scan.add_argument("--exact", action="store_true", help="Do not auto-jump from clean primary checkout")
    p_scan.add_argument("--json", action="store_true")

    p_extras = sub.add_parser("extras")
    p_extras.add_argument("--cwd", default=os.getcwd())
    p_extras.add_argument("--json", action="store_true")

    p_diff = sub.add_parser("diff")
    p_diff.add_argument("--cwd", default=os.getcwd())
    p_diff.add_argument("--mode", choices=["branch", "working", "commits"], default="branch")
    p_diff.add_argument("--file", default="")
    p_diff.add_argument("--commit", default="")
    p_diff.add_argument("--full", action="store_true")
    p_diff.add_argument("--json", action="store_true")

    p_diff_all = sub.add_parser("diff-all")
    p_diff_all.add_argument("--cwd", default=os.getcwd())
    p_diff_all.add_argument("--mode", choices=["branch", "working", "commits"], default="branch")
    p_diff_all.add_argument("--commit", default="")
    p_diff_all.add_argument("--json", action="store_true")

    p_impact = sub.add_parser("impact")
    p_impact.add_argument("--cwd", default=os.getcwd())
    p_impact.add_argument("--mode", choices=["branch", "working", "commits"], default="branch")
    p_impact.add_argument("--commit", default="")
    p_impact.add_argument("--json", action="store_true")

    p_ov = sub.add_parser("overview")
    p_ov.add_argument("--json", action="store_true")

    p_act = sub.add_parser("action")
    p_act.add_argument(
        "name",
        choices=["dry-run-ship", "ship", "work-ship", "gitlab-merge", "cleanup", "commit"],
    )
    p_act.add_argument("--cwd", default=os.getcwd())
    p_act.add_argument("--branch", default="")
    p_act.add_argument("--iid", type=int, default=0)
    p_act.add_argument("--sha", default="")
    p_act.add_argument("--message", default="")
    p_act.add_argument("--rebase", action="store_true")
    p_act.add_argument("--local-only", action="store_true")
    p_act.add_argument("--no-cleanup", action="store_true")
    p_act.add_argument("--json", action="store_true")

    args = parser.parse_args(argv)

    if args.cmd == "scan":
        by_wt, by_common = map_agents_by_worktree()
        roots = resolve_repo_roots(args.cwd)
        repo_agents = by_common.get(str(Path(roots["commonDir"]).resolve()), []) if roots else []
        data = scan_worktree(
            args.cwd,
            agent_panes_by_wt=by_wt,
            repo_agents=repo_agents,
            prefer_active_wt=not args.exact,
        )
        return _emit(data, 0 if data.get("ok") else 1)

    if args.cmd == "extras":
        data = fetch_extras(args.cwd)
        return _emit(data, 0 if data.get("ok") else 1)

    if args.cmd == "diff":
        roots = resolve_repo_roots(args.cwd)
        if not roots:
            return _emit({"ok": False, "error": f"Not a git repo: {args.cwd}"}, 1)
        reg = load_work_registry()
        cls = classify_repo(roots["primaryRoot"], registry=reg)
        default_branch = detect_default_branch(roots["primaryRoot"], cls.default_branch)
        listing = list_diff_files(
            roots["worktreePath"],
            args.mode,
            default_branch,
            commit_sha=args.commit or None,
        )
        file_path = args.file
        if not file_path and listing["files"]:
            file_path = listing["files"][0]["path"]
        patch_data = (
            get_file_patch(
                roots["worktreePath"],
                args.mode,
                file_path,
                default_branch,
                commit_sha=args.commit or None,
                full=args.full,
            )
            if file_path
            else None
        )
        return _emit({"ok": True, **listing, "selectedFile": file_path, "patch": patch_data})

    if args.cmd == "diff-all":
        roots = resolve_repo_roots(args.cwd)
        if not roots:
            return _emit({"ok": False, "error": f"Not a git repo: {args.cwd}"}, 1)
        reg = load_work_registry()
        cls = classify_repo(roots["primaryRoot"], registry=reg)
        default_branch = detect_default_branch(roots["primaryRoot"], cls.default_branch)
        data = get_all_patches(
            roots["worktreePath"],
            args.mode,
            default_branch,
            commit_sha=args.commit or None,
        )
        return _emit({"ok": True, **data})

    if args.cmd == "impact":
        roots = resolve_repo_roots(args.cwd)
        if not roots:
            return _emit({"ok": False, "error": f"Not a git repo: {args.cwd}"}, 1)
        reg = load_work_registry()
        cls = classify_repo(roots["primaryRoot"], registry=reg)
        default_branch = detect_default_branch(roots["primaryRoot"], cls.default_branch)
        listing = list_diff_files(
            roots["worktreePath"],
            args.mode,
            default_branch,
            commit_sha=args.commit or None,
        )
        changed = [f["path"] for f in listing.get("files", [])]
        data = analyze_diff_impact(
            roots["primaryRoot"],
            changed,
            worktree_path=roots["worktreePath"],
            repo_id=cls.repo_id or Path(roots["primaryRoot"]).name,
        )
        return _emit(data, 0 if data.get("ok") else 1)

    if args.cmd == "overview":
        return _emit(build_overview())

    if args.cmd == "action":
        if args.name == "dry-run-ship":
            res = action_personal_ship(
                args.cwd,
                dry_run=True,
                rebase=args.rebase,
                local_only=args.local_only,
                no_cleanup=args.no_cleanup,
            )
        elif args.name == "ship":
            res = action_personal_ship(
                args.cwd,
                dry_run=False,
                rebase=args.rebase,
                local_only=args.local_only,
                no_cleanup=args.no_cleanup,
            )
        elif args.name == "work-ship":
            res = action_work_ship(args.cwd)
        elif args.name == "gitlab-merge":
            res = action_gitlab_merge(args.cwd, iid=args.iid, expected_head_sha=args.sha)
        elif args.name == "cleanup":
            res = action_cleanup(args.cwd, branch=args.branch or None)
        elif args.name == "commit":
            res = action_personal_commit(args.cwd, message=args.message)
        else:
            res = {"ok": False, "error": f"Unknown action: {args.name}"}
        return _emit(res, 0 if res.get("ok") else 1)

    return _emit({"ok": False, "error": "unknown command"}, 2)


if __name__ == "__main__":
    raise SystemExit(main())
