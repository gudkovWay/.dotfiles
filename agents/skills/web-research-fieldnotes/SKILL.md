---
name: web-research-fieldnotes
description: "Use proactively for URL extraction (x.com/X Articles, t.me, Reddit, PDF, JS SPA, docs), GitHub repo inspection (scout repo), CVE/advisory triage (scout cve), Exa semantic/library/alternative discovery (scout search, scout contents --subpages), deep research (scout research, scout bundle), failed/empty fetches, font/image attribution, or vendor pricing/policy/incident/capability-layer claims. Cross-harness protocol for AGY (Neon) and OMP (Astra)."
---

# Web Research & Scout Protocol

Unified routing for `~/.local/bin/scout` (stateless CLI, shared SQLite WAL cache, local micro-USD budget ledger) and field-tested source ladders. `~/.secrets/exa_api_key` is read **only** by `scout` — never inject it into OMP `web/exa` or `process.env`.

## Quick Route (`scout` vs Native)

| Intent | First Move |
| --- | --- |
| Quick facts, broad Google recall, Cyrillic RuNet discovery (`$0`) | Native `search_web` (AGY) / `web_search` (OMP); never for internal work secrets |
| Known URL: `x.com`, `t.me`, Reddit, PDF, docs, thin `<600ch` JS SPA | `scout fetch <url> [--js] [--verify] [--cursor ID] [--bundle ID] --json` |
| GitHub repo skeleton, tree, README, releases (`$0` `gh api`) | `scout repo <owner/repo> [--landscape] [--bundle ID] --json` |
| CVE / GHSA / package vulnerability (`$0` OSV + GHSA + npm) | `scout cve <CVE\|GHSA\|pkg@ver> [--breaking] [--profile work] --json` |
| Semantic library/tool/alternative discovery (Exa) | `scout search "<q>" --mode lite\|auto\|deep [--domains d] [--exclude d] [--after YYYY-MM-DD] --json` |
| 2-step doc harvesting & subpage extraction (Exa `/contents`) | `scout contents <url...> --subpages 8 --subpage-target docs,api,changelog,pricing --json` |
| Multi-source cached synthesis & shared evidence bundles | `scout research "<topic>" --mode auto\|deep --bundle <id> --json` |
| Shared bundles / budget cap / egress & secret health | `scout bundle show\|list [ID] --json` · `scout budget [--set-cap USD] --json` · `scout doctor --json` |

## 7 Hard Rules

1. **403 / 429 / empty extract ≠ no data.** Report «доступ не получен» / `status: "gated"`, never «информации нет».
2. **Never bypass CAPTCHA, WAF, or auth gates.** Treat `completeness: "gated"` as fail-closed; state the gap and pivot to independent sources.
3. **Live retry & silent escalation.** Past failures do not transfer to today; one failed search never ends investigation — switch query, source, or tool silently without asking.
4. **Confidence tiers & layer honesty.** Label every conclusion (`primary` / `strong secondary` / `allegation`); ≥2 independent sources on contested claims; attachment description ≠ OCR; code symbol ≠ visible UI.
5. **Work-repo `--profile work` sanitization.** Inside `work-repos.yaml` / `~/dev/work/*`, allow only sanitized public OSS/CVE/API terms; never send internal URLs/domains/paths/tickets/tokens to `r.jina.ai` or Exa `/contents`; keep work cache & bundles isolated.
6. **Local `next_cursor` pagination.** Never silently truncate long outputs or re-fetch the URL — read follow-up chunks via `scout fetch <url> --cursor <id>` (`0ms`, `$0`).
7. **Shared Neon↔Astra `bundle` IDs.** In `/swarm` and `peer ask`, pass **only** the bundle ID (`scout bundle show <id>`) — never re-search or re-fetch URLs already cached by a peer.

## Reference Playbooks

| When you need… | Read |
| --- | --- |
| Source ladders: `x.com`, `github.com`, CVE, `t.me/s/`, RU markets, Reddit, PDF, `#anchor` docs, JS SPA | `references/fetch-ladder.md` |
| Verified 2026 Exa recipes (`lite`/`auto`/`deep`, Dynamic Highlights, `--subpages`, banned params, 3 billing traps) | `references/exa-playbook.md` |
| 7-step cached Deep Research protocol & Neon↔Astra `/swarm` bundle handoff | `references/deep-research.md` |
| Font specimen matching, art/meme/frame author attribution, sticker/image OCR hygiene | `references/attribution.md` |
| Incident/compromise triage, scam/rug separation, pricing/billing/ToS three-layer audit | `references/claim-triage.md` |
| Separating upstream API / SDK / local integration / skill-vs-tool boundary | `references/capability-layers.md` |

## Response Shape

Global rules (`verdict-first.md`, `multipart-answer.md`) always apply. Additionally:
- Cite canonical URL + fetch date for any time-sensitive service state, price, or policy.
- Show the attribution bridge (`booru alias → Pixiv → X handle`), not a bare assertion.
- End with a practical tail (triage checklist, contacts, or adopt/skip verdict), never drama recap.
