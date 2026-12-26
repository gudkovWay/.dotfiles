---
name: tern-workspace
description: Use when running inside Tern ($TERN_PANE is set) to spawn sibling shells or peer agents, inspect/capture another Tern block, or open files/code beside the current pane when explicitly requested. Not for auto-opening screenshots/images (return clickable file:// links for Tern's lightbox gallery instead) and not for OpenTern (retired).
---

# Tern Workspace CLI (`tern`)

When `$TERN_PANE` is set (`TERM_PROGRAM=tern`), use the native `tern` CLI (`tern --help` / `tern <cmd> --help`).

## Common actions
- **Open code/docs beside your pane when explicitly requested** (`.org` / `.md` auto-route to Doom Emacs via `org-emacs`; code opens in native Tern blocks; **do NOT use `tern open` for screenshots/images** unless explicitly asked to open them in a Tern pane/split):
  ```bash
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
- **Never auto-open screenshots or images via `tern open`** (neither `--split` nor `--tab`) unless the owner explicitly asks to open them in a Tern split/pane. Instead, include all captured images in the chat reply as clickable markdown `[name.png](file:///abs/path/name.png)` links so clicking any of them opens Tern's built-in lightbox gallery across all images in the message.
- Always pass absolute paths to `tern open`.
- Never trust a stale `$TERN_PANE` blindly across shared hosts — verify via `tern inspect --json` when ambiguous.
- For «позови / открой / разбери / поспорь с Астрой или Неоном» in Tern, use the unified `tern-peer` skill (`peer ensure/ask/wait`, `~/.agents/skills/tern-peer/SKILL.md`) — do not hand-craft `tern split` / `tern send` for Astra or Neon peer discussions.
- For low-level / headless / Kitty OMP session control outside the visible Tern peer workflow, use `omp-bridge` (`~/.agents/skills/omp-bridge/SKILL.md`).
- For the specialized OMP extension adapter (`spawn_agy`/`talk_agy`), see `tern-agy`.
- For architecture/spec/change boards, route through `presenting` → `tern-canvas`.
