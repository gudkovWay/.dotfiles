# Worktrunk Flow (`wt-flow`)

Native Tern plugin (PC & Mobile) for reviewing Worktrunk session diffs, handing off finalize / review feedback to live `omp` / `agy` agents, and executing safe Worktrunk delivery (`wt ship`, GitLab MR Gate, `wt cleanup`).

## Features
- **Auto-worktree detection**: opening from a clean primary checkout automatically jumps to the active dirty/ahead `.worktrees/*` branch of that session.
- **Native Diff Viewer**: `Branch` (full session diff from `merge-base`), `Working`, and `Commits` modes rendered with Tern's native `ui.diff` (auto-split on Desktop, unified on Mobile).
- **Agent Handoff (PC & Mobile)**: sends `Финализируй`, `Смержил → cleanup`, or custom review notes directly to the active `omp` / `agy` pane via outbox + `omp-bridge` fallback.
- **Fail-closed Work vs Personal Guardrails**:
  - Personal repos (`~/dev/qol/*`, `~/dev/ai/*`, `.dotfiles`): dry-run & 2-step confirmed `wt ship` (verify → `--ff-only` merge → push → deploy → cleanup) + quick commit + `wt cleanup`.
  - Work repos (`~/.config/agents/work-repos.yaml`): blocks `personal-ship` fail-closed; shows Linear & GitLab MR/CI status; supports project-scoped work `wt ship` (push + MR, no merge), mobile biometric `tern://gitlab?repo=<id>` handoff, explicit SHA-checked green-CI MR merge, and post-merge `wt cleanup`.

## Install
Installed automatically by `.dotfiles/install.sh` (links `~/.local/bin/tern-wt-flow` and `~/.config/tern/plugins/wt-flow`):
```bash
./install.sh
tern plugin reload wt-flow
```
