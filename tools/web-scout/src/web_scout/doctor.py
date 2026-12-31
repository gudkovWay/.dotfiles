"""`scout doctor`: environment, secrets (never values!), proxies, ledger, sanitizer, and tool health check."""

from __future__ import annotations

import shutil
from pathlib import Path
from typing import Any

from web_scout.config import cache_root, load_config, personal_cache_db, work_cache_db
from web_scout.egress import DEFAULT_LOCAL_PROXY_PORTS, detect_local_proxy, probe_tcp
from web_scout.fetchers import GUARDED_RUN_PATH
from web_scout.privacy import (
    WORK_REPOS_MODULE_PATH,
    WorkContext,
    load_sanitizer_policy,
    sanitizer_config_path,
)
from web_scout.secrets import inspect_exa_key
from web_scout.store import BudgetLedger, LedgerCorruptedError, MetricsStore


def run_doctor(ctx: WorkContext) -> dict[str, Any]:
    cfg = load_config()
    sec = inspect_exa_key()

    # Budget & ledger health
    try:
        ledger = BudgetLedger(config=cfg)
        budget_info = ledger.status()
        ledger_ok = True
        ledger_error = None
    except LedgerCorruptedError as exc:
        budget_info = None
        ledger_ok = False
        ledger_error = str(exc)

    # Proxy probes
    proxy_ports = {str(p): probe_tcp("127.0.0.1", p) for p in DEFAULT_LOCAL_PROXY_PORTS}
    active_proxy = detect_local_proxy()

    # External helper tools
    tools = {
        "gh": shutil.which("gh"),
        "pdftotext": shutil.which("pdftotext"),
        "trafilatura": shutil.which("trafilatura"),
        "ru-market": shutil.which("ru-market"),
        "chromium": shutil.which("chromium") or shutil.which("chromium-browser") or shutil.which("google-chrome"),
        "guarded-run": str(GUARDED_RUN_PATH) if GUARDED_RUN_PATH.exists() else None,
    }

    # Privacy & sanitizer status
    san_path = sanitizer_config_path()
    try:
        pol = load_sanitizer_policy()
        sanitizer_status = {
            "ok": True,
            "path": str(san_path),
            "file_exists": san_path.exists(),
            "source": pol.source,
            "blocked_hosts_count": len(pol.blocked_hosts),
            "blocked_terms_count": len(pol.blocked_terms),
            "blocked_regexes_count": len(pol.blocked_regexes),
            "warnings": pol.warnings,
        }
    except Exception as exc:
        sanitizer_status = {
            "ok": False,
            "path": str(san_path),
            "file_exists": san_path.exists(),
            "error": str(exc),
        }

    # Metrics summary
    try:
        metrics_summary = MetricsStore().summary(days=30)
    except Exception as exc:
        metrics_summary = {"error": str(exc)}

    cache_db = work_cache_db(ctx.repo_id or "work") if ctx.is_work else personal_cache_db()
    ok = ledger_ok and sanitizer_status["ok"]

    return {
        "ok": ok,
        "profile": ctx.profile,
        "work_repo_id": ctx.repo_id,
        "work_detection_reason": ctx.reason,
        "work_repos_module_exists": WORK_REPOS_MODULE_PATH.exists(),
        "exa_secret": {
            "path": str(sec.path),
            "exists": sec.exists,
            "configured": sec.configured,
            "mode": sec.mode_octal,
            "perms_ok": sec.perms_ok,
            "warning": sec.warning,
        },
        "config": {
            "path": str(cfg.config_path),
            "exists": cfg.config_path.exists(),
            "monthly_cap_usd": cfg.monthly_cap_usd,
            "cap_source": cfg.cap_source,
            "ru_ca_bundle": cfg.ru_ca_bundle,
            "ru_ca_exists": bool(cfg.ru_ca_bundle and Path(cfg.ru_ca_bundle).is_file()),
        },
        "budget": budget_info if ledger_ok else {"error": ledger_error},
        "cache": {
            "root": str(cache_root()),
            "active_db": str(cache_db),
        },
        "egress": {
            "proxy_ports": proxy_ports,
            "selected_global_proxy": active_proxy,
        },
        "tools": tools,
        "sanitizer": sanitizer_status,
        "metrics_30d": metrics_summary,
    }
