# `post-merge-cleanup` (`wt cleanup`)

Fail-closed post-merge worktree and branch cleanup after confirmed merge into the target branch.

- **Script**: `config/worktrunk/projects/post-merge-cleanup` (installed at `~/.config/worktrunk/projects/post-merge-cleanup`)
- **Worktrunk alias**: `wt cleanup -- ...`

## Purpose & Fail-Closed Guarantees

- Refuses protected branches (`dev`, `main`, `master`, `release*`) and primary checkouts.
- Refuses dirty or untracked working trees and worktrees in use by non-ancestor processes (shells, agents, editors).
- Auto-stops disposable dev servers (`stop-worktree-dev`) **only after** merge proof succeeds and never on `--dry-run` (opt out with `--keep-dev`).
- Requires positive merge proof before deletion: exact-SHA GitLab MR / GitHub PR merge verification (when forge enabled) and/or git ancestry / patch-id cherry-equivalence against `origin/<target>`.
- Deletes local worktree and branch via Worktrunk (`wt remove <branch> --foreground --format json`), never raw `rm -rf`; handles squash-merged refs retained by Worktrunk only when backed by forge squash proof.

## CLI Contract

| Flag | Description |
| --- | --- |
| `--branch NAME` | Branch to clean up (defaults to current linked worktree branch) |
| `--target BRANCH` | Target integration branch (defaults to repo default branch) |
| `--mr ID` | Explicit GitLab MR IID or GitHub PR number |
| `--cwd PATH` | Working directory (defaults to current directory) |
| `--dry-run` | Verify merge proof and print JSON plan without stopping servers or deleting |
| `--keep-remote` | Preserve remote `origin/<branch>` |
| `--keep-dev` | Do not auto-stop disposable dev servers (defer if running) |
| `--no-ff-primary` | Skip fast-forwarding primary checkout to `origin/<target>` |
| `--no-fetch` | Skip `git fetch --prune origin` |
| `--no-forge` | Skip `glab`/`gh` API lookup and rely on git ancestry proof only |

## JSON Output

- Success (`exit 0`): `{state: "cleaned" | "dry-run-ready", repo, primary, branch, sha, target, worktree_removed | worktree, merge_proof, remote, dev_servers_stopped, primary_ff, ...}` on stdout.
- Deferred (`exit 2`): `{"state": "deferred", "reason": "..."}` on stderr; local and remote state preserved untouched.
- Error (`exit 1`): `{"state": "error", "reason": "..."}` on stderr.

## Exit Codes

| Code | Meaning |
| --- | --- |
| `0` | Cleanup completed (or `--dry-run` verified `dry-run-ready`) |
| `1` | Unexpected operational/runtime error |
| `2` | Safely deferred (merge unconfirmed, dirty tree, active processes, protected branch, or `wt remove` failed) |

## Examples

```bash
# Preview merge proof and teardown plan without mutating
wt cleanup -- --branch feat/my-change --dry-run

# Clean up merged branch from primary checkout
wt cleanup -- --branch feat/my-change

# Local git-only merge proof without calling forge CLI
wt cleanup -- --branch feat/my-change --no-forge --keep-remote
```
