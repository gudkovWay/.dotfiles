# Resource Guard — Internal Architecture & Accounting Specification

Implementation reference for `~/.config/worktrunk/projects/guarded-run` (`resource_guard.py`, `resource_executor.py`, `resource_policy.py`). Read when editing or diagnosing the guard itself; callers only need `rule://heavy-jobs-resource-guard`.

## Shared accounting & cgroup invariants
- Single stable `/run/user/<uid>/omp-heavy-jobs.lock` and registry `omp-heavy-jobs/registry.json`. Lock covers admission/reconciliation/publication only — never held across workload execution or network waits. Never delete the lock or replace its inode.
- Fresh `A = MemAvailable` (not MemFree/total RAM/swap). Host admission floor = `1 GiB` + dynamic jitter `J` for recent external drops and reaction latency.
- `H` = sum of unused MemoryMax promises (including launching and pending growth); reclaimable file cache is not counted as guaranteed consumed reserve. `F = max(0, A - 1GiB - J - H)`.
- New full `r` or elastic growth delta must fit in `F`. Publish reservation BEFORE launch/growth, then read back actual kernel cgroup caps. Never promise the same bytes to two jobs.
- Dynamic buffer scales with expected peak/history/growth/capacity/queue (no hard 2 GiB cap on buffer; never give all remaining RAM to the first job or launch an under-provisioned job).
- Check PID together with start-time, launcher, and populated cgroup. A live scope keeps its reservation after one PID exits. Unknown scope / corrupt registry / missing accounting fails closed.
- Backstop: max 8 concurrent local jobs; parent `TasksMax=2048` (admission sums promised child caps, not only `pids.current`). CPU shares `max(1, nproc - 2)` logical CPUs (`CPUWeight=20`, `IOWeight=20`, `nice=10`, `MemorySwapMax=0`).
- Verify cgroup v2 CPU/memory/pids, systemd, and registry before `exec`. Nested commands reuse the existing scope reservation without creating a second job or raising caps. Canonical writable environment key is locked for the full job.
- Wait for empty owned scope before releasing reservation on teardown (stop populated owned scope, bounded reap of launcher verifying PID/start-time). Record PID peak/events separately from memory peak.

## Soft pressure & elastic growth
- Falling `MemAvailable` below floor pauses new admissions/optional growth first — never kill-all or aggressively shrink live caps. Best-effort `memory.reclaim` is allowed only on own cgroup within observed file cache (`swappiness=0`, small steps, cooldown; ignore `EAGAIN`/unsupported). Never `drop_caches` or kill unrelated processes.
- Elastic controller observes working memory, `memory.events`, and pressure before emergency headroom runs out; re-verifies ownership/accounting, publishes pending delta, raises parent if needed, raises child `MemoryMax`, confirms kernel readback, adjusts `MemoryHigh`, commits new revision. Failed pending/applied delta stays reserved until reconciliation (no blind hard-cap rollback).
- Node heap: fixed mode sets `--max-old-space-size <= 75%` hard max (preserving smaller user heap and other `NODE_OPTIONS`); elastic mode pre-calculates ceiling heap with native headroom; zero heap and CLI overrides above admitted budget are rejected.
- Goal jobs keep stable `job_id`, fairness with aging for large requests, consistent lock ordering, and GPU/VRAM tracked separately from CPU-only RAM admissions.
