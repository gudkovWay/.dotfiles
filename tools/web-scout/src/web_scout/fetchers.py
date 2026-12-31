"""URL fetch ladder: X/Twitter, GitHub, Telegram, RU marketplaces, PDF, HTML/trafilatura, Exa fallback, Chromium --js."""

from __future__ import annotations

import base64
import html
import json
import re
import shutil
import subprocess
import tempfile
import time
from html.parser import HTMLParser
from pathlib import Path
from typing import Any
from urllib.parse import urlsplit

import httpx

from web_scout.bundles import append_bundle_record
from web_scout.config import ScoutConfig, load_config
from web_scout.egress import classify_tls_error, request_with_fallback
from web_scout.exa import ExaNotConfiguredError, run_exa_contents, run_exa_search
from web_scout.models import ScoutResult, canonicalize_url, utc_now_iso
from web_scout.privacy import WorkContext, enforce_url
from web_scout.secrets import sanitized_subprocess_env
from web_scout.store import BudgetError, BudgetLedger, CacheStore, MetricsStore

GUARDED_RUN_PATH = Path.home() / ".config" / "worktrunk" / "projects" / "guarded-run"

RU_MARKETPLACE_HOSTS = {
    "ozon.ru",
    "wildberries.ru",
    "avito.ru",
    "dns-shop.ru",
    "market.yandex.ru",
    "mvideo.ru",
}

X_STATUS_RE = re.compile(
    r"^/(?:i/web|(?P<user>[A-Za-z0-9_]+))/status(?:es)?/(?P<id>\d+)",
    re.IGNORECASE,
)

GITHUB_BLOB_RE = re.compile(r"^/(?P<owner>[^/]+)/(?P<repo>[^/]+)/blob/(?P<ref>[^/]+)/(?P<path>.+)$")
GITHUB_ISSUE_RE = re.compile(r"^/(?P<owner>[^/]+)/(?P<repo>[^/]+)/(?P<kind>issues|pull)/(?P<num>\d+)$")
GITHUB_RELEASE_RE = re.compile(r"^/(?P<owner>[^/]+)/(?P<repo>[^/]+)/releases/tag/(?P<tag>[^/]+)$")
GITHUB_REPO_RE = re.compile(r"^/(?P<owner>[^/]+)/(?P<repo>[^/]+)/?$")

WAF_BODY_MARKERS = (
    "cf-browser-verification",
    "cf-challenge",
    "challenge-platform",
    "just a moment...",
    "attention required! | cloudflare",
    "verify you are human",
    "g-recaptcha",
    "h-captcha",
    "turnstile",
    "ddos-guard",
    "access denied |",
    "enable javascript and cookies to continue",
    "perimeterx",
    "px-captcha",
    "datadome",
)


class _SimpleHTMLTextExtractor(HTMLParser):
    def __init__(self) -> None:
        super().__init__()
        self._skip = 0
        self.title = ""
        self._in_title = False
        self.parts: list[str] = []

    def handle_starttag(self, tag: str, attrs: list[tuple[str, str | None]]) -> None:
        t = tag.lower()
        if t in ("script", "style", "noscript", "svg"):
            self._skip += 1
        elif t == "title":
            self._in_title = True
        elif t in ("p", "div", "br", "li", "h1", "h2", "h3", "h4", "tr", "article", "section"):
            self.parts.append("\n")

    def handle_endtag(self, tag: str) -> None:
        t = tag.lower()
        if t in ("script", "style", "noscript", "svg") and self._skip > 0:
            self._skip -= 1
        elif t == "title":
            self._in_title = False

    def handle_data(self, data: str) -> None:
        if self._skip > 0:
            return
        text = data.strip()
        if not text:
            return
        if self._in_title and not self.title:
            self.title = text
        self.parts.append(text + " ")

    def text(self) -> str:
        raw = "".join(self.parts)
        lines = [" ".join(ln.split()) for ln in raw.splitlines()]
        return "\n".join(ln for ln in lines if ln)


def _host_matches(host: str, targets: set[str]) -> bool:
    h = host.lower().strip(".")
    return any(h == t or h.endswith("." + t) for t in targets)


def detect_waf_or_captcha(status_code: int, headers: dict[str, str] | Any, body: str) -> str | None:
    """Detect CAPTCHA/Cloudflare/WAF/403 gates fail-closed (zero bypass!)."""
    hdrs = {k.lower(): str(v).lower() for k, v in dict(headers).items()}
    if hdrs.get("cf-mitigated") == "challenge":
        return "cloudflare_challenge"
    if "x-datadome" in hdrs and status_code in (401, 403, 429):
        return "datadome_challenge"

    low_body = (body or "")[:12000].lower()
    for marker in WAF_BODY_MARKERS:
        if marker in low_body:
            if status_code in (401, 403, 429, 503) or "captcha" in marker or "challenge" in marker or "just a moment" in marker:
                return f"waf_or_captcha ({marker})"

    if status_code in (401, 403):
        return f"http_{status_code}_blocked"
    return None


def _parse_x_url(url: str) -> tuple[str | None, str | None]:
    parts = urlsplit(url)
    host = (parts.hostname or "").lower()
    if host not in {"x.com", "www.x.com", "twitter.com", "www.twitter.com", "mobile.twitter.com"}:
        return None, None
    m = X_STATUS_RE.match(parts.path)
    if not m:
        return None, None
    return m.group("user") or "i", m.group("id")


def _extract_fxtwitter_tweet(tweet: dict[str, Any]) -> dict[str, Any]:
    author = tweet.get("author") or {}
    handle = author.get("screen_name") or tweet.get("author_screen_name") or ""
    name = author.get("name") or ""
    created = tweet.get("created_at") or ""
    text = tweet.get("text") or ""

    # X Article support (FxTwitter returns `article` with title/content blocks)
    article = tweet.get("article")
    article_text = ""
    if isinstance(article, dict):
        a_title = article.get("title") or ""
        blocks = []
        content_obj = article.get("content")
        if isinstance(content_obj, dict) and isinstance(content_obj.get("blocks"), list):
            for blk in content_obj["blocks"]:
                if isinstance(blk, dict) and blk.get("text"):
                    blocks.append(str(blk["text"]).strip())
        elif isinstance(article.get("preview_text"), str):
            blocks.append(article["preview_text"])
        if a_title or blocks:
            article_text = "\n\n".join(([f"# {a_title}"] if a_title else []) + blocks)

    media_urls: list[str] = []
    media = tweet.get("media") or {}
    if isinstance(media, dict):
        for bucket in ("all", "photos", "videos"):
            items = media.get(bucket) or []
            if isinstance(items, list):
                for item in items:
                    if isinstance(item, dict) and item.get("url"):
                        if item["url"] not in media_urls:
                            media_urls.append(str(item["url"]))

    linked_urls: list[str] = []
    raw_text = tweet.get("raw_text") or {}
    if isinstance(raw_text, dict):
        for facet in raw_text.get("facets") or []:
            if isinstance(facet, dict) and facet.get("type") == "url":
                u = facet.get("replacement") or facet.get("original")
                if u and u not in linked_urls:
                    linked_urls.append(str(u))
    for found in re.findall(r"https?://[^\s)\]>\"']+", text + "\n" + article_text):
        if found not in linked_urls and "t.co/" not in found:
            linked_urls.append(found)

    quote = tweet.get("quote")
    quote_info = _extract_fxtwitter_tweet(quote) if isinstance(quote, dict) else None

    return {
        "id": str(tweet.get("id") or ""),
        "author": f"{name} (@{handle})" if handle else name,
        "handle": handle,
        "created_at": created,
        "url": tweet.get("url") or "",
        "text": text,
        "article_text": article_text,
        "media_urls": media_urls,
        "linked_urls": linked_urls,
        "quote": quote_info,
    }


def _format_x_payload(tweets: list[dict[str, Any]], canonical_url: str) -> tuple[str, list[dict[str, Any]], dict[str, Any]]:
    lines: list[str] = []
    citations: list[dict[str, Any]] = [{"url": canonical_url, "title": "X post/thread"}]
    all_linked: list[str] = []
    all_media: list[str] = []

    for idx, tw in enumerate(tweets, 1):
        prefix = f"[{idx}/{len(tweets)}] " if len(tweets) > 1 else ""
        lines.append(f"{prefix}{tw['author']} — {tw['created_at']}")
        if tw["text"]:
            lines.append(tw["text"])
        if tw["article_text"]:
            lines.append("\n--- X Article ---")
            lines.append(tw["article_text"])
        if tw["quote"]:
            q = tw["quote"]
            lines.append(f"\n> Quoted {q['author']} ({q['created_at']}):")
            if q["text"]:
                lines.append(f"> {q['text']}")
            if q["article_text"]:
                lines.append(f"> {q['article_text'][:1500]}")
        for u in tw["linked_urls"]:
            if u not in all_linked:
                all_linked.append(u)
                citations.append({"url": u, "title": "Linked URL from X post"})
        for m in tw["media_urls"]:
            if m not in all_media:
                all_media.append(m)
        lines.append("")

    if all_linked:
        lines.append("Linked URLs:")
        for u in all_linked:
            lines.append(f"  - {u}")
    if all_media:
        lines.append("Direct Media URLs:")
        for m in all_media:
            lines.append(f"  - {m}")

    meta = {
        "tweet_count": len(tweets),
        "linked_urls": all_linked,
        "media_urls": all_media,
    }
    return "\n".join(lines).strip(), citations, meta


def _fetch_x(
    url: str,
    *,
    egress: str,
    verify: bool,
    ctx: WorkContext,
    cfg: ScoutConfig,
    cache: CacheStore,
    ledger: BudgetLedger | None,
) -> ScoutResult:
    user, status_id = _parse_x_url(url)
    canon = canonicalize_url(url)
    warnings: list[str] = []

    # Step 1: api.fxtwitter.com/2/thread/:id
    fx_url = f"https://api.fxtwitter.com/2/thread/{status_id}"
    tweets: list[dict[str, Any]] = []
    source = "fxtwitter"
    completeness = "unavailable"
    egress_used = egress

    try:
        resp, route = request_with_fallback("GET", fx_url, egress=egress, timeout=20.0)
        egress_used = route.mode
        if resp.status_code == 200:
            data = resp.json()
            thread_items = data.get("thread")
            if isinstance(thread_items, list) and thread_items:
                tweets = [_extract_fxtwitter_tweet(t) for t in thread_items if isinstance(t, dict)]
            elif isinstance(data.get("tweet"), dict):
                tweets = [_extract_fxtwitter_tweet(data["tweet"])]
            if tweets:
                status_obj = data.get("status")
                completeness = "partial" if status_obj == "incomplete" else "complete"
    except Exception as exc:
        warnings.append(f"FxTwitter thread endpoint failed ({type(exc).__name__}); trying VxTwitter fallback.")

    # Step 2: Fallback api.vxtwitter.com
    if not tweets:
        vx_url = f"https://api.vxtwitter.com/{user or 'i'}/status/{status_id}"
        try:
            resp, route = request_with_fallback("GET", vx_url, egress=egress, timeout=20.0)
            egress_used = route.mode
            if resp.status_code == 200:
                d = resp.json()
                tw = {
                    "id": str(d.get("tweetID") or status_id),
                    "author": f"{d.get('user_name', '')} (@{d.get('user_screen_name', user or '')})",
                    "handle": d.get("user_screen_name") or user or "",
                    "created_at": d.get("date") or "",
                    "url": d.get("tweetURL") or canon,
                    "text": d.get("text") or "",
                    "article_text": "",
                    "media_urls": list(d.get("mediaURLs") or []),
                    "linked_urls": re.findall(r"https?://[^\s)\]>\"']+", d.get("text") or ""),
                    "quote": None,
                }
                tweets = [tw]
                source = "vxtwitter"
                completeness = "partial" if not tw["text"] else "complete"
        except Exception as exc:
            warnings.append(f"VxTwitter fallback failed ({type(exc).__name__}).")

    if not tweets:
        return ScoutResult(
            source="fxtwitter",
            canonical_url=canon,
            content="",
            citations=[{"url": canon, "title": "X post"}],
            completeness="unavailable",
            status="unavailable",
            profile=ctx.profile,
            egress=egress_used,
            warnings=warnings or ["Unable to retrieve tweet via FxTwitter or VxTwitter."],
        )

    content_text, citations, meta = _format_x_payload(tweets, canon)
    cost_usd = 0.0

    # Step 3 (--verify): Exa auto semantic claim triangulation excluding x.com/twitter.com
    if verify:
        claim_seed = (tweets[0].get("article_text") or tweets[0].get("text") or "").strip()
        claim_query = " ".join(claim_seed.split())[:240]
        if claim_query:
            try:
                v_res = run_exa_search(
                    claim_query,
                    mode="auto",
                    exclude_domains=["x.com", "twitter.com"],
                    num_results=5,
                    highlights_chars=500,
                    egress=egress,
                    ctx=ctx,
                    config=cfg,
                    cache=cache,
                    ledger=ledger,
                )
                cost_usd += v_res.cost_usd
                content_text += "\n\n## Primary Source Verification (Exa auto, excl. X)\n" + v_res.content
                citations.extend(v_res.citations)
                meta["verification"] = {
                    "query": claim_query,
                    "source": v_res.source,
                    "cost_usd": v_res.cost_usd,
                    "cache_hit": v_res.cache_hit,
                }
            except (ExaNotConfiguredError, BudgetError, Exception) as exc:
                warnings.append(f"--verify skipped/failed: {exc}")

    return ScoutResult(
        source=source,
        canonical_url=canon,
        fetched_at=utc_now_iso(),
        content=content_text,
        citations=citations,
        completeness=completeness,
        cost_usd=cost_usd,
        profile=ctx.profile,
        egress=egress_used,
        warnings=warnings,
        meta=meta,
    )


def _run_gh_api(endpoint: str) -> tuple[int, str, str]:
    gh = shutil.which("gh")
    if not gh:
        return 127, "", "gh CLI not found"
    proc = subprocess.run(
        [gh, "api", endpoint],
        capture_output=True,
        text=True,
        timeout=25,
        env=sanitized_subprocess_env(),
    )
    return proc.returncode, proc.stdout, proc.stderr


def _fetch_github(url: str, ctx: WorkContext) -> ScoutResult | None:
    parts = urlsplit(url)
    host = (parts.hostname or "").lower()
    if host not in {"github.com", "www.github.com"}:
        return None

    path = parts.path.rstrip("/")
    canon = canonicalize_url(url)

    m_blob = GITHUB_BLOB_RE.match(path)
    if m_blob:
        owner, repo, ref, file_path = m_blob.group("owner", "repo", "ref", "path")
        rc, out, err = _run_gh_api(f"repos/{owner}/{repo}/contents/{file_path}?ref={ref}")
        if rc == 0:
            data = json.loads(out)
            if isinstance(data, dict) and data.get("encoding") == "base64" and data.get("content"):
                decoded = base64.b64decode(data["content"]).decode("utf-8", errors="replace")
                return ScoutResult(
                    source="github_api",
                    canonical_url=canon,
                    content=decoded,
                    citations=[{"url": data.get("html_url") or canon, "title": f"{owner}/{repo}:{file_path}"}],
                    completeness="complete",
                    profile=ctx.profile,
                    meta={"sha": data.get("sha"), "size": data.get("size"), "path": file_path, "ref": ref},
                )
        return ScoutResult(
            source="github_api",
            canonical_url=canon,
            content="",
            completeness="unavailable",
            profile=ctx.profile,
            warnings=[f"gh api blob fetch failed: {err.strip()[:240]}"],
        )

    m_issue = GITHUB_ISSUE_RE.match(path)
    if m_issue:
        owner, repo, kind, num = m_issue.group("owner", "repo", "kind", "num")
        api_kind = "pulls" if kind == "pull" else "issues"
        rc, out, err = _run_gh_api(f"repos/{owner}/{repo}/{api_kind}/{num}")
        if rc == 0:
            d = json.loads(out)
            lines = [
                f"# {d.get('title', '')} (#{num})",
                f"State: {d.get('state')} | Author: {(d.get('user') or {}).get('login')} | Updated: {d.get('updated_at')}",
                "",
                d.get("body") or "(no description)",
            ]
            # Pull top 10 comments
            c_rc, c_out, _ = _run_gh_api(f"repos/{owner}/{repo}/issues/{num}/comments?per_page=10")
            if c_rc == 0:
                comments = json.loads(c_out)
                if isinstance(comments, list) and comments:
                    lines.append("\n## Comments")
                    for cm in comments:
                        who = (cm.get("user") or {}).get("login")
                        lines.append(f"\n### @{who} ({cm.get('created_at')})")
                        lines.append(cm.get("body") or "")
            return ScoutResult(
                source="github_api",
                canonical_url=canon,
                content="\n".join(lines).strip(),
                citations=[{"url": d.get("html_url") or canon, "title": d.get("title") or canon}],
                completeness="complete",
                profile=ctx.profile,
                meta={"number": int(num), "state": d.get("state"), "kind": kind},
            )
        return ScoutResult(
            source="github_api",
            canonical_url=canon,
            content="",
            completeness="unavailable",
            profile=ctx.profile,
            warnings=[f"gh api {api_kind}/{num} failed: {err.strip()[:240]}"],
        )

    m_rel = GITHUB_RELEASE_RE.match(path)
    if m_rel:
        owner, repo, tag = m_rel.group("owner", "repo", "tag")
        rc, out, err = _run_gh_api(f"repos/{owner}/{repo}/releases/tags/{tag}")
        if rc == 0:
            d = json.loads(out)
            content = f"# {d.get('name') or tag}\nTag: {d.get('tag_name')} | Published: {d.get('published_at')}\n\n{d.get('body') or ''}"
            return ScoutResult(
                source="github_api",
                canonical_url=canon,
                content=content.strip(),
                citations=[{"url": d.get("html_url") or canon, "title": d.get("name") or tag}],
                completeness="complete",
                profile=ctx.profile,
                meta={"tag": d.get("tag_name"), "published_at": d.get("published_at")},
            )
        return ScoutResult(
            source="github_api",
            canonical_url=canon,
            content="",
            completeness="unavailable",
            profile=ctx.profile,
            warnings=[f"gh api release {tag} failed: {err.strip()[:240]}"],
        )

    m_repo = GITHUB_REPO_RE.match(path)
    if m_repo:
        owner, repo = m_repo.group("owner", "repo")
        rc, out, err = _run_gh_api(f"repos/{owner}/{repo}/readme")
        if rc == 0:
            d = json.loads(out)
            decoded = base64.b64decode(d.get("content") or "").decode("utf-8", errors="replace")
            return ScoutResult(
                source="github_api",
                canonical_url=canon,
                content=decoded,
                citations=[{"url": d.get("html_url") or canon, "title": f"{owner}/{repo} README"}],
                completeness="complete",
                profile=ctx.profile,
                meta={"sha": d.get("sha"), "hint": f"Use `scout repo {owner}/{repo}` for full repo skeleton."},
            )
        return ScoutResult(
            source="github_api",
            canonical_url=canon,
            content="",
            completeness="unavailable",
            profile=ctx.profile,
            warnings=[f"gh api readme failed: {err.strip()[:240]}"],
        )

    return None


def _fetch_telegram(url: str, ctx: WorkContext) -> ScoutResult:
    parts = urlsplit(url)
    segs = [s for s in parts.path.split("/") if s]
    if segs and segs[0] == "s":
        segs = segs[1:]
    if not segs:
        return ScoutResult(
            source="telegram_web",
            canonical_url=canonicalize_url(url),
            completeness="unavailable",
            profile=ctx.profile,
            warnings=["Invalid Telegram URL."],
        )
    channel = segs[0]
    post_id = segs[1] if len(segs) > 1 and segs[1].isdigit() else None
    target_url = f"https://t.me/s/{channel}/{post_id}" if post_id else f"https://t.me/s/{channel}"

    resp, route = request_with_fallback("GET", target_url, egress="ru_direct", timeout=20.0)
    if resp.status_code >= 400:
        return ScoutResult(
            source="telegram_web",
            canonical_url=target_url,
            completeness="unavailable",
            status=f"http_{resp.status_code}",
            profile=ctx.profile,
            egress=route.mode,
        )

    body = resp.text
    msg_blocks = re.findall(
        r'<div class="tgme_widget_message_text[^"]*"[^>]*>(.*?)</div>',
        body,
        flags=re.DOTALL | re.IGNORECASE,
    )
    cleaned_msgs: list[str] = []
    for raw_blk in msg_blocks:
        txt = re.sub(r"<br\s*/?>", "\n", raw_blk, flags=re.IGNORECASE)
        txt = re.sub(r"<[^>]+>", "", txt)
        txt = html.unescape(txt).strip()
        if txt:
            cleaned_msgs.append(txt)

    if post_id and cleaned_msgs:
        # Target post is typically the last matching block or highlighted post
        content = cleaned_msgs[-1]
    else:
        content = "\n\n---\n\n".join(cleaned_msgs[-10:])

    return ScoutResult(
        source="telegram_web",
        canonical_url=target_url,
        content=content,
        citations=[{"url": target_url, "title": f"Telegram @{channel}"}],
        completeness="complete" if content else "unavailable",
        profile=ctx.profile,
        egress=route.mode,
        meta={"channel": channel, "post_id": post_id, "messages_extracted": len(cleaned_msgs)},
    )


def _extract_pdf_bytes(pdf_bytes: bytes) -> str:
    pdftotext = shutil.which("pdftotext")
    if not pdftotext:
        raise RuntimeError("pdftotext binary not found")
    with tempfile.TemporaryDirectory(prefix="scout_pdf_") as tmp:
        pdf_path = Path(tmp) / "doc.pdf"
        pdf_path.write_bytes(pdf_bytes)
        proc = subprocess.run(
            [pdftotext, "-layout", str(pdf_path), "-"],
            capture_output=True,
            text=True,
            timeout=30,
            env=sanitized_subprocess_env(),
        )
        if proc.returncode != 0:
            raise RuntimeError(proc.stderr.strip() or f"pdftotext exited {proc.returncode}")
        return proc.stdout.strip()


def _extract_html_trafilatura(raw_html: str, url: str) -> str:
    traf = shutil.which("trafilatura")
    if traf:
        try:
            proc = subprocess.run(
                [traf, "--URL", url],
                input=raw_html,
                capture_output=True,
                text=True,
                timeout=20,
                env=sanitized_subprocess_env(),
            )
            if proc.returncode == 0 and proc.stdout.strip():
                return proc.stdout.strip()
        except Exception:
            pass
    parser = _SimpleHTMLTextExtractor()
    parser.feed(raw_html)
    return parser.text()


def _fetch_chromium_js(url: str) -> str:
    chromium = shutil.which("chromium") or shutil.which("chromium-browser") or shutil.which("google-chrome")
    if not chromium:
        raise RuntimeError("No chromium binary found for --js rendering")
    cmd = [
        chromium,
        "--headless=new",
        "--disable-gpu",
        "--no-sandbox",
        "--virtual-time-budget=8000",
        "--dump-dom",
        url,
    ]
    if GUARDED_RUN_PATH.exists():
        cmd = [str(GUARDED_RUN_PATH), "--need", "2G", "--tasks", "512", "--wait", "60", "--", *cmd]
    proc = subprocess.run(
        cmd,
        capture_output=True,
        text=True,
        timeout=70,
        env=sanitized_subprocess_env(),
    )
    if proc.returncode != 0 or not proc.stdout.strip():
        raise RuntimeError(proc.stderr.strip()[:300] or f"chromium exited {proc.returncode}")
    return _extract_html_trafilatura(proc.stdout, url)


def run_fetch(
    url: str | None = None,
    *,
    cursor: str | None = None,
    max_chars: int = 12000,
    egress: str = "auto",
    js: bool = False,
    verify: bool = False,
    ctx: WorkContext,
    bundle_id: str | None = None,
    config: ScoutConfig | None = None,
    cache: CacheStore | None = None,
    ledger: BudgetLedger | None = None,
    metrics: MetricsStore | None = None,
) -> ScoutResult:
    """Execute the full fetch ladder or read a local SQLite cursor at 0ms/$0."""
    t0 = time.monotonic()
    cfg = config or load_config()
    store = cache or CacheStore.for_profile(is_work=ctx.is_work, repo_id=ctx.repo_id)
    metrics_store = metrics or MetricsStore()

    if cursor:
        res = store.read_cursor(cursor, max_chars=max_chars, profile=ctx.profile)
        res.bundle_id = bundle_id
        metrics_store.record(
            command="fetch",
            engine="cursor_cache",
            profile=ctx.profile,
            cache_hit=True,
            status="ok",
            cost_usd=0.0,
            latency_ms=int((time.monotonic() - t0) * 1000),
        )
        return res

    if not url:
        raise ValueError("URL is required unless --cursor is specified.")

    canon = canonicalize_url(url)
    enforce_url(canon, ctx)

    parts = urlsplit(canon)
    host = (parts.hostname or "").lower()

    # RU Marketplaces -> structured delegation to ru-market CLI
    if _host_matches(host, RU_MARKETPLACE_HOSTS):
        ru_bin = shutil.which("ru-market") or "ru-market"
        res = ScoutResult(
            source="ru_market",
            canonical_url=canon,
            content=(
                f"RU marketplace detected ({host}). Delegate to local `ru-market` CLI for anti-bot-safe "
                f"tri-currency price/stock lookup instead of scraping directly.\n"
                f"Suggested command: {ru_bin} search \"<product name>\""
            ),
            citations=[{"url": canon, "title": f"RU marketplace ({host})"}],
            completeness="delegated",
            status="delegated",
            profile=ctx.profile,
            bundle_id=bundle_id,
            meta={"delegate_cli": ru_bin, "host": host},
        )
        if bundle_id:
            append_bundle_record(bundle_id, res, url=url, is_work=ctx.is_work)
        metrics_store.record(
            command="fetch",
            engine="ru_market_delegate",
            profile=ctx.profile,
            cache_hit=False,
            status="delegated",
            cost_usd=0.0,
            latency_ms=int((time.monotonic() - t0) * 1000),
        )
        return res

    cache_key = store.make_key(
        "fetch",
        {"url": canon, "egress": egress, "js": js, "verify": verify},
    )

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
            status=cached["status"],
            profile=ctx.profile,
            bundle_id=bundle_id,
            meta=cached["meta"],
            structured=cached["structured"],
        )
        res = store.paginate_and_cache(cache_key, res, max_chars=max_chars, store_in_cache=False)
        if bundle_id:
            append_bundle_record(bundle_id, res, url=url, cache_key=cache_key, is_work=ctx.is_work)
        metrics_store.record(
            command="fetch",
            engine=cached["source"],
            profile=ctx.profile,
            cache_hit=True,
            status="ok",
            cost_usd=0.0,
            latency_ms=int((time.monotonic() - t0) * 1000),
        )
        return res

    with store.single_flight(cache_key) as acquired:
        if not acquired:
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
                    status=cached["status"],
                    profile=ctx.profile,
                    bundle_id=bundle_id,
                    meta=cached["meta"],
                    structured=cached["structured"],
                )
                return store.paginate_and_cache(cache_key, res, max_chars=max_chars, store_in_cache=False)

        result: ScoutResult | None = None

        # Route 1: X / Twitter
        _, status_id = _parse_x_url(canon)
        if status_id:
            result = _fetch_x(canon, egress=egress, verify=verify, ctx=ctx, cfg=cfg, cache=store, ledger=ledger)

        # Route 2: GitHub via gh api
        if result is None and host in {"github.com", "www.github.com"}:
            result = _fetch_github(canon, ctx)

        # Route 3: Telegram t.me
        if result is None and host in {"t.me", "telegram.me"}:
            result = _fetch_telegram(canon, ctx)

        # Route 4: PDF or Static HTML -> trafilatura -> (non-work Exa /contents) -> --js Chromium
        if result is None:
            is_pdf_url = parts.path.lower().endswith(".pdf")
            warnings: list[str] = []

            if js:
                try:
                    rendered = _fetch_chromium_js(canon)
                    result = ScoutResult(
                        source="chromium_js",
                        canonical_url=canon,
                        content=rendered,
                        citations=[{"url": canon, "title": host}],
                        completeness="complete" if rendered else "unavailable",
                        profile=ctx.profile,
                        egress=egress,
                    )
                except Exception as exc:
                    warnings.append(f"Chromium --js render failed: {exc}")

            if result is None:
                try:
                    resp, route = request_with_fallback(
                        "GET",
                        canon,
                        egress=egress,
                        configured_ca=cfg.ru_ca_bundle,
                        timeout=25.0,
                    )
                except httpx.HTTPError as exc:
                    err_kind, err_msg = classify_tls_error(exc)
                    result = ScoutResult(
                        source="http",
                        canonical_url=canon,
                        content="",
                        citations=[{"url": canon, "title": host}],
                        completeness="unavailable",
                        status=err_kind,
                        profile=ctx.profile,
                        egress=egress,
                        warnings=warnings + [err_msg],
                    )
                else:
                    ctype = (resp.headers.get("content-type") or "").lower()
                    if is_pdf_url or "application/pdf" in ctype:
                        if resp.status_code == 200 and resp.content:
                            try:
                                pdf_txt = _extract_pdf_bytes(resp.content)
                                result = ScoutResult(
                                    source="pdftotext",
                                    canonical_url=canon,
                                    content=pdf_txt,
                                    citations=[{"url": canon, "title": Path(parts.path).name or "PDF"}],
                                    completeness="complete" if pdf_txt else "partial",
                                    profile=ctx.profile,
                                    egress=route.mode,
                                    warnings=warnings,
                                )
                            except Exception as exc:
                                warnings.append(f"pdftotext failed: {exc}")
                        if result is None and not ctx.is_work:
                            try:
                                result = run_exa_contents(
                                    [canon],
                                    max_chars=max_chars,
                                    egress=egress,
                                    ctx=ctx,
                                    config=cfg,
                                    cache=store,
                                    ledger=ledger,
                                )
                                result.warnings = warnings + result.warnings
                            except (ExaNotConfiguredError, BudgetError, Exception) as exc:
                                warnings.append(f"Exa PDF fallback unavailable: {exc}")
                        if result is None:
                            result = ScoutResult(
                                source="pdftotext",
                                canonical_url=canon,
                                content="",
                                citations=[{"url": canon, "title": "PDF"}],
                                completeness="unavailable",
                                status=f"http_{resp.status_code}",
                                profile=ctx.profile,
                                egress=route.mode,
                                warnings=warnings,
                            )
                    else:
                        body = resp.text or ""
                        gate_reason = detect_waf_or_captcha(resp.status_code, resp.headers, body)
                        if gate_reason is not None:
                            result = ScoutResult(
                                source="http",
                                canonical_url=canon,
                                content="",
                                citations=[{"url": canon, "title": host}],
                                completeness="gated",
                                status="gated",
                                profile=ctx.profile,
                                egress=route.mode,
                                warnings=warnings + [f"Fail-closed: target gated by {gate_reason}; zero CAPTCHA bypass."],
                                meta={"http_status": resp.status_code, "gate_reason": gate_reason},
                            )
                        elif resp.status_code >= 400:
                            result = ScoutResult(
                                source="http",
                                canonical_url=canon,
                                content="",
                                citations=[{"url": canon, "title": host}],
                                completeness="unavailable",
                                status=f"http_{resp.status_code}",
                                profile=ctx.profile,
                                egress=route.mode,
                                warnings=warnings + [f"HTTP {resp.status_code}"],
                            )
                        else:
                            extracted = _extract_html_trafilatura(body, canon)
                            if len(extracted) < 600 and not ctx.is_work:
                                # Thin SPA page: try Exa /contents fallback first before giving up
                                try:
                                    exa_res = run_exa_contents(
                                        [canon],
                                        max_chars=max_chars,
                                        egress=egress,
                                        ctx=ctx,
                                        config=cfg,
                                        cache=store,
                                        ledger=ledger,
                                    )
                                    if len(exa_res.content) > len(extracted):
                                        exa_res.warnings = warnings + exa_res.warnings
                                        result = exa_res
                                except (ExaNotConfiguredError, BudgetError, Exception) as exc:
                                    warnings.append(f"Thin HTML (<600 chars); Exa /contents fallback skipped: {exc}")
                            if result is None:
                                result = ScoutResult(
                                    source="trafilatura",
                                    canonical_url=canon,
                                    content=extracted,
                                    citations=[{"url": canon, "title": host}],
                                    completeness="complete" if len(extracted) >= 200 else ("partial" if extracted else "unavailable"),
                                    profile=ctx.profile,
                                    egress=route.mode,
                                    warnings=warnings,
                                    meta={"http_status": resp.status_code, "raw_chars": len(extracted)},
                                )

        assert result is not None
        result.bundle_id = bundle_id
        should_cache = result.completeness in ("complete", "partial")
        result = store.paginate_and_cache(
            cache_key,
            result,
            max_chars=max_chars,
            ttl_seconds=cfg.cache_ttl_seconds,
            store_in_cache=should_cache,
        )
        if bundle_id:
            append_bundle_record(bundle_id, result, url=url, cache_key=cache_key, is_work=ctx.is_work)
        metrics_store.record(
            command="fetch",
            engine=result.source,
            profile=ctx.profile,
            cache_hit=False,
            status=result.status or result.completeness,
            cost_usd=result.cost_usd,
            latency_ms=int((time.monotonic() - t0) * 1000),
        )
        return result
