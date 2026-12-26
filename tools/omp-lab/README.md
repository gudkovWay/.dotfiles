# omp-lab (`lab`)

Tier-1 Experiment Sandbox built strictly from existing host primitives — zero standing daemons:

- **OS boundary:** `bwrap --unshare-all --die-with-parent --new-session --clearenv` (no `--share-net`, ephemeral `--tmpfs /tmp` and `--tmpfs /home/sandbox`, minimal RO `/usr` + `/etc/{passwd,group,hosts,resolv.conf,ssl,ca-certificates}` + dynamically resolved active `~/.local/share/omp-local/versions/<ver>` dir).
- **Isolated clean snapshots:** default runs `git archive <rev>` inside a read-only `bwrap --unshare-all --clearenv --ro-bind <src> /src` with hardened git config (`GIT_CONFIG_NOSYSTEM=1`, `GIT_CONFIG_GLOBAL=/dev/null`, `core.hooksPath=/dev/null`, `core.fsmonitor=false`, `core.sshCommand=false`, `protocol.file.allow=never`), scrubbing secrets across every path segment (`.env`, `.secrets/`, `.ssh/`, etc.) before initializing a fresh sandbox repo. `--with-history` is explicit opt-in and bundles inside read-only `bwrap` before unbundling into a fresh host-owned repo.
- **Host-only diff extraction & streaming budgets:** host keeps a separate, never-mounted `baseline` git repo and NEVER runs host `git` against guest-writable `/work/.git`. Extraction copies non-`.git`/non-`.sandbox-artifacts` changes into a host-only staging tree with hard `lstat()` pre-checks and streaming limits (`10 MiB` single file, `50 MiB` total export, `500` files, depth `32`, `20 MiB` patch, `4 MiB` per stdio stream); any overflow fails closed (`export_failed=true`).
- **External resource & timeout control:** host wraps every run in `guarded-run` (cgroup v2 memory/CPU/PIDs/runtime) + `timeout` + process-group watchdog.
- **Scoped LLM bridge & host metering proxy (opt-in via `--prompt`):** starts an ephemeral per-run `omp auth-gateway serve --clients=<clients.json>` fronted by a host-side bounded HTTP/1.1 metering proxy enforcing `max_inflight=1`, `--max-requests` (default `60`), `2 MiB` request cap, closed inference endpoint allowlist, server-side provider tool stripping (`web_search`, `google_search`, `code_execution`), and pre-flight worst-case `--max-cost` reservation (unrefunded on early SSE disconnect, revoking `clients.json` first and terminating the sandbox immediately on breach).
- **Quarantine, SHA-256 verification & `--hostile` mode:** on exit, writes `patch.diff`, non-symlink `.sandbox-artifacts/`, and `manifest.json` with host-computed `patch_sha256`, `artifact_sha256`, and NUL-delimited `changed_files` into `~/.local/state/omp-lab/runs/<run_id>/` (or `--out-dir`) and wipes `/tmp/omp-lab-<id>/`. `lab promote` unescapes Git C-quoted/octal paths, verifies SHA-256 digests and diff-vs-manifest consistency, audits supply-chain/hook/symlink/exec/path-traversal hazards, and blocks `--hostile` runs fail-closed (`promote_allowed=false`, inspection-only) unless explicitly overridden with `--force`.

## Usage

```bash
# Check host tools and dynamically resolved active omp-runtime
lab doctor

# Deterministic offline experiment (zero network, zero LLM tokens)
lab explore /path/to/repo --exec 'python3 -m unittest'

# Untrusted/hostile repo inspection-only run (blocks promote --apply fail-closed)
lab explore /path/to/untrusted-repo --hostile --exec 'python3 -m unittest'

# Freehand LLM exploration via scoped auth-gateway + host metering proxy
lab explore /path/to/repo --model openai/gpt-5.2 --max-requests 30 --max-cost 1.00 --prompt "Prototype a faster parser"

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
