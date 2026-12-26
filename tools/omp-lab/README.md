# omp-lab (`lab`)

Tier-1 Experiment Sandbox built strictly from existing host primitives — zero standing daemons:

- **OS boundary:** `bwrap --unshare-all --die-with-parent --new-session --clearenv` (no `--share-net`, ephemeral `--tmpfs /tmp` and `--tmpfs /home/sandbox`, minimal RO `/usr` + `/etc/{passwd,group,hosts,resolv.conf,ssl,ca-certificates}` + dynamically resolved active `~/.local/share/omp-local/versions/<ver>` dir).
- **Clean snapshots:** default uses `git archive <rev>` (zero old git history, zero host `.git/hooks`, secret filename scrubbing) into `/tmp/omp-lab-<id>/work` followed by fresh `git init`. `--with-history` is explicit opt-in and uses `git clone --no-local --no-hardlinks` with `core.hooksPath=/dev/null` and stripped remotes (never `git clone --local --depth 1`).
- **External resource & timeout control:** host wraps every run in `guarded-run` (cgroup v2 memory/CPU/PIDs/runtime) + `timeout` + process-group watchdog.
- **Scoped LLM bridge (opt-in via `--prompt`):** starts an ephemeral per-run `omp auth-gateway serve --clients=<clients.json>` (plus an ephemeral host-only `omp auth-broker serve` if no standing broker is configured) with a fresh per-run SHA-256-hashed client bearer restricted to explicit `provider/id` model grants, bridged across the isolated network namespace via a single per-run `socat` UDS↔TCP socket and revoked/killed immediately on exit.
- **Quarantine & gated promote:** on exit, extracts only `patch.diff`, non-symlink `.sandbox-artifacts/`, and `manifest.json` into `~/.local/state/omp-lab/runs/<run_id>/` (or `--out-dir`) and wipes `/tmp/omp-lab-<id>/`. `lab promote` audits diffs/artifacts for supply-chain, hook, symlink, executable-bit, and path-traversal hazards and refuses blind apply without `--apply --target <worktree>`.

## Usage

```bash
# Check host tools and dynamically resolved active omp-runtime
lab doctor

# Deterministic offline experiment (zero network, zero LLM tokens)
lab explore /path/to/repo --exec 'python3 -m unittest'

# Freehand LLM exploration via scoped auth-gateway
lab explore /path/to/repo --model openai/gpt-5.2 --prompt "Prototype a faster parser"

# Contract-bounded adaptation
lab adapt /path/to/repo --contract ./contract.md --model openai/gpt-5.2 --prompt "Implement contract"

# Exact-revision reproduction
lab reproduce /path/to/repo --rev HEAD --scenario ./repro.md --exec './run-repro.sh'

# Inspect quarantine (read-only; exits 2 if flagged, refuses blind apply)
lab promote ~/.local/state/omp-lab/runs/<run_id>

# Apply clean quarantined patch to a target worktree
lab promote ~/.local/state/omp-lab/runs/<run_id> --apply --target /path/to/worktree
```

## Running Isolation Tests

```bash
python3 -m unittest discover -s tests -v
```
