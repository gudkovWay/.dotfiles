"""`scout repo`: $0 gh api skeleton for tool-dissect + optional --landscape Exa comparison."""

from __future__ import annotations

import base64
import json
import re
import shutil
import subprocess
import time
from typing import Any
from urllib.parse import urlsplit

from web_scout.bundles import append_bundle_record
from web_scout.config import ScoutConfig, load_config
from web_scout.exa import ExaNotConfiguredError, run_exa_search
from web_scout.models import ScoutResult, utc_now_iso
from web_scout.privacy import WorkContext, enforce_url
from web_scout.secrets import sanitized_subprocess_env
from web_scout.store import BudgetError, BudgetLedger, CacheStore, MetricsStore

MANIFEST_FILES = (
    "pyproject.toml",
    "package.json",
    "Cargo.toml",
    "go.mod",
    "composer.json",
    "Gemfile",
    "Makefile",
    "Dockerfile",
)

KEY_SUBDIRS = ("src", "packages", "cmd", "lib", "apps", "internal", "pkg")

OWNER_REPO_RE = re.compile(r"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$")


def parse_repo_target(target: str) -> tuple[str, str]:
    raw = (target or "").strip().rstrip("/")
    if raw.endswith(".git"):
        raw = raw[:-4]
    if "://" in raw or raw.startswith("github.com/"):
        parts = urlsplit(raw if "://" in raw else f"https://{raw}")
        host = (parts.hostname or "").lower()
        if host not in {"github.com", "www.github.com"}:
            raise ValueError(f"Unsupported repository host {host!r}; expected github.com or owner/repo.")
        segs = [s for s in parts.path.split("/") if s]
        if len(segs) < 2:
            raise ValueError(f"Cannot extract owner/repo from URL: {target!r}")
        return segs[0], segs[1]
    if OWNER_REPO_RE.match(raw):
        owner, repo = raw.split("/", 1)
        return owner, repo
    raise ValueError(f"Invalid repository target {target!r}; expected owner/repo or https://github.com/owner/repo.")


def _gh_api_json(endpoint: str) -> Any:
    gh = shutil.which("gh")
    if not gh:
        raise RuntimeError("gh CLI not found in PATH")
    proc = subprocess.run(
        [gh, "api", endpoint],
        capture_output=True,
        text=True,
        timeout=25,
        env=sanitized_subprocess_env(),
    )
    if proc.returncode != 0:
        raise RuntimeError(f"gh api {endpoint} failed: {proc.stderr.strip()[:240]}")
    return json.loads(proc.stdout)


def _decode_github_file(owner: str, repo: str, path: str, ref: str, max_bytes: int = 8000) -> str | None:
    try:
        data = _gh_api_json(f"repos/{owner}/{repo}/contents/{path}?ref={ref}")
    except Exception:
        return None
    if isinstance(data, dict) and data.get("encoding") == "base64" and data.get("content"):
        raw = base64.b64decode(data["content"]).decode("utf-8", errors="replace")
        return raw[:max_bytes]
    return None


def _fetch_tree_paths(owner: str, repo: str, sha: str) -> tuple[list[str], bool]:
    tree_data = _gh_api_json(f"repos/{owner}/{repo}/git/trees/{sha}?recursive=1")
    truncated = bool(tree_data.get("truncated"))
    entries = tree_data.get("tree") or []
    paths = [str(e.get("path")) for e in entries if isinstance(e, dict) and e.get("path")]

    if truncated:
        # Cleanly handle truncated trees by inspecting root + key directories non-recursively
        root_tree = _gh_api_json(f"repos/{owner}/{repo}/git/trees/{sha}")
        root_entries = root_tree.get("tree") or []
        expanded: list[str] = []
        for e in root_entries:
            if not isinstance(e, dict) or not e.get("path"):
                continue
            p = str(e["path"])
            expanded.append(p)
            if e.get("type") == "tree" and p in KEY_SUBDIRS and e.get("sha"):
                try:
                    sub = _gh_api_json(f"repos/{owner}/{repo}/git/trees/{e['sha']}")
                    for se in sub.get("tree") or []:
                        if isinstance(se, dict) and se.get("path"):
                            expanded.append(f"{p}/{se['path']}")
                except Exception:
                    pass
        paths = sorted(set(expanded))
    return paths, truncated


def run_repo(
    target: str,
    *,
    landscape: bool = False,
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
    owner, repo = parse_repo_target(target)
    canonical = f"https://github.com/{owner}/{repo}"
    enforce_url(canonical, ctx)

    store = cache or CacheStore.for_profile(is_work=ctx.is_work, repo_id=ctx.repo_id)
    metrics_store = metrics or MetricsStore()
    cache_key = store.make_key("repo", {"owner": owner, "repo": repo, "landscape": landscape})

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
            command="repo",
            engine="github_api",
            profile=ctx.profile,
            cache_hit=True,
            status="ok",
            cost_usd=0.0,
            latency_ms=int((time.monotonic() - t0) * 1000),
        )
        return res

    meta_json = _gh_api_json(f"repos/{owner}/{repo}")
    default_branch = str(meta_json.get("default_branch") or "main")
    commit_json = _gh_api_json(f"repos/{owner}/{repo}/commits/{default_branch}")
    source_rev = str(commit_json.get("sha") or default_branch)
    tree_paths, tree_truncated = _fetch_tree_paths(owner, repo, source_rev)

    # README
    readme_text = ""
    readme_path = "README.md"
    try:
        rm = _gh_api_json(f"repos/{owner}/{repo}/readme?ref={source_rev}")
        if isinstance(rm, dict) and rm.get("content"):
            readme_path = str(rm.get("path") or "README.md")
            readme_text = base64.b64decode(rm["content"]).decode("utf-8", errors="replace")[:6000]
    except Exception:
        pass

    # Manifests present in root
    tree_set = set(tree_paths)
    manifests: dict[str, str] = {}
    for mf in MANIFEST_FILES:
        if mf in tree_set:
            body = _decode_github_file(owner, repo, mf, source_rev, max_bytes=3000)
            if body is not None:
                manifests[mf] = body

    # Releases (latest 3)
    releases: list[dict[str, Any]] = []
    try:
        rels = _gh_api_json(f"repos/{owner}/{repo}/releases?per_page=3")
        if isinstance(rels, list):
            for r in rels:
                if isinstance(r, dict):
                    releases.append(
                        {
                            "tag": r.get("tag_name"),
                            "name": r.get("name"),
                            "published_at": r.get("published_at"),
                            "url": r.get("html_url"),
                            "notes_excerpt": (r.get("body") or "")[:400],
                        }
                    )
    except Exception:
        pass

    license_info = (meta_json.get("license") or {}).get("spdx_id")
    homepage = (meta_json.get("homepage") or "").strip()
    description = (meta_json.get("description") or "").strip()

    citations: list[dict[str, Any]] = [
        {"url": canonical, "title": f"{owner}/{repo}"},
        {"url": f"{canonical}/blob/{source_rev}/{readme_path}", "title": f"{owner}/{repo} {readme_path}"},
    ]
    for mf in manifests:
        citations.append({"url": f"{canonical}/blob/{source_rev}/{mf}", "title": mf})

    lines = [
        f"# {owner}/{repo}",
        f"Description: {description or '(none)'}",
        f"Default branch: {default_branch} | source_rev: {source_rev}",
        f"Stars: {meta_json.get('stargazers_count', 0)} | Language: {meta_json.get('language')} | License: {license_info}",
        f"Homepage: {homepage or '(none)'}",
        "",
        f"## File Tree ({len(tree_paths)} paths{' — truncated, root+key dirs expanded' if tree_truncated else ''})",
    ]
    for p in tree_paths[:120]:
        lines.append(f"  - {p}  ({canonical}/blob/{source_rev}/{p})")
    if len(tree_paths) > 120:
        lines.append(f"  ... (+{len(tree_paths) - 120} more paths)")

    if releases:
        lines.append("\n## Latest Releases")
        for r in releases:
            lines.append(f"- {r['tag']} ({r['published_at']}): {r['url']}")

    if manifests:
        lines.append("\n## Key Manifests")
        for mf, body in manifests.items():
            lines.append(f"\n### {mf} ({canonical}/blob/{source_rev}/{mf})")
            lines.append(body[:1500])

    if readme_text:
        lines.append(f"\n## {readme_path} (excerpt)")
        lines.append(readme_text[:3500])

    structured: dict[str, Any] = {
        "owner": owner,
        "repo": repo,
        "canonical_url": canonical,
        "default_branch": default_branch,
        "source_rev": source_rev,
        "stars": meta_json.get("stargazers_count", 0),
        "language": meta_json.get("language"),
        "license": license_info,
        "homepage": homepage or None,
        "tree_truncated": tree_truncated,
        "tree_sample": tree_paths[:120],
        "manifests_found": sorted(manifests.keys()),
        "releases": releases,
    }

    cost_usd = 0.0
    warnings: list[str] = []

    if landscape:
        # 1) Alternatives on GitHub
        alt_query = f"alternatives to {repo} {description[:100]}".strip()
        try:
            alt_res = run_exa_search(
                alt_query,
                mode="lite",
                include_domains=["github.com"],
                num_results=6,
                highlights_chars=400,
                egress=egress,
                ctx=ctx,
                config=cfg,
                cache=store,
                ledger=ledger,
            )
            cost_usd += alt_res.cost_usd
            lines.append("\n## Landscape: GitHub Alternatives")
            lines.append(alt_res.content)
            citations.extend(alt_res.citations)
            structured["landscape_alternatives"] = alt_res.citations
        except (ExaNotConfiguredError, BudgetError, Exception) as exc:
            warnings.append(f"--landscape alternatives search failed: {exc}")

        # 2) External critique / postmortems excluding repo marketing domain
        exclude_doms = ["github.com"]
        if homepage:
            hp_host = (urlsplit(homepage if "://" in homepage else f"https://{homepage}").hostname or "").lower()
            if hp_host:
                exclude_doms.append(hp_host)
        critique_query = f'"{repo}" limitations OR issues OR postmortem OR comparison OR benchmark'
        try:
            crit_res = run_exa_search(
                critique_query,
                mode="auto",
                exclude_domains=exclude_doms,
                num_results=5,
                highlights_chars=500,
                egress=egress,
                ctx=ctx,
                config=cfg,
                cache=store,
                ledger=ledger,
            )
            cost_usd += crit_res.cost_usd
            lines.append("\n## Landscape: External Critique & Benchmarks")
            lines.append(crit_res.content)
            citations.extend(crit_res.citations)
            structured["landscape_critique"] = crit_res.citations
        except (ExaNotConfiguredError, BudgetError, Exception) as exc:
            warnings.append(f"--landscape external critique failed: {exc}")

    res = ScoutResult(
        source="github_api",
        canonical_url=canonical,
        fetched_at=utc_now_iso(),
        content="\n".join(lines).strip(),
        citations=citations,
        completeness="complete",
        cost_usd=cost_usd,
        profile=ctx.profile,
        bundle_id=bundle_id,
        warnings=warnings,
        meta={"source_rev": source_rev, "tree_count": len(tree_paths), "tree_truncated": tree_truncated},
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
        command="repo",
        engine="github_api+exa" if landscape else "github_api",
        profile=ctx.profile,
        cache_hit=False,
        status="complete",
        cost_usd=cost_usd,
        latency_ms=int((time.monotonic() - t0) * 1000),
    )
    return res
