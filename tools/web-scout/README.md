# web-scout (`scout`)

Stateless cross-harness CLI (`~/.local/bin/scout`) for web extraction, GitHub repo inspection, CVE triage, and 2026 Exa `/search` + `/contents` with a shared SQLite WAL cache, atomic micro-USD monthly budget ledger, evidence bundles, auto-egress, and work-repo privacy guards.

## Architecture

- **0 daemons, 0 MCP servers, 0 MB idle RAM** — installed as `~/.local/bin/scout`.
- **Single secret boundary:** reads `~/.secrets/exa_api_key` on demand at request time only; never exports `EXA_API_KEY` to subprocesses or prints key values.
- **Shared SQLite WAL cache (`0600`):**
  - Personal: `~/.cache/scout/cache.sqlite`
  - Work repos (isolated per repo ID): `~/.cache/scout/work/<repo-id>.sqlite`
  - Atomic account-wide budget ledger: `~/.cache/scout/ledger.sqlite` (`BEGIN IMMEDIATE` micro-USD pre-reservation + `costDollars.total` reconciliation + fail-closed on cap exceeded or corrupted ledger)
  - 30-day telemetry (no query strings or URLs): `~/.cache/scout/metrics.sqlite`
- **Local `next_cursor` pagination:** stores full fetched text in SQLite so follow-up chunks read at `0ms` and `$0`.
- **Evidence bundles (`0600`):** `~/.cache/scout/bundles/<id>.jsonl` (and `work/bundles/<id>.jsonl`) for zero-duplicate sharing across `/swarm` and `peer ask`.
- **Auto-egress & TLS:** routes `*.ru` and `t.me/s/` via `ru_direct` (no proxy) and global/RU-blocked hosts via reachable local proxy (`127.0.0.1:10090` / `1089`) with clean direct fallback. Never uses `verify=False`.

## Commands

```sh
scout fetch <url> [--cursor ID] [--max-chars 12000] [--egress auto|ru_direct|global_proxy] [--profile auto|default|work] [--js] [--verify] [--bundle ID] [--json]
scout repo <owner/repo|url> [--landscape] [--bundle ID] [--json]
scout cve <CVE|GHSA|pkg@ver> [--breaking] [--profile auto|default|work] [--json]
scout search "<query>" [--mode lite|auto|deep] [--domains d1,d2] [--exclude d1,d2] [--after YYYY-MM-DD] [--num 8] [--highlights-chars 600] [--objective "..."] [--schema <json-or-file>] [--profile auto|default|work] [--bundle ID] [--json]
scout contents <url...> [--subpages N] [--subpage-target docs,api,changelog,pricing] [--highlights "<q>"] [--schema <json>] [--max-age-hours 24] [--profile auto|default|work] [--bundle ID] [--json]
scout research "<topic>" [--mode auto|deep] [--bundle ID] [--profile auto|default|work] [--json]
scout bundle <list|show> [ID] [--json]
scout budget [--set-cap USD] [--json]
scout doctor [--json]
```

## Development

```sh
uv sync --extra dev
uv run pytest
# Linked to ~/.local/bin/scout via dotfiles install.sh (tools/web-scout/bin/scout)
```
