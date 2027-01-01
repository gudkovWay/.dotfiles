from __future__ import annotations

import ssl
from ipaddress import IPv4Address
from pathlib import Path

import pytest

from web_scout.egress import (
    EgressRoute,
    choose_egress,
    classify_tls_error,
    is_ru_ca_allowlisted,
    resolve_ru_ca_bundle,
)
from web_scout.privacy import (
    SanitizerConfigError,
    WorkContext,
    check_url_privacy,
    detect_work_context,
    fix_site_domain_typo,
    load_sanitizer_policy,
    sanitize_query,
)


def test_fix_site_domain_typo() -> None:
    q1, fixed1 = fix_site_domain_typo("vue vapor site.vuejs.org docs")
    assert fixed1 is True
    assert q1 == "vue vapor site:vuejs.org docs"

    q2, fixed2 = fix_site_domain_typo("https://site.vuejs.org/guide")
    assert fixed2 is False
    assert q2 == "https://site.vuejs.org/guide"

    q3, fixed3 = fix_site_domain_typo("mysite.com benchmark")
    assert fixed3 is False
    assert q3 == "mysite.com benchmark"


def test_work_sanitizer_blocks_dirty_and_allows_oss(tmp_path: Path) -> None:
    san_file = tmp_path / "work-sanitizer.yaml"
    san_file.write_text(
        """
auto_derive_from_work_repos: false
blocked_hosts:
  - gitlab.corp.example
  - "*.corp.example"
blocked_terms:
  - acmeinternal
  - corp-frontend
blocked_regexes:
  linear_ticket: "\\\\bFRONT-\\\\d+\\\\b"
allow_public_oss_hint: "Use generic OSS terms."
""",
        encoding="utf-8",
    )
    pol = load_sanitizer_policy(sanitizer_path=san_file)
    wctx = WorkContext(profile="work", repo_id="corp-frontend", reason="test")

    # Clean OSS & CVE queries allowed (with site.domain auto-fixed and benign .env.local allowed)
    ok = sanitize_query("vue 3.6 vapor mode site.vuejs.org CVE-2025-27152", wctx, pol)
    assert ok.allowed is True
    assert ok.cleaned_text == "vue 3.6 vapor mode site:vuejs.org CVE-2025-27152"

    ok_env_local = sanitize_query("nuxt .env.local priority order", wctx, pol)
    assert ok_env_local.allowed is True
    ok_env_dev_local = sanitize_query("vite .env.development.local precedence", wctx, pol)
    assert ok_env_dev_local.allowed is True

    # Real *.local host still blocked even alongside .env.local
    bad_local_host = sanitize_query("nuxt .env.local api.local endpoint", wctx, pol)
    assert bad_local_host.allowed is False
    assert bad_local_host.category == "blocked_host"

    # Dirty queries blocked without echoing secrets/values (including substring matches on blocked terms)
    private_host = str(IPv4Address(bytes([10, 20, 30, 40])))
    synthetic_key = "sk-" + "abcdefghijklmnop" + "12345678"
    bad_cases = [
        ("acmeinternal auth flow", "blocked_term", "acmeinternal"),
        ("myacmeinternal-service debug", "blocked_term", "acmeinternal"),
        ("gitlab.corp.example api", "blocked_host", "gitlab.corp.example"),
        ("FRONT-1234 bug", "linear_ticket", "FRONT-1234"),
        (f"connect {private_host}", "rfc1918_ip", private_host),
        ("node 100.80.12.5", "tailscale_ip", "100.80.12.5"),
        ("file /home/user/dev/work/proj/foo.ts", "work_local_path", "/home/user/dev/work"),
        ("eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3OCJ9.abcDEF12345678", "jwt_token", "eyJhbGci"),
        (f"Bearer {synthetic_key}", "bearer_or_api_key", synthetic_key[:9]),
    ]
    for query, expected_cat, secret_fragment in bad_cases:
        dec = sanitize_query(query, wctx, pol)
        assert dec.allowed is False, f"Expected block for {query}"
        assert dec.category == expected_cat
        assert dec.reason and secret_fragment not in dec.reason

    # Internal URLs and r.jina.ai hard-disabled in work profile (while jina.ai OSS docs stay allowed)
    assert check_url_privacy("https://r.jina.ai/https://vuejs.org", wctx, pol).allowed is False
    assert check_url_privacy("https://docs.jina.ai/embeddings", wctx, pol).allowed is True
    assert check_url_privacy("https://gitlab.corp.example/common/frontend", wctx, pol).allowed is False
    lan = IPv4Address(bytes([192, 168, 1, 50]))
    assert check_url_privacy(f"http://{lan}:8080/api", wctx, pol).allowed is False
    assert check_url_privacy("https://user:pass@example.com/x", wctx, pol).allowed is False
    assert check_url_privacy("https://vuejs.org/guide/", wctx, pol).allowed is True


def test_malformed_sanitizer_yaml_fails_closed(tmp_path: Path) -> None:
    bad = tmp_path / "bad.yaml"
    bad.write_text("blocked_hosts: [unterminated\n", encoding="utf-8")
    with pytest.raises(SanitizerConfigError):
        load_sanitizer_policy(sanitizer_path=bad)


def test_missing_sanitizer_yaml_falls_back_to_builtin_derived_rules(tmp_path: Path) -> None:
    missing = tmp_path / "nonexistent.yaml"
    pol = load_sanitizer_policy(sanitizer_path=missing)
    assert pol.source == "builtin"
    assert pol.warnings
    wctx = WorkContext(profile="work", repo_id="corp-frontend")
    # Builtin + derived from ~/.config/agents/work-repos.yaml blocks internal host & IPs
    gateway = IPv4Address(bytes([10, 0, 0, 1]))
    assert check_url_privacy(f"http://{gateway}/admin", wctx, pol).allowed is False
    assert check_url_privacy("https://r.jina.ai/https://example.com", wctx, pol).allowed is False


def test_detect_work_context_env_and_paths(monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> None:
    monkeypatch.delenv("SCOUT_WORK_SCOPE", raising=False)
    monkeypatch.delenv("SCOUT_PROFILE", raising=False)
    ctx_personal = detect_work_context("auto", cwd=str(tmp_path))
    assert ctx_personal.profile == "default"

    monkeypatch.setenv("SCOUT_WORK_SCOPE", "corp-frontend")
    ctx_env = detect_work_context("auto", cwd=str(tmp_path))
    assert ctx_env.profile == "work"
    assert ctx_env.repo_id == "corp-frontend"


def test_egress_routing_and_tls_classification(tmp_path: Path) -> None:
    fake_proxy = lambda: "http://127.0.0.1:10090"

    r_ru = choose_egress("https://sbp.nspk.ru/docs", egress="auto", proxy_detector=fake_proxy)
    assert r_ru.mode == "ru_direct" and r_ru.proxy_url is None

    r_tg = choose_egress("https://t.me/s/durov", egress="auto", proxy_detector=fake_proxy)
    assert r_tg.mode == "ru_direct" and r_tg.proxy_url is None

    r_x = choose_egress("https://api.fxtwitter.com/2/thread/123", egress="auto", proxy_detector=fake_proxy)
    assert r_x.mode == "global_proxy" and r_x.proxy_url == "http://127.0.0.1:10090"

    r_exa = choose_egress("https://api.exa.ai/search", egress="auto", proxy_detector=fake_proxy)
    assert r_exa.mode == "global_proxy"

    # RU CA bundle ONLY activates for allowlisted .ru gov/bank domains
    dummy_ca = tmp_path / "mincifry.pem"
    dummy_ca.write_text("dummy", encoding="utf-8")
    assert is_ru_ca_allowlisted("sbp.nspk.ru") is True
    assert is_ru_ca_allowlisted("developer.tbank.ru") is True
    assert is_ru_ca_allowlisted("example.com") is False
    assert resolve_ru_ca_bundle("sbp.nspk.ru", configured_ca=str(dummy_ca)) == str(dummy_ca)
    assert resolve_ru_ca_bundle("example.com", configured_ca=str(dummy_ca)) is None

    # TLS error classification
    ca_kind, _ = classify_tls_error(ssl.SSLCertVerificationError(1, "certificate verify failed"))
    assert ca_kind == "tls_ca_verify_error"

    hs_kind, _ = classify_tls_error(ssl.SSLError("WRONG_VERSION_NUMBER handshake failure"))
    assert hs_kind == "tls_handshake_error"
