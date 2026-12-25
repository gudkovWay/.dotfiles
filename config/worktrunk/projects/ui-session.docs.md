# `ui-session` (`wt ui`)

Finite loopback dev server + owned headless Chromium CDP supervisor running inside `guarded-run`.

- **Script**: `config/worktrunk/projects/ui-session` (installed at `~/.config/worktrunk/projects/ui-session`)
- **Worktrunk alias**: `wt ui -- ...`
- **Config source**: `${WORKTRUNK_PROJECTS_CONFIG:-~/.config/worktrunk/projects.local.json}`

## Purpose & Invariants

- Runs both the dev server and headless Chromium (`--headless=new`) inside a single cgroup-capped `guarded-run` scope with isolated `HOME`, `XDG_*` roots, and private `dbus-run-session`.
- Enforces browser theme via `--theme dark|light` (default: `dark`) using Chromium flags (`--force-dark-mode` / `--blink-settings=preferredColorScheme=0` for `dark`; `--disable-features=WebContentsForceDark` / `preferredColorScheme=1` for `light`) **and** CDP `Emulation.setEmulatedMedia` (`prefers-color-scheme`).
- In `--capture` mode, writes `entry.png`, `entry-dom.html`, and a strictly functional structural probe `entry-probe.json` (no brittle decorative CSS/typography checks) under `<worktree>/.superpowers/assets/wt-ui-*/`.

## CLI Contract

| Flag | Type / Values | Default | Description |
| --- | --- | --- | --- |
| `--app` | string (required) | — | Configured application name from `projects.local.json` |
| `--theme` | `dark` \| `light` | `dark` | Enforced browser color scheme (Chromium flags + CDP `Emulation.setEmulatedMedia`) |
| `--port` | int (`1..65535`) | `3000` | Preferred loopback port |
| `--seconds` | int (`30..540`) | `480` | Finite session lifetime |
| `--capture` | flag | off | Capture `entry.png`, `entry-dom.html`, and `entry-probe.json` via CDP, then exit |
| `--strict-probe` | flag | off | With `--capture`, exit `3` if any functional probe check fails |
| `--dry-run` | flag | off | Print repo/app/theme/auth metadata and `guarded-run --dry-run` plan without launching |

## `entry-probe.json` Schema (Functional Assertions Only)

- `schema_version`: `1`
- `url`: captured URL
- `theme_requested`: `"dark"` or `"light"`
- `computed_color_scheme`: resolved `"dark"`, `"light"`, or `"unknown"`
- `media_prefers_color_scheme`: `matchMedia('(prefers-color-scheme: ...)')` result
- `document_color_scheme`: `getComputedStyle(document.documentElement).colorScheme`
- `horizontal_overflow_px`: `max(0, round(scrollWidth - innerWidth))`
- `console_errors` / `console_error_count`: `Runtime.consoleAPICalled(error)`, `Runtime.exceptionThrown`, `Log.entryAdded(error)`
- `failed_requests` / `failed_request_count`: `Network.responseReceived` (`status >= 400`) and non-aborted `Network.loadingFailed`
- `checks`: `{theme_matches, no_horizontal_overflow, no_console_errors, no_failed_requests}`
- `failures`: list of failed check names
- `ok`: `true` iff `failures` is empty

Stdout in `--capture` mode prints JSON with `event: "entry-captured"`, `theme`, `artifacts`, `screenshot`, `probe_file`, and compact `probe` summary.

## Exit Codes

| Code | Meaning |
| --- | --- |
| `0` | Success (capture completed or interactive session stopped cleanly) |
| `1` | Operational, readiness, or preflight error (`{"event": "refused", "error": ...}` on stderr) |
| `3` | `--capture --strict-probe` detected functional probe failure(s) (artifacts still written) |
| `130` | Interrupted (`SIGINT` / `SIGTERM`) |

## Examples

```bash
# Default dark-theme capture + entry-probe.json
wt ui -- --app web --capture

# Explicit light-theme capture with strict functional gate
wt ui -- --app web --theme light --capture --strict-probe

# Interactive dark-theme CDP session
wt ui -- --app web --seconds 300

# Dry-run preflight (zero processes launched)
wt ui -- --app web --dry-run
```
