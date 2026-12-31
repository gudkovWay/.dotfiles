"""Auto-egress routing (ru_direct vs local proxy) and TLS classification/CA helper."""

from __future__ import annotations

import os
import socket
import ssl
from dataclasses import dataclass
from pathlib import Path
from typing import Any
from urllib.parse import urlsplit

import httpx

RU_DIRECT_TLDS = (".ru", ".su", ".xn--p1ai")
RU_DIRECT_HOSTS = {
    "t.me",
    "telegram.me",
    "vk.com",
    "habr.com",
    "sbp.nspk.ru",
    "developer.tbank.ru",
    "tbank.ru",
    "nalog.gov.ru",
    "sberbank.ru",
    "gosuslugi.ru",
}

GLOBAL_PROXY_HOSTS = {
    "x.com",
    "twitter.com",
    "api.fxtwitter.com",
    "api.vxtwitter.com",
    "api.exa.ai",
    "openai.com",
    "anthropic.com",
    "claude.ai",
    "reddit.com",
    "old.reddit.com",
    "medium.com",
    "discord.com",
    "youtube.com",
    "youtu.be",
    "instagram.com",
    "facebook.com",
    "linkedin.com",
    "chatgpt.com",
    "huggingface.co",
}

# Strictly allowlisted Russian gov/bank domains eligible for Russian Ministry CA bundle.
# NEVER uses verify=False!
RU_CA_ALLOWLIST_DOMAINS = (
    "sbp.nspk.ru",
    "developer.tbank.ru",
    "tbank.ru",
    "nalog.gov.ru",
    "sberbank.ru",
    "gosuslugi.ru",
)

RU_CA_CANDIDATE_PATHS = (
    "/etc/ca-certificates/trust-source/anchors/russian_trusted_root_ca.crt",
    "/etc/ca-certificates/trust-source/anchors/russian_trusted_root_ca_pem.crt",
    "/etc/ca-certificates/trust-source/anchors/mincifry_root.crt",
    "/etc/ssl/certs/russian_trusted_root_ca.pem",
    "/usr/local/share/ca-certificates/russian_trusted_root_ca.crt",
)

DEFAULT_LOCAL_PROXY_PORTS = (10090, 1089, 11091)
DEFAULT_USER_AGENT = (
    "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 "
    "(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
)


@dataclass(frozen=True)
class EgressRoute:
    mode: str  # "ru_direct" | "global_proxy" | "direct"
    proxy_url: str | None
    ca_bundle: str | None = None
    reason: str = ""


def _host_matches_any(host: str, roots: set[str] | tuple[str, ...]) -> bool:
    h = host.lower().strip(".")
    for root in roots:
        if h == root or h.endswith("." + root):
            return True
    return False


def is_ru_direct_host(host: str) -> bool:
    h = (host or "").lower().strip(".")
    if not h:
        return False
    if h.endswith(RU_DIRECT_TLDS):
        return True
    return _host_matches_any(h, RU_DIRECT_HOSTS)


def is_ru_ca_allowlisted(host: str) -> bool:
    return _host_matches_any(host, RU_CA_ALLOWLIST_DOMAINS)


def resolve_ru_ca_bundle(host: str, configured_ca: str | None = None) -> str | None:
    """Return Russian CA bundle path ONLY for allowlisted .ru gov/bank domains if cert exists."""
    if not is_ru_ca_allowlisted(host):
        return None
    candidates: list[str] = []
    if configured_ca:
        candidates.append(configured_ca)
    env_ca = os.environ.get("SCOUT_RU_CA_BUNDLE")
    if env_ca:
        candidates.append(env_ca)
    candidates.extend(RU_CA_CANDIDATE_PATHS)
    for raw in candidates:
        p = Path(raw).expanduser()
        if p.is_file():
            return str(p)
    return None


def probe_tcp(host: str, port: int, timeout: float = 0.25) -> bool:
    try:
        with socket.create_connection((host, port), timeout=timeout):
            return True
    except OSError:
        return False


def detect_local_proxy() -> str | None:
    """Find an active reachable local HTTP proxy (10090, 1089, env, or 11091)."""
    explicit = (os.environ.get("SCOUT_PROXY") or "").strip()
    if explicit:
        return explicit

    for port in (10090, 1089):
        if probe_tcp("127.0.0.1", port):
            return f"http://127.0.0.1:{port}"

    for env_key in ("HTTPS_PROXY", "https_proxy", "HTTP_PROXY", "http_proxy", "ALL_PROXY", "all_proxy"):
        val = (os.environ.get(env_key) or "").strip()
        if val:
            return val

    # 11091 may require PI_PROXY auth; only use PI_PROXY if set, or unauthenticated 11091 as last resort
    pi_proxy = (os.environ.get("PI_PROXY") or "").strip()
    if pi_proxy and probe_tcp("127.0.0.1", 11091):
        return pi_proxy
    if probe_tcp("127.0.0.1", 11091):
        return "http://127.0.0.1:11091"

    return None


def choose_egress(
    url: str,
    egress: str = "auto",
    *,
    configured_ca: str | None = None,
    proxy_detector=detect_local_proxy,
) -> EgressRoute:
    """Determine egress route and optional allowlisted RU CA bundle for a URL."""
    if egress not in ("auto", "ru_direct", "global_proxy"):
        raise ValueError(f"Unsupported egress mode: {egress!r}")

    parsed = urlsplit(url if "://" in url else f"https://{url}")
    host = (parsed.hostname or "").lower()
    ca_bundle = resolve_ru_ca_bundle(host, configured_ca)

    if egress == "ru_direct":
        return EgressRoute(mode="ru_direct", proxy_url=None, ca_bundle=ca_bundle, reason="explicit_ru_direct")

    if egress == "global_proxy":
        proxy = proxy_detector()
        if proxy:
            return EgressRoute(mode="global_proxy", proxy_url=proxy, ca_bundle=ca_bundle, reason="explicit_global_proxy")
        return EgressRoute(mode="direct", proxy_url=None, ca_bundle=ca_bundle, reason="proxy_unavailable_direct_fallback")

    # auto mode
    if is_ru_direct_host(host):
        return EgressRoute(mode="ru_direct", proxy_url=None, ca_bundle=ca_bundle, reason="auto_ru_direct")

    proxy = proxy_detector()
    if proxy:
        reason = "auto_global_proxy_blocked_host" if _host_matches_any(host, GLOBAL_PROXY_HOSTS) else "auto_global_proxy"
        return EgressRoute(mode="global_proxy", proxy_url=proxy, ca_bundle=ca_bundle, reason=reason)

    return EgressRoute(mode="direct", proxy_url=None, ca_bundle=ca_bundle, reason="auto_direct")


def classify_tls_error(exc: BaseException) -> tuple[str, str]:
    """Distinguish TLS CA verification errors from TLS handshake/protocol errors."""
    chain: list[BaseException] = []
    cur: BaseException | None = exc
    while cur is not None and cur not in chain:
        chain.append(cur)
        cur = cur.__cause__ or cur.__context__

    for err in chain:
        if isinstance(err, ssl.SSLCertVerificationError):
            return "tls_ca_verify_error", f"TLS certificate verification failed: {err}"

    text = " | ".join(str(e) for e in chain)
    low = text.lower()
    if any(
        tok in low
        for tok in (
            "certificate_verify_failed",
            "self-signed certificate",
            "unable to get local issuer",
            "unknown ca",
            "certificate verify failed",
        )
    ):
        return "tls_ca_verify_error", f"TLS certificate verification failed: {exc}"

    if isinstance(exc, ssl.SSLError) or any(isinstance(e, ssl.SSLError) for e in chain) or any(
        tok in low
        for tok in (
            "eproto",
            "handshake",
            "wrong_version_number",
            "unexpected_eof",
            "tlsv1 alert",
            "sslv3 alert",
            "protocol version",
            "cipher",
        )
    ):
        return "tls_handshake_error", f"TLS handshake/protocol error: {exc}"

    return "network_error", str(exc)


def _build_ssl_context(ca_bundle: str | None) -> ssl.SSLContext | bool:
    """Always verify TLS certificates; optionally augment trust store with allowlisted RU CA."""
    if not ca_bundle:
        return True
    ctx = ssl.create_default_context()
    ctx.load_verify_locations(cafile=ca_bundle)
    return ctx


def make_httpx_client(
    route: EgressRoute,
    *,
    timeout: float = 20.0,
    headers: dict[str, str] | None = None,
    follow_redirects: bool = True,
) -> httpx.Client:
    merged_headers = {"User-Agent": DEFAULT_USER_AGENT}
    if headers:
        merged_headers.update(headers)
    verify = _build_ssl_context(route.ca_bundle)
    return httpx.Client(
        proxy=route.proxy_url,
        trust_env=False,  # explicit routing; never let env vars hijack ru_direct
        verify=verify,
        timeout=timeout,
        headers=merged_headers,
        follow_redirects=follow_redirects,
    )


def request_with_fallback(
    method: str,
    url: str,
    *,
    egress: str = "auto",
    configured_ca: str | None = None,
    timeout: float = 20.0,
    headers: dict[str, str] | None = None,
    json_body: Any = None,
    params: dict[str, Any] | None = None,
    follow_redirects: bool = True,
    allow_direct_fallback: bool = True,
) -> tuple[httpx.Response, EgressRoute]:
    """Execute HTTP request over chosen egress route, with clean direct fallback on proxy error."""
    route = choose_egress(url, egress=egress, configured_ca=configured_ca)
    try:
        with make_httpx_client(
            route,
            timeout=timeout,
            headers=headers,
            follow_redirects=follow_redirects,
        ) as client:
            resp = client.request(method, url, json=json_body, params=params)
            if resp.status_code == 407 and route.proxy_url and allow_direct_fallback and egress == "auto":
                raise httpx.ProxyError("Proxy returned 407 Proxy Authentication Required")
            return resp, route
    except (httpx.ProxyError, httpx.ConnectError) as exc:
        if route.proxy_url and allow_direct_fallback and egress != "global_proxy":
            direct_route = EgressRoute(
                mode="direct",
                proxy_url=None,
                ca_bundle=route.ca_bundle,
                reason=f"proxy_fallback_direct ({type(exc).__name__})",
            )
            with make_httpx_client(
                direct_route,
                timeout=timeout,
                headers=headers,
                follow_redirects=follow_redirects,
            ) as client:
                resp = client.request(method, url, json=json_body, params=params)
                return resp, direct_route
        raise
