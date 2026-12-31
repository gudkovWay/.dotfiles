from __future__ import annotations

import base64
import json
from pathlib import Path
from unittest.mock import patch

import httpx

from web_scout.config import ScoutConfig
from web_scout.cve import run_cve
from web_scout.egress import EgressRoute
from web_scout.fetchers import detect_waf_or_captcha, run_fetch
from web_scout.models import ScoutResult
from web_scout.privacy import WorkContext
from web_scout.repo import run_repo
from web_scout.store import BudgetLedger, CacheStore, MetricsStore


def test_fetch_fxtwitter_with_article_and_verify(tmp_path: Path) -> None:
    cache = CacheStore(tmp_path / "c.sqlite")
    metrics = MetricsStore(tmp_path / "m.sqlite")
    ctx = WorkContext(profile="default")

    fx_body = {
        "code": 200,
        "thread": [
            {
                "id": "1234567890",
                "text": "New benchmark release https://example.org/bench",
                "created_at": "2026-12-30",
                "author": {"name": "Alice", "screen_name": "alice_dev"},
                "article": {
                    "title": "Deep Benchmark Writeup",
                    "content": {"blocks": [{"text": "Paragraph one of X article."}]},
                },
                "media": {"videos": [{"url": "https://video.twimg.com/clip.mp4"}]},
            }
        ],
    }
    fx_resp = httpx.Response(200, json=fx_body)
    route = EgressRoute(mode="global_proxy", proxy_url="http://127.0.0.1:10090")

    fake_verify = ScoutResult(
        source="exa_search_auto",
        canonical_url="scout://exa/search/auto",
        content="[1] Primary Paper\nURL: https://arxiv.org/abs/2612.00001",
        citations=[{"url": "https://arxiv.org/abs/2612.00001", "title": "Primary Paper"}],
        cost_usd=0.007,
    )

    with (
        patch("web_scout.fetchers.request_with_fallback", return_value=(fx_resp, route)),
        patch("web_scout.fetchers.run_exa_search", return_value=fake_verify) as m_ver,
    ):
        res = run_fetch(
            "https://x.com/alice_dev/status/1234567890?s=20",
            verify=True,
            ctx=ctx,
            cache=cache,
            metrics=metrics,
        )
        assert res.source == "fxtwitter"
        assert res.completeness == "complete"
        assert "Deep Benchmark Writeup" in res.content
        assert "video.twimg.com/clip.mp4" in res.content
        assert "Primary Source Verification" in res.content
        assert res.cost_usd == 0.007
        _, kwargs = m_ver.call_args
        assert kwargs["exclude_domains"] == ["x.com", "twitter.com"]
        assert kwargs["mode"] == "auto"


def test_fetch_ru_marketplace_delegates_to_ru_market(tmp_path: Path) -> None:
    res = run_fetch(
        "https://www.ozon.ru/product/some-ssd-12345/",
        ctx=WorkContext(profile="default"),
        cache=CacheStore(tmp_path / "c.sqlite"),
        metrics=MetricsStore(tmp_path / "m.sqlite"),
    )
    assert res.source == "ru_market"
    assert res.completeness == "delegated"
    assert res.status == "delegated"


def test_fetch_waf_captcha_fails_closed_gated(tmp_path: Path) -> None:
    cf_html = "<html><title>Just a moment...</title><body>cf-browser-verification turnstile</body></html>"
    assert detect_waf_or_captcha(403, {"cf-mitigated": "challenge"}, cf_html) is not None

    resp = httpx.Response(403, headers={"cf-mitigated": "challenge", "content-type": "text/html"}, text=cf_html)
    route = EgressRoute(mode="direct", proxy_url=None)
    with patch("web_scout.fetchers.request_with_fallback", return_value=(resp, route)):
        res = run_fetch(
            "https://protected.example.com/article",
            ctx=WorkContext(profile="default"),
            cache=CacheStore(tmp_path / "c.sqlite"),
            metrics=MetricsStore(tmp_path / "m.sqlite"),
        )
        assert res.completeness == "gated"
        assert res.status == "gated"
        assert res.content == ""
        d = res.to_dict()
        assert d["completeness"] == "gated"
        assert d["status"] == "gated"


def test_repo_skeleton_handles_truncated_tree(tmp_path: Path) -> None:
    readme_b64 = base64.b64encode(b"# Demo Repo\nFast tool.").decode("ascii")
    pyproj_b64 = base64.b64encode(b"[project]\nname = 'demo'\n").decode("ascii")

    def fake_gh(endpoint: str):
        if endpoint == "repos/acme/demo":
            return {"default_branch": "main", "description": "Demo tool", "stargazers_count": 42, "language": "Python", "license": {"spdx_id": "MIT"}, "homepage": "https://demo.dev"}
        if endpoint == "repos/acme/demo/commits/main":
            return {"sha": "abc123def456"}
        if endpoint == "repos/acme/demo/git/trees/abc123def456?recursive=1":
            return {"truncated": True, "tree": [{"path": "README.md", "type": "blob"}]}
        if endpoint == "repos/acme/demo/git/trees/abc123def456":
            return {
                "tree": [
                    {"path": "README.md", "type": "blob"},
                    {"path": "pyproject.toml", "type": "blob"},
                    {"path": "src", "type": "tree", "sha": "srcsha1"},
                ]
            }
        if endpoint == "repos/acme/demo/git/trees/srcsha1":
            return {"tree": [{"path": "main.py", "type": "blob"}]}
        if endpoint == "repos/acme/demo/readme?ref=abc123def456":
            return {"path": "README.md", "content": readme_b64}
        if endpoint == "repos/acme/demo/contents/pyproject.toml?ref=abc123def456":
            return {"encoding": "base64", "content": pyproj_b64}
        if endpoint == "repos/acme/demo/releases?per_page=3":
            return [{"tag_name": "v1.0.0", "name": "v1.0.0", "published_at": "2026-12-01", "html_url": "https://github.com/acme/demo/releases/tag/v1.0.0", "body": "Initial"}]
        raise RuntimeError(f"Unexpected endpoint {endpoint}")

    with patch("web_scout.repo._gh_api_json", side_effect=fake_gh):
        res = run_repo(
            "acme/demo",
            ctx=WorkContext(profile="default"),
            cache=CacheStore(tmp_path / "c.sqlite"),
            metrics=MetricsStore(tmp_path / "m.sqlite"),
        )
        assert res.source == "github_api"
        assert res.cost_usd == 0.0
        assert res.structured["source_rev"] == "abc123def456"
        assert res.structured["tree_truncated"] is True
        assert "src/main.py" in res.structured["tree_sample"]
        assert "pyproject.toml" in res.structured["manifests_found"]
        assert "blob/abc123def456/src/main.py" in res.content


def test_cve_osv_and_npm_lookup(tmp_path: Path) -> None:
    osv_payload = {
        "id": "GHSA-jr5f-v2jv-69x6",
        "aliases": ["CVE-2025-27152"],
        "summary": "Axios SSRF vulnerability",
        "details": "Request path can override baseURL.",
        "database_specific": {"severity": "HIGH"},
        "affected": [
            {
                "package": {"ecosystem": "npm", "name": "axios"},
                "ranges": [{"events": [{"introduced": "1.0.0"}, {"fixed": "1.8.2"}]}],
            }
        ],
        "references": [{"type": "ADVISORY", "url": "https://github.com/advisories/GHSA-jr5f-v2jv-69x6"}],
    }
    npm_payload = {"name": "axios", "dist-tags": {"latest": "1.8.4"}}
    route = EgressRoute(mode="direct", proxy_url=None)

    def fake_req(method: str, url: str, **kwargs):
        if "api.osv.dev" in url:
            return httpx.Response(200, json=osv_payload), route
        if "registry.npmjs.org" in url:
            return httpx.Response(200, json=npm_payload), route
        raise AssertionError(f"Unexpected URL: {url}")

    with (
        patch("web_scout.cve.request_with_fallback", side_effect=fake_req),
        patch("web_scout.cve._gh_api_advisory", return_value=None),
    ):
        res = run_cve(
            "CVE-2025-27152",
            ctx=WorkContext(profile="default"),
            cache=CacheStore(tmp_path / "c.sqlite"),
            metrics=MetricsStore(tmp_path / "m.sqlite"),
        )
        assert res.source == "osv"
        assert res.cost_usd == 0.0
        assert "1.8.2" in res.content
        assert res.structured["npm"]["latest"] == "1.8.4"
        assert res.structured["vulnerabilities"][0]["fixed_versions"] == ["1.8.2"]


def test_cve_merges_ghsa_semver_when_osv_only_has_git_commit(tmp_path: Path) -> None:
    osv_git_only = {
        "id": "CVE-2025-27152",
        "aliases": ["GHSA-jr5f-v2jv-69x6"],
        "summary": "Axios SSRF",
        "affected": [{"ranges": [{"events": [{"introduced": "0"}, {"fixed": "6e922e49"}]}]}],
        "references": [],
    }
    ghsa_payload = {
        "ghsa_id": "GHSA-jr5f-v2jv-69x6",
        "vulnerabilities": [
            {
                "package": {"ecosystem": "npm", "name": "axios"},
                "vulnerable_version_range": ">= 1.0.0, < 1.8.2",
                "first_patched_version": "1.8.2",
            }
        ],
    }
    npm_payload = {"name": "axios", "dist-tags": {"latest": "1.8.4"}}
    route = EgressRoute(mode="direct", proxy_url=None)

    def fake_req(method: str, url: str, **kwargs):
        if "api.osv.dev" in url:
            return httpx.Response(200, json=osv_git_only), route
        return httpx.Response(200, json=npm_payload), route

    with (
        patch("web_scout.cve.request_with_fallback", side_effect=fake_req),
        patch("web_scout.cve._gh_api_advisory", return_value=ghsa_payload),
    ):
        res = run_cve(
            "CVE-2025-27152",
            ctx=WorkContext(profile="default"),
            cache=CacheStore(tmp_path / "c2.sqlite"),
            metrics=MetricsStore(tmp_path / "m2.sqlite"),
        )
        assert res.structured["ghsa_enriched"] is True
        assert res.structured["vulnerabilities"][0]["fixed_versions"][0] == "1.8.2"
        assert res.structured["npm"]["latest"] == "1.8.4"
