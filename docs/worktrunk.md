# Worktrunk, `guarded-run` & Public/Private Overlay

Engineering reference for the local execution guard, personal ship pipeline, and public/private dotfile overlay in this repository.

---

## 1. Resource-aware execution (`guarded-run`)

> **Disposable worktrees. Persistent resource knowledge.**
>
> Each heavy job learns from previous executions, even after its Git worktree is removed or the machine reboots.

Running parallel AI coding agents across linked Git worktrees makes local builds, typechecks, and test suites collide easily. [`config/worktrunk/projects/`](../config/worktrunk/projects/) runs heavy commands inside a deterministic `systemd` / cgroup v2 admission controller and persistent per-job RAM profiler.

```mermaid
flowchart TD
    A["Worktrunk / AI agents"] --> B["guarded-run"]
    P[("Persistent job profiles")] --> B
    B --> C{"Resource admission"}
    C -->|"Insufficient budget"| D["Queue / defer (exit 75)"]
    D --> C
    C -->|"Admitted"| E["systemd / cgroup v2 scope"]
    E --> F["Build · Test · Typecheck"]
    F --> G["Record memory.peak & OOM events"]
    G --> P
```

### How it works

1. **Repo-shared persistent profiles:** Profiles live outside any repository or worktree under `$XDG_STATE_HOME/omp-heavy-jobs/profiles.json`, keyed by `(git-common-dir, --job)` (falling back to a command digest when `--job` is omitted). All linked worktrees of a repository share learned peaks across `wt cleanup` and reboots.
2. **Real cgroup v2 feedback:** Every run executes inside a dedicated transient scope under `omp-heavy.slice` with verified `MemoryHigh` (soft reclaim/throttling pressure), `MemoryMax` (hard cap), `MemorySwapMax=0`, `TasksMax`, `CPUQuota`, and `IOWeight`. After exit, `guarded-run` records actual `memory.peak`, `pids.peak`, and `memory.events` (`oom_kill`).
3. **Adaptive sizing & OOM recovery:** Learned profiles adapt upward and downward across a decaying recent window. An observed OOM raises an `oom_floor` and clears it after consecutive clean runs.
4. **Shared admission & Node heap alignment:** Admission checks live `MemAvailable` minus a host floor and all currently unused memory promises across active scopes. For Node workloads, `NODE_OPTIONS` (`--max-old-space-size`) is bounded inside the admitted cgroup limit.

### Usage example

```bash
~/.config/worktrunk/projects/guarded-run \
  --job typecheck:web \
  --need 3G --elastic --ceiling 6G --wait 60 \
  -- npm run typecheck
```

### Core hook suite ([`config/worktrunk/projects/`](../config/worktrunk/projects/))

| Tool | Purpose |
|---|---|
| `guarded-run`, `resource_guard.py`, `resource_policy.py`, `resource_executor.py` | cgroup v2 admission controller, elastic scaler, and persistent `ProfileStore` |
| `personal-ship` (`wt ship`) | 5-stage personal-repo ship pipeline with fail-closed work-repo guard and deterministic deploy hooks |
| `deps-bootstrap` | Isolated dependency bootstrap for fresh worktrees |
| `project-environment`, `dev-session`, `ui-session`, `dev_support.py` | Profile-driven dev/UI lifecycle reading optional `~/.config/worktrunk/projects.local.json` |
| `post-merge-cleanup` | Fail-closed worktree cleanup with pluggable repository registry hooks |
| `branch-name-limit` | Configurable branch-length guard (`WORKTREE_BRANCH_LIMIT`, `WORKTREE_BRANCH_PREFIX`) |

---

## 2. Personal ship pipeline (`wt ship`)

[`config/worktrunk/projects/personal-ship`](../config/worktrunk/projects/personal-ship) provides a lightweight 5-stage workflow strictly for personal repositories (never work repositories):

1. **Isolated dev:** Work in a linked worktree while the live desktop runs from clean `primary@default` / `~/.local/opt`.
2. **Pre-ship gate:** Require clean atomic commits, run manifest `verify` commands (plus `scripts/audit-public.py` when `public_audit = true`), and verify fast-forward ancestry.
3. **Integrate & push:** Fast-forward merge into the default branch and push (`--ff`, or `--pr` for a GitHub PR trail).
4. **Deterministic live deploy:** Execute `[deploy]` steps (`build`, `install`, `reload`, `health`) strictly from clean `primary@default` using `.wt-ship.toml` or `~/.config/worktrunk/deploy/<repo>.toml` (see templates in [`config/worktrunk/deploy.example/`](../config/worktrunk/deploy.example/)).
5. **Auto-cleanup & doctor:** Clean up finished worktrees automatically; `wt ship --doctor` audits live systemd units, binaries, and running processes for stale `.worktrees/` references.

**Fail-closed work-repo guard (exit 2, zero mutations):** Refuses if `~/.config/agents/work-repos.yaml` is missing/invalid, if any path/remote matches a registered work repository or private forge host, or if the repo lives outside allowed personal roots without explicit manifest opt-in.

---

## 3. Public core, private overlay

This repository holds only portable public configuration. Private repository registries, work-specific `[projects.*]` mappings, and local shell overrides live in an optional sibling or XDG overlay (`~/.config/dotfiles-private/`).

```mermaid
flowchart LR
    PUB["Public .dotfiles: desktop · shell · Worktrunk core"] --> INST["install.sh"]
    PRIV["Optional dotfiles-private/: overlays & local config"] --> INST
    KEYS["Local-only keys/ (never committed)"] -.->|"runtime env"| FISH["Fish / CLI tools"]
    INST --> HOME["~/.config · ~/.local/bin · ~/.omp/agent · ~/.agents"]
    INST --> WT["Merged ~/.config/worktrunk/config.toml"]
```

- **Section-aware TOML merge:** [`install.sh`](../install.sh) merges [`config/worktrunk/config.toml.example`](../config/worktrunk/config.toml.example) + private `config.local.toml` without duplicate `[aliases]` headers and validates the result with `tomllib.loads()`.
- **Secrets boundary:** `.gitignore` is convenience, not a security boundary. Raw API keys remain outside Git (`DOTFILES_PRIVATE_KEYS_DIR` or `~/.config/dotfiles-private/keys`), and [`scripts/audit-public.py`](../scripts/audit-public.py) runs fail-closed across tracked files and symlink targets (supporting external private regex rules via `--denylist` / `DOTFILES_AUDIT_DENYLIST`).
- **Blueprint:** See [`dotfiles-private.example/`](../dotfiles-private.example/).

---

## 4. Verification suites

```bash
# Fail-closed public leak & portability audit
python3 ~/.dotfiles/scripts/audit-public.py

# Installer & private-keys smoke tests
~/.dotfiles/tests/install-smoke.sh
~/.dotfiles/tests/private-keys-smoke.sh

# Worktrunk resource-guard & personal-ship unit tests
python3 -m unittest discover -s ~/.dotfiles/config/worktrunk/projects/tests
```
