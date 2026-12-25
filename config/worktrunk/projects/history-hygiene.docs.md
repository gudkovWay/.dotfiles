# `history-hygiene` (`wt squash`)

Branch commit-history auditor and fail-closed atomic squasher with 0-byte tree-diff proof and durable backup refs.

- **Script**: `config/worktrunk/projects/history-hygiene` (installed at `~/.config/worktrunk/projects/history-hygiene`)
- **Worktrunk alias**: `wt squash -- ...`

## Purpose & Safety Invariants (Fail-Closed, Exit `2`)

- Audits commits in `<base>..HEAD` for commit sprawl, churn ratio, noise/WIP commits, and topic buckets, producing verdict `clean | warn | bloat` and a suggested regrouping plan skeleton.
- Refuses primary checkouts, detached `HEAD`, protected branches (`main`, `master`, `dev`, `release*`), dirty index/worktree, active git ops (`rebase`/`merge`/`cherry-pick`/`revert`/`bisect`), already-merged or shared commits, and unpushed-vs-remote divergence.
- Before any rewrite, saves a durable backup ref `refs/wt-backup/squash/<sanitized-branch>/<epoch>` and proves `old^{tree} == new^{tree}` (auto-rolling back on any mismatch unless `--allow-autofix` is set).
- Refuses automatic rewrite of an already-pushed `origin/<branch>` unless `--allow-pushed` (with `--auto`) or explicit `--plan` is used, and prints the exact `--force-with-lease=refs/heads/<branch>:<old-sha>` push command.

## CLI Contract

### Modes (mutually exclusive; default `--audit`)

| Flag | Description |
| --- | --- |
| `--audit` | Read-only branch history audit (`clean \| warn \| bloat` + suggested plan) |
| `--auto` | Deterministic 1-commit squash for single-topic branches (or with `--force-single`) |
| `--plan PLAN_JSON` | Semantic `1..N` atomic commit regrouping validated against `git diff --name-only` |
| `--restore` | Restore `HEAD` from latest (or `--ref`) `refs/wt-backup/squash/<branch>/*` |

### Options

| Flag | Description |
| --- | --- |
| `--cwd PATH` | Working directory (defaults to current directory) |
| `--base REF` | Base branch/ref (defaults to repo default branch) |
| `--gate` | With `--audit`: exit `2` on `bloat`, `0` on `clean`/`warn` |
| `--json` | Emit JSON output |
| `--message`, `-m MSG` | Explicit commit subject for `--auto` |
| `--force-single` | Allow `--auto` across multiple topic buckets |
| `--allow-pushed` | Allow `--auto` when `origin/<branch>` already exists |
| `--allow-autofix` | Allow `--plan` when verify hook autofixes files |
| `--ref REF` | Explicit backup ref for `--restore` |
| `--dry-run` | Validate and print rewrite/restore plan without mutating git state |
| `--use-batch` / `--no-batch` | Force or disable `wt batch` commit/verify flow |

## Exit Codes

| Code | Meaning |
| --- | --- |
| `0` | Success (`clean`/`warn` under `--audit --gate`, noop, or rewrite/restore verified) |
| `1` | Operational error (git failure, missing plan file, not a git repo) |
| `2` | Fail-closed policy/safety refusal or `bloat` under `--audit --gate` |

## Examples

```bash
# Read-only audit as JSON
wt squash -- --audit --json

# Gate CI / pre-finalize check (exit 2 on bloat)
wt squash -- --audit --gate

# Single-topic deterministic squash (dry-run first)
wt squash -- --auto --dry-run --json
wt squash -- --auto

# Semantic multi-topic regrouping & rollback
wt squash -- --plan /tmp/squash-plan.json
wt squash -- --restore
```
