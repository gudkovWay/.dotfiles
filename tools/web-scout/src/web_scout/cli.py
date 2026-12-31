"""CLI entrypoint for `scout` (web-scout)."""

from __future__ import annotations

import argparse
import json
import sys
from typing import Any

from web_scout import __version__
from web_scout.bundles import list_bundles, read_bundle
from web_scout.config import load_config, save_monthly_cap
from web_scout.cve import run_cve
from web_scout.doctor import run_doctor
from web_scout.exa import (
    ExaNotConfiguredError,
    ExaRequestError,
    ExaValidationError,
    parse_schema_arg,
    run_exa_contents,
    run_exa_search,
)
from web_scout.fetchers import run_fetch
from web_scout.models import ScoutResult
from web_scout.privacy import PrivacyViolationError, detect_work_context
from web_scout.repo import run_repo
from web_scout.research import run_research
from web_scout.store import BudgetError, BudgetLedger


def _split_csv(val: str | None) -> list[str] | None:
    if not val:
        return None
    items = [s.strip() for s in val.split(",") if s.strip()]
    return items or None


def _emit_result(res: ScoutResult, *, as_json: bool) -> None:
    if as_json:
        print(res.to_json())
    else:
        print(res.to_human_text())


def _emit_dict(data: dict[str, Any], *, as_json: bool) -> None:
    if as_json:
        print(json.dumps(data, ensure_ascii=False, indent=2))
    else:
        print(json.dumps(data, ensure_ascii=False, indent=2))


def _emit_error(kind: str, message: str, *, as_json: bool, exit_code: int = 2) -> int:
    if as_json:
        payload = {
            "source": "scout",
            "canonical_url": "",
            "content": "",
            "citations": [],
            "completeness": "error",
            "truncated": False,
            "next_cursor": None,
            "cache_hit": False,
            "cost_usd": 0.0,
            "status": kind,
            "error": message,
        }
        print(json.dumps(payload, ensure_ascii=False, indent=2))
    else:
        print(f"scout error [{kind}]: {message}", file=sys.stderr)
    return exit_code


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="scout",
        description="Stateless cross-harness web research, extraction, repo/CVE triage, and Exa 2026 CLI.",
    )
    parser.add_argument("--version", action="version", version=f"scout {__version__}")
    sub = parser.add_subparsers(dest="command", required=True)

    # 1. fetch
    p_fetch = sub.add_parser("fetch", help="Fetch URL through $0-first ladder or paginate local cursor.")
    p_fetch.add_argument("url", nargs="?", help="Target URL (optional when --cursor is used).")
    p_fetch.add_argument("--cursor", help="Local SQLite pagination cursor ID (0ms, $0).")
    p_fetch.add_argument("--max-chars", type=int, default=12000, help="Max chars returned before local cursor pagination.")
    p_fetch.add_argument("--egress", choices=("auto", "ru_direct", "global_proxy"), default="auto")
    p_fetch.add_argument("--profile", choices=("auto", "default", "work"), default="auto")
    p_fetch.add_argument("--js", action="store_true", help="Render JS SPA via guarded-run headless Chromium.")
    p_fetch.add_argument("--verify", action="store_true", help="For X posts, triangulate claims via Exa auto excluding X.")
    p_fetch.add_argument("--bundle", help="Record evidence into bundle ID.")
    p_fetch.add_argument("--json", action="store_true", help="Output uniform JSON contract.")

    # 2. repo
    p_repo = sub.add_parser("repo", help="$0 GitHub repo skeleton via gh api (+ optional --landscape).")
    p_repo.add_argument("target", help="owner/repo or https://github.com/owner/repo")
    p_repo.add_argument("--landscape", action="store_true", help="Add Exa alternatives + external critique searches.")
    p_repo.add_argument("--max-chars", type=int, default=12000)
    p_repo.add_argument("--egress", choices=("auto", "ru_direct", "global_proxy"), default="auto")
    p_repo.add_argument("--profile", choices=("auto", "default", "work"), default="auto")
    p_repo.add_argument("--bundle", help="Record evidence into bundle ID.")
    p_repo.add_argument("--json", action="store_true")

    # 3. cve
    p_cve = sub.add_parser("cve", help="$0 CVE/GHSA/pkg@ver triage via OSV + GHSA + npm (+ optional --breaking).")
    p_cve.add_argument("target", help="CVE-YYYY-NNNN, GHSA-xxxx-xxxx-xxxx, or pkg@ver")
    p_cve.add_argument("--breaking", action="store_true", help="Fetch migration/breaking-change highlights via Exa.")
    p_cve.add_argument("--ecosystem", help="Package ecosystem for pkg@ver (default: npm).")
    p_cve.add_argument("--max-chars", type=int, default=12000)
    p_cve.add_argument("--egress", choices=("auto", "ru_direct", "global_proxy"), default="auto")
    p_cve.add_argument("--profile", choices=("auto", "default", "work"), default="auto")
    p_cve.add_argument("--bundle", help="Record evidence into bundle ID.")
    p_cve.add_argument("--json", action="store_true")

    # 4. search
    p_search = sub.add_parser("search", help="2026 Exa /search (lite|auto|deep) with Dynamic Highlights.")
    p_search.add_argument("query", help="Search query.")
    p_search.add_argument("--mode", choices=("lite", "auto", "deep"), default=None)
    p_search.add_argument("--domains", help="Comma-separated includeDomains (supports paths/wildcards).")
    p_search.add_argument("--exclude", help="Comma-separated excludeDomains.")
    p_search.add_argument("--after", help="startPublishedDate (YYYY-MM-DD or ISO-8601).")
    p_search.add_argument("--num", type=int, default=8, help="numResults (default 8; >10 adds $0.001/extra).")
    p_search.add_argument("--highlights-chars", type=int, default=600, help="Dynamic highlights maxCharacters.")
    p_search.add_argument("--objective", help="High-level search objective (auto/deep only).")
    p_search.add_argument("--schema", help="JSON schema string or path for deep outputSchema.")
    p_search.add_argument("--category", help="Allowed 2026 Exa category (auto/deep only; never tweet/github/pdf).")
    p_search.add_argument("--max-chars", type=int, default=12000)
    p_search.add_argument("--egress", choices=("auto", "ru_direct", "global_proxy"), default="auto")
    p_search.add_argument("--profile", choices=("auto", "default", "work"), default="auto")
    p_search.add_argument("--bundle", help="Record evidence into bundle ID.")
    p_search.add_argument("--json", action="store_true")

    # 5. contents
    p_contents = sub.add_parser("contents", help="2026 Exa /contents (highlights/subpages/summary schema).")
    p_contents.add_argument("urls", nargs="+", help="One or more URLs (max 100).")
    p_contents.add_argument("--subpages", type=int, default=None, help="Number of subpages to crawl.")
    p_contents.add_argument("--subpage-target", help="Comma-separated subpage targets (e.g. docs,api,changelog,pricing).")
    p_contents.add_argument("--highlights", help="Optional highlights query string.")
    p_contents.add_argument("--highlights-chars", type=int, default=2000)
    p_contents.add_argument("--schema", help="JSON schema string or path for summary extraction (1 view).")
    p_contents.add_argument("--max-age-hours", type=int, default=24, help="Freshness threshold in hours (replaces livecrawl).")
    p_contents.add_argument("--max-chars", type=int, default=12000)
    p_contents.add_argument("--egress", choices=("auto", "ru_direct", "global_proxy"), default="auto")
    p_contents.add_argument("--profile", choices=("auto", "default", "work"), default="auto")
    p_contents.add_argument("--bundle", help="Record evidence into bundle ID.")
    p_contents.add_argument("--json", action="store_true")

    # 6. research
    p_res = sub.add_parser("research", help="Cached multi-angle or deep Exa research orchestrator.")
    p_res.add_argument("topic", help="Research topic.")
    p_res.add_argument("--mode", choices=("auto", "deep"), default="auto")
    p_res.add_argument("--domains", help="Comma-separated includeDomains.")
    p_res.add_argument("--exclude", help="Comma-separated excludeDomains.")
    p_res.add_argument("--after", help="startPublishedDate (YYYY-MM-DD).")
    p_res.add_argument("--schema", help="Optional JSON schema for --mode deep.")
    p_res.add_argument("--max-chars", type=int, default=12000)
    p_res.add_argument("--egress", choices=("auto", "ru_direct", "global_proxy"), default="auto")
    p_res.add_argument("--profile", choices=("auto", "default", "work"), default="auto")
    p_res.add_argument("--bundle", help="Record evidence into bundle ID.")
    p_res.add_argument("--json", action="store_true")

    # 7. bundle
    p_bun = sub.add_parser("bundle", help="Inspect shared Neon<->Astra evidence bundles.")
    p_bun.add_argument("action", choices=("list", "show"))
    p_bun.add_argument("bundle_id", nargs="?", help="Bundle ID (required for 'show').")
    p_bun.add_argument("--profile", choices=("auto", "default", "work"), default="auto")
    p_bun.add_argument("--json", action="store_true")

    # 8. budget
    p_bud = sub.add_parser("budget", help="Show or configure monthly Exa budget cap.")
    p_bud.add_argument("--set-cap", type=float, default=None, help="Set monthly Exa cap in USD (writes config.toml).")
    p_bud.add_argument("--json", action="store_true")

    # 9. doctor
    p_doc = sub.add_parser("doctor", help="Check Exa key perms, proxies, ledger, sanitizer, and helper binaries.")
    p_doc.add_argument("--profile", choices=("auto", "default", "work"), default="auto")
    p_doc.add_argument("--json", action="store_true")

    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    as_json = bool(getattr(args, "json", False))

    try:
        if args.command == "budget":
            if args.set_cap is not None:
                cfg = save_monthly_cap(args.set_cap)
            else:
                cfg = load_config()
            ledger = BudgetLedger(config=cfg)
            _emit_dict(ledger.status(), as_json=as_json)
            return 0

        profile_arg = getattr(args, "profile", "auto")
        ctx = detect_work_context(profile_arg)

        if args.command == "doctor":
            info = run_doctor(ctx)
            _emit_dict(info, as_json=as_json)
            return 0 if info.get("ok") else 1

        if args.command == "bundle":
            if args.action == "list":
                items = list_bundles(is_work=ctx.is_work)
                _emit_dict({"scope": "work" if ctx.is_work else "personal", "bundles": items}, as_json=as_json)
                return 0
            if not args.bundle_id:
                return _emit_error("validation_error", "bundle_id is required for `scout bundle show <ID>`.", as_json=as_json)
            data = read_bundle(args.bundle_id, is_work=ctx.is_work)
            _emit_dict(data, as_json=as_json)
            return 0

        if args.command == "fetch":
            res = run_fetch(
                args.url,
                cursor=args.cursor,
                max_chars=args.max_chars,
                egress=args.egress,
                js=args.js,
                verify=args.verify,
                ctx=ctx,
                bundle_id=args.bundle,
            )
            _emit_result(res, as_json=as_json)
            return 0

        if args.command == "repo":
            res = run_repo(
                args.target,
                landscape=args.landscape,
                max_chars=args.max_chars,
                egress=args.egress,
                ctx=ctx,
                bundle_id=args.bundle,
            )
            _emit_result(res, as_json=as_json)
            return 0

        if args.command == "cve":
            res = run_cve(
                args.target,
                breaking=args.breaking,
                ecosystem=args.ecosystem,
                max_chars=args.max_chars,
                egress=args.egress,
                ctx=ctx,
                bundle_id=args.bundle,
            )
            _emit_result(res, as_json=as_json)
            return 0

        if args.command == "search":
            schema_obj = parse_schema_arg(args.schema)
            mode = args.mode
            if mode is None:
                mode = "deep" if schema_obj is not None else ("auto" if args.objective else "lite")
            res = run_exa_search(
                args.query,
                mode=mode,
                include_domains=_split_csv(args.domains),
                exclude_domains=_split_csv(args.exclude),
                after=args.after,
                num_results=args.num,
                highlights_chars=args.highlights_chars,
                objective=args.objective,
                schema=schema_obj,
                category=args.category,
                max_chars=args.max_chars,
                egress=args.egress,
                ctx=ctx,
                bundle_id=args.bundle,
            )
            _emit_result(res, as_json=as_json)
            return 0

        if args.command == "contents":
            schema_obj = parse_schema_arg(args.schema)
            res = run_exa_contents(
                args.urls,
                subpages=args.subpages,
                subpage_target=_split_csv(args.subpage_target),
                highlights_query=args.highlights,
                highlights_chars=args.highlights_chars,
                schema=schema_obj,
                max_age_hours=args.max_age_hours,
                max_chars=args.max_chars,
                egress=args.egress,
                ctx=ctx,
                bundle_id=args.bundle,
            )
            _emit_result(res, as_json=as_json)
            return 0

        if args.command == "research":
            schema_obj = parse_schema_arg(args.schema)
            res = run_research(
                args.topic,
                mode=args.mode,
                include_domains=_split_csv(args.domains),
                exclude_domains=_split_csv(args.exclude),
                after=args.after,
                schema=schema_obj,
                max_chars=args.max_chars,
                egress=args.egress,
                ctx=ctx,
                bundle_id=args.bundle,
            )
            _emit_result(res, as_json=as_json)
            return 0

        return _emit_error("unknown_command", f"Unknown command: {args.command}", as_json=as_json)

    except PrivacyViolationError as exc:
        return _emit_error(f"privacy_blocked:{exc.category}", str(exc), as_json=as_json, exit_code=3)
    except BudgetError as exc:
        return _emit_error("budget_blocked", str(exc), as_json=as_json, exit_code=4)
    except (ExaValidationError, ValueError, KeyError, FileNotFoundError) as exc:
        return _emit_error("invalid_input", str(exc), as_json=as_json, exit_code=2)
    except (ExaNotConfiguredError, ExaRequestError, RuntimeError) as exc:
        return _emit_error("runtime_error", str(exc), as_json=as_json, exit_code=1)


if __name__ == "__main__":
    raise SystemExit(main())
