# `personal-ship` (`wt ship`)

5-stage personal repository ship pipeline with a 5-layer fail-closed work-repo guard and read-only `--doctor` drift diagnostics.

- **Script**: `config/worktrunk/projects/personal-ship` (installed at `~/.config/worktrunk/projects/personal-ship`)
- **Worktrunk alias**: `wt ship` (personal repos only; `p2p-frontend` keeps its project-scoped `wt ship`)

## Purpose & Fail-Closed Guard (Exit `2`, Zero Mutations)

1. Loads `~/.config/agents/work-repos.yaml` fail-closed (missing/unreadable/invalid registry aborts before any git or filesystem mutation).
2. Refuses any path or `git-common-dir` matching `work-repos.yaml`.
3. Refuses any remote URL matching `work-repos.yaml` or any private corporate forge host learned dynamically from `work-repos.yaml`.
4. Refuses any path inside `~/dev/work` (`WT_WORK_ROOTS`), even if unregistered.
5. Requires the repository to live under `WT_PERSONAL_ROOTS` (default `~/dev/qol:~/dev/ai`) or have explicit opt-in (`[ship] personal = true` in `.wt-ship.toml` or `~/.config/worktrunk/deploy/<repo>.toml`).

## CLI Contract

| Flag | Description |
| --- | --- |
| `--cwd PATH` | Working directory (defaults to current directory) |
| `--target BRANCH` | Override target default branch (`main`, `master`, `v2`, etc.) |
| `--dry-run` | Validate guards, verify commands, hygiene, and deploy plan without mutating |
| `--pr` | Integrate via `gh pr create --fill` + `gh pr merge --ff-only --delete-branch` |
| `--rebase` | Rebase feature branch onto target if behind before `--ff-only` merge |
| `--local-only` | Skip `fetch`/`push` for repos without `origin` |
| `--no-verify` | Skip `[ship].verify` commands |
| `--no-squash` | Skip Stage 2b automatic single-topic `history-hygiene` squash on `bloat` |
| `--no-deploy` | Skip Stage 4 live deploy hook |
| `--allow-contract-change` | Explicitly allow candidate branch changes to `.wt-ship.toml`, install scripts, or hooks (fail-closed by default) |
| `--no-cleanup` | Skip Stage 5 automatic worktree cleanup |
| `--deploy-only` | Run Stage 4 deploy + drift check directly on clean `primary@default` |
| `--doctor` | Read-only drift scan across personal repos, user systemd units, `~/.local/bin`, and `/proc` |
| `--json` | Emit structured JSON output |

## Manifest Trust Boundary & Honest Activation Semantics

1. **Host manifest precedence:** `~/.config/worktrunk/deploy/<repo>.toml` takes strict precedence over candidate `<worktree>/.wt-ship.toml` for mandatory `[ship]` controls (`verify`, `public_audit`, `public_audit_cmd`, `default_branch`) and all `[deploy]` phases (`build`, `install`, `reload`, `health`, `activation_check`). A candidate `.wt-ship.toml` may only **append** extra `verify` commands; it can never remove mandatory host `verify` commands or override host `[deploy]`/`health`.
2. **Contract-change gate (fail-closed, exit `2`):** If a candidate branch modifies `.wt-ship.toml`, install scripts (`install.*`, `deploy.*`, `bootstrap.*`), hooks (`hooks/`, `.githooks/`, `.husky/`), Worktrunk scripts under `config/worktrunk/`, or manifest-referenced scripts relative to `default_branch`, `personal-ship` refuses with exit `2` unless `--allow-contract-change` is explicitly passed. If `git diff` fails to determine changed files, contract detection fails closed with exit `2` instead of treating the diff as empty.
3. **Post-rebase / post-rewrite re-verification (with tree-equivalent squash reuse):** If `fetch` + `--rebase` or `history-hygiene` auto-squash changes candidate `HEAD` or `HEAD^{tree}` after initial verification, `personal-ship` always re-runs `resolve_manifests` and `detect_contract_changes` on the final candidate state. When Stage 2b performed a pure 0-byte-diff `history-hygiene --auto` squash on an unchanged `base_ref` (`tip_tree == pre_sync_tree`, no rebase, unchanged `[ship]` config) and the manifest does **not** set `[ship].verify_depends_on_sha = true`, Stage 2c reuses the initial verification proof (`verify_receipt.reused_via_tree_equivalence = true`) instead of running verify twice. Whenever `base_ref` moved, a rebase occurred, `tip_tree != pre_sync_tree`, or `[ship].verify_depends_on_sha = true` (host precedence; candidate `.wt-ship.toml` cannot disable host `verify_depends_on_sha = true`), Stage 2c re-runs full `[ship].verify` and `[ship].public_audit` on the final post-sync tree before merging.
4. **Cleanup `--no-fetch` fast path:** Stage 5 passes `--no-fetch` to `post-merge-cleanup` **only** when `personal-ship` just pushed `<default_branch>` to `origin` in the same run (non-`--pr`) and still holds a verified fresh merge proof on `refs/remotes/origin/<default_branch>` right before cleanup. Standalone `post-merge-cleanup` and stale/unverified refs keep full fail-closed checks.
5. **Distinct `installed` vs `activated` status:** `[deploy]` reports `installed`, `activated`, and `activation_status` (`activated` | `activation_pending` | `activation_unverified`).
   - `activation = "manual"` (e.g. Tern binary replacement while running inside Tern) installs + validates `health` and reports `status = "activation_pending"` (`installed = true`, `activated = false`) with `activation_hint`.
   - `reload_policy = "pending_on_failure"` (default) records non-zero `reload` or `activation_check` exit codes honestly as `status = "activation_pending"` (`installed = true`, `activated = false`) instead of masking failures with `|| true`; `reload_policy = "strict"` fails with exit `1`.
   - `reload` exiting `0` **without** `[deploy].activation_check` configured reports `status = "activation_unverified"` (`installed = true`, `activated = false`) rather than falsely claiming `activated = true`. `activated = true` requires either a passing `[deploy].activation_check` or no `reload` phase with explicit `activation = "immediate"`.
   - `health` failures always abort with exit `1`.

## `--doctor` Structured Findings (`WT-*` Codes)

`personal-ship --doctor --json` emits `{mode, verdict, repos_scanned, drifted_repos, total_linked_worktrees, systemd_worktree_pins, bin_symlink_worktree_pins, proc_worktree_pins, repos, findings}`.
Every item in `findings` has `{code, severity, evidence, fix_hint}`. `fix_hint` is strictly read-only prose and is **never** auto-executed.

| Code | Severity | Meaning |
| --- | --- | --- |
| `WT-SYSTEMD-PIN` | `error` | User systemd `.service` `ExecStart=` or `WorkingDirectory=` points into `/.worktrees/` or a linked worktree |
| `WT-SYMLINK-PIN` | `error` | Symlink under `~/.local/bin` targets a path inside `/.worktrees/` |
| `WT-PROC-PIN` | `error` | Running process `exe` or `cwd` in `/proc` points inside `/.worktrees/` |
| `WT-LINKED-ROOT` | `error` | Top-level personal repo root is a linked worktree (`.git` file) instead of a primary checkout |
| `WT-NON-DEFAULT-BRANCH` | `warning` | Primary checkout is not on its default branch |
| `WT-DIRTY-PRIMARY` | `warning` | Primary checkout has uncommitted or untracked changes |
| `WT-ORPHAN-WORKTREES` | `info` | Personal repo has active linked worktrees |

Verdict calculation: `unhealthy` (any `error`), `degraded` (any `warning`, no `error`), `healthy` (no `error`/`warning`; `info`-only stays `healthy`).

## Exit Codes

| Code | Meaning |
| --- | --- |
| `0` | Success (or read-only `--doctor` completed) |
| `1` | Operational, git, verify, or deploy error |
| `2` | Fail-closed guard or history-hygiene refusal (zero mutations) |

## Environment Variables

- `AGENTS_WORK_REPOS_FILE`: override work-repo registry path
- `WT_WORK_ROOTS`: colon-separated protected work roots (default `~/dev/work`)
- `WT_PERSONAL_ROOTS`: colon-separated personal roots (default `~/dev/qol:~/dev/ai`)
- `WT_DEPLOY_DIR`: override external deploy manifest dir (default `~/.config/worktrunk/deploy`)
- `WT_DOCTOR_PROC_ROOT`: override `/proc` root for deterministic `--doctor` tests

## Examples

```bash
wt ship -- --dry-run --json
wt ship
wt ship -- --deploy-only
wt ship -- --doctor --json
```
