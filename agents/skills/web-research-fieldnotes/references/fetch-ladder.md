# Source Fetch Ladders (`scout` + Local Fallbacks)

Escalate from cheapest (`$0` local/API) to paid/browser silently without asking the owner. Every `scout` command emits the uniform JSON contract:
`source, canonical_url, fetched_at, content, citations, completeness, truncated, next_cursor, cache_hit, cost_usd`.

## x.com / X Articles / Threads / Media

1. Run `scout fetch <x-url> --json` (`$0`): hits `api.fxtwitter.com/2/thread/:id` with automatic fallback to `api.vxtwitter.com`. Extracts full post or X Article text, handle, display name, date, quotes, linked URLs, and direct media URLs (`video.twimg.com`), returning `completeness: "complete" | "partial" | "unavailable"`.
2. Follow landing pages cited inside the post (including broken/403/JS-SPA promo pages) through `scout fetch <linked-url> --json`.
3. Add `--verify` (`scout fetch <x-url> --verify --json`) to run Exa `auto` claim triangulation (`excludeDomains: ["x.com", "twitter.com"]`) and surface primary repos, papers, benchmarks, or HN/Reddit critique.
4. Record handle, display name, text, and date. Never invent unseen follow-up tweets when `completeness` is `"partial"`.

## GitHub Repositories, Files, Issues & Releases

1. Never guess `raw.githubusercontent.com` URLs (causes 404 churn). Use `scout repo <owner/repo|url> --json` (`$0` via `gh api`): resolves default branch → commit SHA → recursive tree (handling `truncated=true`) → README, manifests, license, and latest releases with canonical `blob/<sha>/...` citations.
2. Add `--landscape` (`scout repo <owner/repo> --landscape --json`) for 1–2 Exa calls discovering competing GitHub repos (`--domains github.com`) and external postmortems/critique outside the project's marketing site.
3. For a single GitHub blob, issue, PR, or release URL, `scout fetch <github-url> --json` delegates directly to `gh api`.

## CVE / GHSA / Package Vulnerability Triage

1. Run `scout cve <CVE|GHSA|pkg@ver> --json` (`$0`): queries `api.osv.dev/v1/vulns/<ID>`, `gh api` GHSA advisories, and npm registry for exact affected/fixed versions.
2. Add `--breaking` (with `--profile work` in work repos) for sanitized Exa migration/breaking-change highlights on official framework docs (`vuejs.org`, `nuxt.com`, `reka-ui.com`, `vite.dev`).

## Telegram (`t.me`)

- `scout fetch <t.me-url> --json` routes `t.me/s/<channel>` over `--egress ru_direct` (no proxy). For local news or outage timelines, `t.me/s/...` carries higher signal than syndicated aggregators.
- `t.me/addstickers/<set>` returns only the `Add Stickers` shell (no sticker list or image URLs). Missing previews mean missing access, not empty text: check a public shortname catalog or ask the owner for screenshots/forwarded stickers.

## Russian Marketplaces & `.ru` Sites

- **RU marketplaces** (`ozon.ru`, `wildberries.ru`, `avito.ru`, `dns-shop.ru`, `market.yandex.ru`, `mvideo.ru`): use the `ru-market` CLI (`ru-market-scout` skill); `scout fetch` returns a structured delegation hint instead of scraping behind anti-bot walls.
- **Non-marketplace `.ru` sites** (docs, banks, gov): pair native Google discovery (`search_web`) with `scout fetch <url> --egress ru_direct --json` for full local Cyrillic extraction. `scout` separates TLS handshake errors from CA verify errors, never uses global `verify=False`, and allows optional Russian CA certs strictly on allowlisted `.ru` gov/bank domains (`sbp.nspk.ru`, `developer.tbank.ru`, `nalog.gov.ru`, `sberbank.ru`).

## Reddit

1. Prefer `old.reddit.com/...` via `scout fetch <url> --json` one URL at a time (never batch a flaky thread).
2. On false-positive "API key or token in URL" extractor errors, retry the single URL with a trailing `/`; if still blocked, triangulate via exact-title search snippets and sibling threads.

## PDFs & Vendor Manuals

- Vendor `.../manual` pages are often empty storefront wrappers; jump directly to the `.pdf` asset URL when present.
- `scout fetch <pdf-url> --json` downloads and extracts locally via `pdftotext` (`$0`), with non-work fallback to Exa `/contents` (native PDF parsing up to 50 pages). Use `pypdf` or `strings` locally only for tiny markers (hotkeys, mode names) if `pdftotext` yields empty output.

## Static HTML, Anchored Docs (`#section`) & Thin `<600ch` JS SPAs

1. `scout fetch <url> --json` runs HTTP + local `trafilatura` (`$0`).
2. If extracted content is a thin `<600ch` JS SPA shell:
   - Non-work profile: automatic fallback to Exa `/contents` (`$0.001`).
   - Still thin or `work` profile needing JS rendering: re-run with `--js`, which launches headless Chromium inside `/home/q/.config/worktrunk/projects/guarded-run --need 2G --tasks 512 --wait 60`.
3. **Anchored docs (`.../docs#section`):** verify the returned chunk actually contains the target anchor block (not a page-wide summary). For long docs, continue reading from local SQLite via `scout fetch <url> --cursor <next_cursor> --json` (`0ms`, `$0`) instead of re-fetching.

## WAF, CAPTCHA & Fail-Closed Gates

- Cloudflare Turnstile, reCAPTCHA, hCaptcha, Altcha, login walls, and hard 403s return `status: "gated"` / `completeness: "gated"`.
- **Never attempt CAPTCHA or anti-bot bypass.** Record the gate as a coverage gap and pivot to independent primary/secondary sources.
- Transient 429/5xx errors get bounded backoff retries; one unreachable URL is a named gap, never a reason to abort the remaining URLs.
