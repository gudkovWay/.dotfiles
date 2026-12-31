"""`scout cve`: $0 OSV + gh api GHSA + npm registry lookup + optional --breaking Exa highlights."""

from __future__ import annotations

import json
import re
import shutil
import subprocess
import time
from typing import Any

from web_scout.bundles import append_bundle_record
from web_scout.config import ScoutConfig, load_config
from web_scout.egress import request_with_fallback
from web_scout.exa import ExaNotConfiguredError, run_exa_search
from web_scout.models import ScoutResult, utc_now_iso
from web_scout.privacy import WorkContext, enforce_query
from web_scout.secrets import sanitized_subprocess_env
from web_scout.store import BudgetError, BudgetLedger, CacheStore, MetricsStore

OSV_VULN_URL = "https://api.osv.dev/v1/vulns/{vuln_id}"
OSV_QUERY_URL = "https://api.osv.dev/v1/query"
NPM_REGISTRY_URL = "https://registry.npmjs.org/{pkg}"

VULN_ID_RE = re.compile(r"^(?:CVE-\d{4}-\d{4,}|GHSA-[a-z0-9]{4}-[a-z0-9]{4}-[a-z0-9]{4}|PYSEC-\d{4}-\d+|GO-\d{4}-\d+|RUSTSEC-\d{4}-\d+)$", re.IGNORECASE)

OFFICIAL_MIGRATION_DOMAINS = [
    "github.com",
    "vuejs.org",
    "nuxt.com",
    "vite.dev",
    "vitejs.dev",
    "reka-ui.com",
    "nodejs.org",
    "docs.python.org",
]


def parse_cve_target(target: str, ecosystem: str | None = None) -> dict[str, Any]:
    raw = (target or "").strip()
    if not raw:
        raise ValueError("CVE/GHSA ID or pkg@version is required.")
    if VULN_ID_RE.match(raw):
        return {"kind": "vuln_id", "id": raw.upper() if raw.upper().startswith(("CVE-", "PYSEC-", "GO-", "RUSTSEC-")) else raw}

    # pkg@ver or ecosystem:pkg@ver (handles scoped npm packages like @nuxt/kit@3.14.0)
    eco = ecosystem
    rest = raw
    if ":" in raw and not raw.startswith("@"):
        maybe_eco, maybe_rest = raw.split(":", 1)
        if maybe_eco.lower() in {"npm", "pypi", "go", "crates.io", "cargo", "maven", "rubygems", "nuget"}:
            eco = {"pypi": "PyPI", "go": "Go", "cargo": "crates.io"}.get(maybe_eco.lower(), maybe_eco)
            rest = maybe_rest

    if "@" in rest[1:]:
        idx = rest.rfind("@")
        pkg = rest[:idx]
        ver = rest[idx + 1 :]
    else:
        pkg = rest
        ver = None
    return {"kind": "package", "package": pkg, "version": ver, "ecosystem": eco or "npm"}


def _gh_api_advisory(ghsa_id: str) -> dict[str, Any] | None:
    gh = shutil.which("gh")
    if not gh:
        return None
    try:
        proc = subprocess.run(
            [gh, "api", f"advisories/{ghsa_id}"],
            capture_output=True,
            text=True,
            timeout=15,
            env=sanitized_subprocess_env(),
        )
        if proc.returncode == 0 and proc.stdout.strip():
            return json.loads(proc.stdout)
    except Exception:
        pass
    return None


def _extract_osv_summary(vuln: dict[str, Any]) -> dict[str, Any]:
    affected_list: list[dict[str, Any]] = []
    fixed_versions: list[str] = []
    packages: list[dict[str, str]] = []

    for aff in vuln.get("affected") or []:
        if not isinstance(aff, dict):
            continue
        pkg = aff.get("package") or {}
        pkg_name = pkg.get("name") or ""
        pkg_eco = pkg.get("ecosystem") or ""
        if pkg_name:
            packages.append({"ecosystem": pkg_eco, "name": pkg_name})
        ranges_out: list[str] = []
        for rng in aff.get("ranges") or []:
            if not isinstance(rng, dict):
                continue
            for ev in rng.get("events") or []:
                if not isinstance(ev, dict):
                    continue
                if "introduced" in ev:
                    ranges_out.append(f">={ev['introduced']}")
                if "fixed" in ev:
                    ranges_out.append(f"<{ev['fixed']}")
                    if ev["fixed"] not in fixed_versions:
                        fixed_versions.append(str(ev["fixed"]))
                if "last_affected" in ev:
                    ranges_out.append(f"<={ev['last_affected']}")
        affected_list.append(
            {
                "ecosystem": pkg_eco,
                "package": pkg_name,
                "ranges": ranges_out,
            }
        )

    aliases = [str(a) for a in (vuln.get("aliases") or [])]
    refs = [
        {"type": r.get("type"), "url": r.get("url")}
        for r in (vuln.get("references") or [])
        if isinstance(r, dict) and r.get("url")
    ]
    sev = vuln.get("severity") or []
    db_sev = (vuln.get("database_specific") or {}).get("severity")

    return {
        "id": vuln.get("id"),
        "aliases": aliases,
        "summary": vuln.get("summary") or "",
        "details": (vuln.get("details") or "")[:2000],
        "published": vuln.get("published"),
        "modified": vuln.get("modified"),
        "severity": db_sev or (sev[0].get("score") if sev and isinstance(sev[0], dict) else None),
        "packages": packages,
        "affected": affected_list,
        "fixed_versions": fixed_versions,
        "references": refs,
    }


def _fetch_npm_latest(pkg: str, egress: str) -> dict[str, Any] | None:
    try:
        resp, _ = request_with_fallback("GET", NPM_REGISTRY_URL.format(pkg=pkg), egress=egress, timeout=12.0)
        if resp.status_code == 200:
            data = resp.json()
            dist_tags = data.get("dist-tags") or {}
            return {
                "name": data.get("name"),
                "latest": dist_tags.get("latest"),
                "dist_tags": dist_tags,
                "homepage": data.get("homepage"),
            }
    except Exception:
        pass
    return None


def run_cve(
    target: str,
    *,
    breaking: bool = False,
    ecosystem: str | None = None,
    max_chars: int = 12000,
    egress: str = "auto",
    ctx: WorkContext,
    bundle_id: str | None = None,
    config: ScoutConfig | None = None,
    cache: CacheStore | None = None,
    ledger: BudgetLedger | None = None,
    metrics: MetricsStore | None = None,
) -> ScoutResult:
    t0 = time.monotonic()
    cfg = config or load_config()
    enforce_query(target, ctx)
    parsed = parse_cve_target(target, ecosystem=ecosystem)

    store = cache or CacheStore.for_profile(is_work=ctx.is_work, repo_id=ctx.repo_id)
    metrics_store = metrics or MetricsStore()
    cache_key = store.make_key("cve", {"parsed": parsed, "breaking": breaking})

    cached = store.get(cache_key)
    if cached is not None:
        res = ScoutResult(
            source=cached["source"],
            canonical_url=cached["canonical_url"],
            fetched_at=cached["fetched_at"],
            content=cached["content"],
            citations=cached["citations"],
            completeness=cached["completeness"],
            cache_hit=True,
            cost_usd=0.0,
            profile=ctx.profile,
            bundle_id=bundle_id,
            meta=cached["meta"],
            structured=cached["structured"],
        )
        res = store.paginate_and_cache(cache_key, res, max_chars=max_chars, store_in_cache=False)
        if bundle_id:
            append_bundle_record(bundle_id, res, cache_key=cache_key, is_work=ctx.is_work)
        metrics_store.record(
            command="cve",
            engine="osv",
            profile=ctx.profile,
            cache_hit=True,
            status="ok",
            cost_usd=0.0,
            latency_ms=int((time.monotonic() - t0) * 1000),
        )
        return res

    warnings: list[str] = []
    vulns_out: list[dict[str, Any]] = []
    ghsa_advisory: dict[str, Any] | None = None
    npm_info: dict[str, Any] | None = None
    canonical = ""

    if parsed["kind"] == "vuln_id":
        vid = parsed["id"]
        canonical = f"https://osv.dev/vulnerability/{vid}"
        resp, _ = request_with_fallback("GET", OSV_VULN_URL.format(vuln_id=vid), egress=egress, timeout=20.0)
        if resp.status_code == 200:
            vulns_out.append(_extract_osv_summary(resp.json()))
        else:
            warnings.append(f"OSV returned HTTP {resp.status_code} for {vid}")

        # GHSA enrichment via gh api
        ghsa_id = vid if vid.upper().startswith("GHSA-") else None
        if not ghsa_id and vulns_out:
            for a in vulns_out[0].get("aliases") or []:
                if a.upper().startswith("GHSA-"):
                    ghsa_id = a
                    break
        if ghsa_id:
            ghsa_advisory = _gh_api_advisory(ghsa_id)
            if ghsa_advisory and not vulns_out:
                canonical = ghsa_advisory.get("html_url") or f"https://github.com/advisories/{ghsa_id}"
                vulns_out.append(
                    {
                        "id": ghsa_advisory.get("ghsa_id"),
                        "aliases": [ghsa_advisory.get("cve_id")] if ghsa_advisory.get("cve_id") else [],
                        "summary": ghsa_advisory.get("summary") or "",
                        "details": (ghsa_advisory.get("description") or "")[:2000],
                        "severity": ghsa_advisory.get("severity"),
                        "packages": [
                            {
                                "ecosystem": (v.get("package") or {}).get("ecosystem", ""),
                                "name": (v.get("package") or {}).get("name", ""),
                            }
                            for v in (ghsa_advisory.get("vulnerabilities") or [])
                        ],
                        "affected": [
                            {
                                "ecosystem": (v.get("package") or {}).get("ecosystem", ""),
                                "package": (v.get("package") or {}).get("name", ""),
                                "ranges": [v.get("vulnerable_version_range") or ""],
                            }
                            for v in (ghsa_advisory.get("vulnerabilities") or [])
                        ],
                        "fixed_versions": [
                            v["first_patched_version"]
                            for v in (ghsa_advisory.get("vulnerabilities") or [])
                            if v.get("first_patched_version")
                        ],
                        "references": [{"type": "ADVISORY", "url": u} for u in (ghsa_advisory.get("references") or [])],
                    }
                )
            elif ghsa_advisory and vulns_out:
                # Merge GHSA ecosystem/package & semver first_patched_version when OSV CVE only has git commits
                primary = vulns_out[0]
                ghsa_vulns = ghsa_advisory.get("vulnerabilities") or []
                for gv in ghsa_vulns:
                    if not isinstance(gv, dict):
                        continue
                    gpkg = gv.get("package") or {}
                    eco = gpkg.get("ecosystem") or ""
                    pname = gpkg.get("name") or ""
                    if pname and not any(p.get("name") == pname for p in primary["packages"]):
                        primary["packages"].append({"ecosystem": eco, "name": pname})
                    patched = gv.get("first_patched_version")
                    if patched and patched not in primary["fixed_versions"]:
                        primary["fixed_versions"].insert(0, str(patched))
                    vrange = gv.get("vulnerable_version_range")
                    if pname and vrange:
                        primary["affected"].insert(
                            0,
                            {"ecosystem": eco, "package": pname, "ranges": [str(vrange)]},
                        )

        # npm enrichment if npm package detected
        if vulns_out:
            for pkg in vulns_out[0].get("packages") or []:
                if (pkg.get("ecosystem") or "").lower() == "npm" and pkg.get("name"):
                    npm_info = _fetch_npm_latest(pkg["name"], egress=egress)
                    break
    else:
        pkg = parsed["package"]
        ver = parsed["version"]
        eco = parsed["ecosystem"]
        canonical = f"https://osv.dev/list?q={pkg}"
        q_body: dict[str, Any] = {"package": {"name": pkg, "ecosystem": eco}}
        if ver:
            q_body["version"] = ver
        resp, _ = request_with_fallback("POST", OSV_QUERY_URL, egress=egress, timeout=20.0, json_body=q_body)
        if resp.status_code == 200:
            data = resp.json()
            for v in (data.get("vulns") or [])[:15]:
                if isinstance(v, dict):
                    vulns_out.append(_extract_osv_summary(v))
        else:
            warnings.append(f"OSV query returned HTTP {resp.status_code}")

        if eco.lower() == "npm":
            npm_info = _fetch_npm_latest(pkg, egress=egress)

    citations: list[dict[str, Any]] = [{"url": canonical, "title": f"OSV {target}"}]
    lines: list[str] = [f"# Vulnerability Triage: {target}"]
    if npm_info:
        lines.append(f"npm registry: {npm_info['name']} latest={npm_info.get('latest')}")
    if not vulns_out:
        lines.append("No matching vulnerabilities found in OSV/GHSA.")
    for v in vulns_out:
        lines.append(f"\n## {v['id']} (severity: {v.get('severity') or 'unknown'})")
        if v.get("aliases"):
            lines.append(f"Aliases: {', '.join(v['aliases'])}")
        if v.get("summary"):
            lines.append(f"Summary: {v['summary']}")
        if v.get("fixed_versions"):
            lines.append(f"Fixed versions: {', '.join(v['fixed_versions'])}")
        for aff in v.get("affected") or []:
            lines.append(
                f"Affected: {aff.get('ecosystem')}:{aff.get('package')} ({', '.join(aff.get('ranges') or [])})"
            )
        if v.get("details"):
            lines.append("\nDetails:")
            lines.append(v["details"][:1200])
        for r in (v.get("references") or [])[:6]:
            citations.append({"url": r["url"], "title": r.get("type") or "Reference"})

    cost_usd = 0.0
    breaking_notes = None
    if breaking:
        pkg_names = sorted(
            {
                p["name"]
                for v in vulns_out
                for p in (v.get("packages") or [])
                if p.get("name")
            }
        )
        subject = pkg_names[0] if pkg_names else (parsed.get("package") or target)
        fixed_hint = vulns_out[0]["fixed_versions"][0] if (vulns_out and vulns_out[0].get("fixed_versions")) else ""
        br_query = f"{subject} {fixed_hint} breaking changes migration guide release notes".strip()
        try:
            br_res = run_exa_search(
                br_query,
                mode="lite",
                include_domains=OFFICIAL_MIGRATION_DOMAINS,
                num_results=5,
                highlights_chars=500,
                egress=egress,
                ctx=ctx,
                config=cfg,
                cache=store,
                ledger=ledger,
            )
            cost_usd += br_res.cost_usd
            breaking_notes = br_res.content
            lines.append("\n## Breaking Changes & Migration Highlights")
            lines.append(br_res.content)
            citations.extend(br_res.citations)
        except (ExaNotConfiguredError, BudgetError, Exception) as exc:
            warnings.append(f"--breaking Exa highlights failed: {exc}")

    structured = {
        "target": parsed,
        "vulnerabilities": vulns_out,
        "ghsa_enriched": ghsa_advisory is not None,
        "npm": npm_info,
        "breaking_notes_included": breaking_notes is not None,
    }
    completeness = "complete" if (vulns_out or parsed["kind"] == "package") else "unavailable"
    res = ScoutResult(
        source="osv",
        canonical_url=canonical,
        fetched_at=utc_now_iso(),
        content="\n".join(lines).strip(),
        citations=citations,
        completeness=completeness,
        cost_usd=cost_usd,
        profile=ctx.profile,
        bundle_id=bundle_id,
        warnings=warnings,
        meta={"vuln_count": len(vulns_out), "ghsa_enriched": ghsa_advisory is not None},
        structured=structured,
    )
    res = store.paginate_and_cache(
        cache_key,
        res,
        max_chars=max_chars,
        ttl_seconds=cfg.cache_ttl_seconds,
        store_in_cache=True,
    )
    if bundle_id:
        append_bundle_record(bundle_id, res, cache_key=cache_key, is_work=ctx.is_work)
    metrics_store.record(
        command="cve",
        engine="osv+exa" if breaking else "osv",
        profile=ctx.profile,
        cache_hit=False,
        status=completeness,
        cost_usd=cost_usd,
        latency_ms=int((time.monotonic() - t0) * 1000),
    )
    return res
