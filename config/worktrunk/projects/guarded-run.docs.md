# `guarded-run`

Shared adaptive cgroup v2 heavy-job resource budget and admission controller (`omp-heavy.slice`).

- **Script**: `config/worktrunk/projects/guarded-run` (wrapper calling `resource_guard.cli()`)
- **Backing modules**: `resource_guard.py`, `resource_executor.py`, `resource_policy.py`

## Purpose & Invariants

- Wraps heavy commands (`pytest`, `unittest`, `vitest`, `cargo`, `vue-tsc`, `ui-session`, builds) in a verified `systemd-run --user --scope` unit under `omp-heavy.slice` with strict `MemoryMax`, `MemoryHigh`, `MemorySwapMax=0`, `TasksMax`, `CPUQuota`, and runtime caps.
- Automatically bounds `NODE_OPTIONS=--max-old-space-size=<75% of cap>` and refuses commands attempting to exceed the admitted Node heap.
- Nested calls inside an already-guarded `omp-heavy-job-*.scope` reuse the parent scope and fail closed if the nested command tries to increase memory, tasks, runtime, or elasticity.

## CLI Contract

```text
guarded-run [OPTIONS] -- <native-command...>
```

| Flag | Type / Default | Description |
| --- | --- | --- |
| `--memory SIZE` | bytes (`512M`, `3G`) | Exact fixed memory cap (omitted uses adaptive need + dynamic buffer) |
| `--need SIZE` | bytes | Expected peak RAM before dynamic buffer |
| `--job LABEL` | `[A-Za-z0-9._:/@-]{1,128}` | Persistent per-repo profile label (shared across linked worktrees) |
| `--tasks N` | int | Fixed process/thread cap reserved within parent budget |
| `--elastic` | flag | Permit admitted live growth up to `--ceiling` before OOM |
| `--ceiling SIZE` | bytes | Elastic authority ceiling (requires `--elastic`, `>= initial need`) |
| `--runtime SEC` | int (default `1800`, max `3600`) | Scope timeout in seconds (`0` disables timeout for authorized services) |
| `--wait SEC` | int (`0..60`, default `60`) | Queue wait budget for admission / `--exclusive-key` |
| `--admission-windows` | `1` \| `2` (default `1`) | Bounded pre-exec admission windows (never retries started workload) |
| `--exclusive-key PATH` | string | Serialize jobs sharing an exclusive resource key (e.g. app/worktree path) |
| `--gpu-key NAME` | string | Exclusive GPU/display resource lock name |
| `--job-id ID` | string | Stable idempotency key for a supervised request |
| `--status` | flag | Print JSON active/queued job accounting and exit |
| `--check-inside` | flag | Verify current process is inside a guarded scope and print unit name |
| `--dry-run` | flag | Print calculated memory/heap/scope plan without executing |
| `--approved-double` | flag | Legacy retry: double explicit `--memory` and `--runtime` |
| `--approved-no-timeout` | flag | Legacy explicit mode: disable runtime timeout |

## Exit Codes

| Code | Meaning |
| --- | --- |
| `0` | Wrapped command succeeded (or `--status` / `--dry-run` / `--check-inside` passed) |
| `<child rc>` | Preserves the exact exit code of the wrapped native command |
| `1` | Guard policy violation, invalid args, or cgroup verification refusal |
| `75` (`EX_TEMPFAIL`) | `Busy` / deferred admission (budget full or `--exclusive-key` occupied after `--wait`) |
| `130` | Interrupted (`SIGINT`) |

## Examples

```bash
# Run Python unit tests inside default adaptive guard
~/.config/worktrunk/projects/guarded-run -- python3 -m unittest -v test_personal_ship

# Run Cargo tests with 4 GiB expected need
~/.config/worktrunk/projects/guarded-run --need 4G --wait 60 -- cargo test

# Inspect active guarded jobs
~/.config/worktrunk/projects/guarded-run --status
```
