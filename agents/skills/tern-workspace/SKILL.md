---
name: tern-workspace
description: Use when running inside Tern ($TERN_PANE is set) to open files/images beside the current pane, spawn sibling shells or peer agents, or inspect/capture another Tern block. Not for OpenTern (retired).
---

# Tern Workspace CLI (`tern`)

When `$TERN_PANE` is set (`TERM_PROGRAM=tern`), use the native `tern` CLI (`tern --help` / `tern <cmd> --help`).

## Common actions
- **Open files or images beside your pane** (`.org` / `.md` auto-route to Doom Emacs via `org-emacs`; images/code open in native Tern blocks):
  ```bash
  tern open --split right /abs/path/img1.png /abs/path/img2.png
  tern open --split down /abs/path/file.ts:42
  tern open --tab /abs/path/notes.org
  ```
- **Spawn a sibling shell or peer agent beside `$TERN_PANE`:**
  ```bash
  tern split "$TERN_PANE" right --cwd /abs/path --keep-open --json -- omp --model=openai-codex/gpt-6.3-astra --thinking=high --service-tier=default
  tern split "$TERN_PANE" down --cwd /abs/path -- npm test
  ```
- **Inspect / read / drive blocks:**
  ```bash
  tern inspect --json
  tern capture <block_id>
  tern send <block_id> paste "text"
  ```

## Boundaries
- Always pass absolute paths to `tern open`.
- Never trust a stale `$TERN_PANE` blindly across shared hosts — verify via `tern inspect --json` when ambiguous.
- For talking to live OMP sessions (status/wait/queue/steer), use `omp-bridge` (`~/.agents/skills/omp-bridge/SKILL.md`).
- For spawning AGY from OMP with proof/model checks, use `tern-agy`.
- For architecture/spec/change boards, route through `presenting` → `tern-canvas`.
