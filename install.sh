#!/usr/bin/env bash
# Idempotent symlink installer for public `.dotfiles` + optional `dotfiles-private` overlay.
# Never overwrites a regular file (prints WARN unless --adopt matches byte-for-byte).
# Merges worktrunk `config.toml.example` + private `config.local.toml` into `~/.config/worktrunk/config.toml`.
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG="${XDG_CONFIG_HOME:-$HOME/.config}"
DATA="${XDG_DATA_HOME:-$HOME/.local/share}"
PRIVATE_DIR="${DOTFILES_PRIVATE:-$CONFIG/dotfiles-private}"
if [[ -z "${DOTFILES_PRIVATE:-}" && ! -d "$PRIVATE_DIR/config" && ! -d "$PRIVATE_DIR/.git" && -d "$(dirname "$REPO")/dotfiles-private" ]]; then
  PRIVATE_DIR="$(dirname "$REPO")/dotfiles-private"
fi

DRY=false
ADOPT=false
USE_PRIVATE=true
PEER_ONLY=false
AGENTS_ONLY=false
for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY=true ;;
    --adopt) ADOPT=true ;;
    --no-private) USE_PRIVATE=false ;;
    --peer-only) PEER_ONLY=true ;;
    --agents-only) AGENTS_ONLY=true ;;
    *) echo "usage: install.sh [--dry-run] [--adopt] [--no-private] [--peer-only|--agents-only]" >&2; exit 2 ;;
  esac
done

# A profile pointing into a temporary worktree breaks on cleanup. Disposable
# HOME fixtures may still exercise the installer on the candidate files.
if [[ -f $REPO/.git ]] || { $USE_PRIVATE && [[ -f $PRIVATE_DIR/.git ]]; }; then
  IFS=: read -r _ _ _ _ _ login_home _ < <(getent passwd "$(id -u)")
  if [[ $HOME -ef $login_home || $CONFIG -ef $login_home/.config ]] ||
     { ! $AGENTS_ONLY && ! $PEER_ONLY && [[ $DATA -ef $login_home/.local/share ]]; }; then
    echo "refusing install from linked worktree into login profile" >&2
    exit 2
  fi
fi

link() {  # link <base_dir> <rel_path> <dst>
  local src="$1/$2" dst="$3"
  if [[ ! -e $src && ! -L $src ]]; then
    echo "skip  $2"
    return
  fi
  if $AGENTS_ONLY && [[ -L $dst ]]; then
    [[ $src -ef $dst ]] || echo "WARN  $dst — different symlink preserved" >&2
    return
  fi
  if [[ -e $dst && ! -L $dst ]]; then
    if $ADOPT && [[ -f $src && -f $dst ]] && cmp -s "$src" "$dst"; then
      $DRY && { echo "adopt $dst -> $src"; return; }
      ln -sfn "$src" "$dst"
      echo "adopt $dst"
      return
    fi
    echo "WARN  $dst — regular file exists; skipping"
    return
  fi
  $DRY && { echo "link  $dst -> $src"; return; }
  mkdir -p "$(dirname "$dst")"
  ln -sfn "$src" "$dst"
  echo "link  $dst"
}

prune_dup_gemini_skill() {  # prune_dup_gemini_skill <skill_name>
  local name="$1" dst="$HOME/.gemini/config/skills/$1" src="$REPO/agents/skills/$1"
  if [[ -L $dst ]] && [[ $dst -ef $src || $(readlink "$dst") == */agents/skills/"$name" ]]; then
    if $DRY; then
      echo "rm    $dst (migrated: single root in ~/.agents/skills/$name)"
    else
      rm -f "$dst"
      echo "rm    $dst"
    fi
  fi
}

prune_retired_omp_assets() {
  local rule_name rule
  for rule_name in frontend-design-flow.md local-linux-keyboard-ui.md; do
    rule="$HOME/.omp/agent/rules/$rule_name"
    if [[ -L $rule ]] && [[ $(readlink "$rule") == */omp/rules/"$rule_name" ]]; then
      if $DRY; then
        echo "rm    $rule (retired)"
      else
        rm -f "$rule"
        echo "rm    $rule"
      fi
    fi
  done
  local skill="$HOME/.omp/agent/skills/design-taste-frontend"
  if [[ -L $skill ]] && [[ $(readlink "$skill") == */omp/skills/design-taste-frontend ]]; then
    if $DRY; then
      echo "rm    $skill (retired)"
    else
      rm -f "$skill"
      echo "rm    $skill"
    fi
  elif [[ -d $skill ]]; then
    local link_path
    while IFS= read -r -d '' link_path; do
      if [[ $(readlink "$link_path") == */omp/skills/design-taste-frontend/* ]]; then
        if $DRY; then
          echo "rm    $link_path (retired)"
        else
          rm -f "$link_path"
          echo "rm    $link_path"
        fi
      fi
    done < <(find "$skill" -type l -print0)
    if ! $DRY; then
      find "$skill" -depth -type d -empty -delete 2>/dev/null || true
    fi
  fi
}

is_managed_retired_skill_target() {  # is_managed_retired_skill_target <target> <skill_name>
  local target="$1" name="$2" root real_root
  case "$target" in
    ""|*/../*|*/..) return 1 ;;
  esac
  for root in "$REPO" "$PRIVATE_DIR"; do
    root="${root%/}"
    [[ -n $root ]] || continue
    if [[ $target == "$root/agents/skills/$name" || $target == "$root/agents/skills/$name/"* ]]; then
      return 0
    fi
    if [[ -d $root ]]; then
      real_root="$(cd "$root" && pwd -P)"
      real_root="${real_root%/}"
      [[ -n $real_root ]] || continue
      if [[ $target == "$real_root/agents/skills/$name" || $target == "$real_root/agents/skills/$name/"* ]]; then
        return 0
      fi
    fi
  done
  return 1
}

prune_retired_agents_skill() {  # prune_retired_agents_skill <skill_name>
  local name="${1:-}"
  [[ -n $name && $name != */* && $name != "." && $name != ".." ]] || return 1
  local skill="$HOME/.agents/skills/$name"
  local target link_path dir_path
  if [[ -L $skill ]]; then
    target="$(readlink "$skill" 2>/dev/null || true)"
    if is_managed_retired_skill_target "$target" "$name"; then
      if $DRY; then
        echo "rm    $skill (retired)"
      else
        rm -f "$skill"
        echo "rm    $skill"
      fi
    fi
  elif [[ -d $skill ]]; then
    while IFS= read -r -d '' link_path; do
      target="$(readlink "$link_path" 2>/dev/null || true)"
      if is_managed_retired_skill_target "$target" "$name"; then
        if $DRY; then
          echo "rm    $link_path (retired)"
        else
          rm -f "$link_path"
          echo "rm    $link_path"
        fi
      fi
    done < <(find "$skill" -type l -print0)
    if ! $DRY; then
      while IFS= read -r -d '' dir_path; do
        if rmdir "$dir_path" 2>/dev/null; then
          echo "rmdir $dir_path"
        fi
      done < <(find "$skill" -depth -type d -print0)
    fi
  fi
}

list_repo_files() {
  local base="$1" prefix="$2"
  if git -C "$base" rev-parse --git-dir >/dev/null 2>&1; then
    git -C "$base" ls-files -z -- "$prefix"
  elif [[ -d "$base/$prefix" ]]; then
    find "$base/$prefix" -type f -print0 | sed -z "s|^$base/||"
  fi
}

# Keep the CLI, both harnesses and the Tern window plugin on one implementation.
# The scoped install never reloads the desktop or rewrites unrelated configs.
install_peer() {
  local agent="$HOME/.omp/agent" dir f cmd dst overlay="$PRIVATE_DIR/omp/config.yml"
  local bridge="$agent/skills/tern-agy/bridge"
  local plugin="$CONFIG/tern/plugins/omp-agy-peer.path"
  for dir in omp/extensions/agy omp/skills/tern-agy omp/tests; do
    while IFS= read -r -d '' f; do
      link "$REPO" "$f" "$agent/${f#omp/}"
    done < <(list_repo_files "$REPO" "$dir")
  done
  link "$REPO" agents/skills/tern-peer/SKILL.md "$HOME/.agents/skills/tern-peer/SKILL.md"
  prune_dup_gemini_skill tern-peer
  for cmd in peer peer.list peer.ensure peer.read peer.ask peer.wait peer.context; do
    link "$REPO" omp/skills/tern-agy/scripts/api.mjs "$HOME/.local/bin/$cmd"
  done
  if [[ ! -e $plugin && ! -L $plugin ]]; then
    echo "register $plugin -> $bridge"
    if ! $DRY; then
      mkdir -p "$(dirname "$plugin")"
      (set -C; printf '%s\n' "$bridge" > "$plugin")
    fi
  elif [[ ! -f $plugin || $(<"$plugin") != "$bridge" ]]; then
    echo "WARN  $plugin — existing plugin registration preserved"
  fi

  # Never symlink writable profiles or credential files into the public repo.
  for dst in "$agent/.env" "$agent/config.yml"; do
    [[ ! -e $dst && ! -L $dst ]] || continue
    echo "seed  $dst"
    $DRY && continue
    mkdir -p "$agent"
    if [[ $dst == "$agent/.env" ]]; then
      (umask 077; set -C; cat "$REPO/omp/.env.example" > "$dst")
    elif $USE_PRIVATE && [[ -f $overlay ]]; then
      # The private overlay normally supplies only skill discovery. Keep any
      # custom model/tier settings authoritative instead of duplicating YAML keys.
      if grep -Eq '^(tier|modelRoles):' "$overlay"; then
        (umask 077; set -C; cat "$overlay" > "$dst")
      else
        (umask 077; set -C; cat "$REPO/omp/config.defaults.yml" "$overlay" > "$dst")
      fi
    else
      (umask 077; set -C; cat "$REPO/omp/config.defaults.yml" > "$dst")
    fi
  done
}

# The picker can read its artwork in place. Skwd needs a regular file inside
# the library: it canonicalizes paths and indexes them relative to that root.
install_tide() {
  local data="$DATA/noctalia-app-picker" name="zero-two-water-tide.mp4"
  local library="$HOME/Pictures/Wallpapers/Anime"
  if [[ ! -e $data && ! -L $data ]]; then
    link "$REPO" local/share/noctalia-app-picker "$data"
  fi
  if [[ ! -e $library/$name && ! -L $library/$name ]]; then
    echo "seed  $library/$name"
    $DRY && return
    mkdir -p "$library"
    (
      tmp="$(mktemp "$library/.tide.XXXXXXXX")"
      trap 'rm -f -- "$tmp"' EXIT
      cp "$REPO/assets/wallpapers/$name" "$tmp"
      mv -nT "$tmp" "$library/$name"
    )
  fi
}

install_desktop() {

# ── Public core ────────────────────────────────────────────────────────────
while IFS= read -r -d '' f; do
  case "$f" in
    config/worktrunk/config.toml.example|config/quickshell/*|config/hypr/scripts/pc-fans/*|config/tern/plugins/swarm-board/*|config/tern/plugins/tg-post/*) continue ;;
  esac
  link "$REPO" "$f" "$CONFIG/${f#config/}"
done < <(list_repo_files "$REPO" config)

if [[ -d "$REPO/config/quickshell" ]]; then
  link "$REPO" "config/quickshell" "$CONFIG/quickshell"
fi
if [[ -d "$REPO/config/hypr/scripts/pc-fans" ]]; then
  link "$REPO" "config/hypr/scripts/pc-fans" "$CONFIG/hypr/scripts/pc-fans"
fi
if [[ -d "$REPO/config/tern/plugins/swarm-board" ]]; then
  link "$REPO" "config/tern/plugins/swarm-board" "$CONFIG/tern/plugins/swarm-board"
fi
if [[ -d "$REPO/config/tern/plugins/tg-post" ]]; then
  link "$REPO" "config/tern/plugins/tg-post" "$CONFIG/tern/plugins/tg-post"
fi
if [[ -d "$REPO/tools/tern-wt-flow/tern-plugin" ]]; then
  legacy_wt_flow_path="$CONFIG/tern/plugins/wt-flow.path"
  if [[ -f $legacy_wt_flow_path && ! -L $legacy_wt_flow_path ]] && [[ $(<"$legacy_wt_flow_path") == */tern-wt-flow/tern-plugin ]]; then
    if $DRY; then
      echo "rm    $legacy_wt_flow_path (migrated to symlink)"
    else
      rm -f "$legacy_wt_flow_path"
      echo "rm    $legacy_wt_flow_path"
    fi
  fi
  link "$REPO" "tools/tern-wt-flow/tern-plugin" "$CONFIG/tern/plugins/wt-flow"
fi
if [[ -f "$REPO/tools/tern-wt-flow/bin/tern-wt-flow" ]]; then
  link "$REPO" "tools/tern-wt-flow/bin/tern-wt-flow" "$HOME/.local/bin/tern-wt-flow"
fi

while IFS= read -r -d '' u; do
  link "$REPO" "$u" "$CONFIG/$u"
done < <(list_repo_files "$REPO" systemd/user)

while IFS= read -r -d '' n; do
  link "$REPO" "$n" "$HOME/.${n}"
done < <(list_repo_files "$REPO" nv)

for b in "$REPO"/local/bin/*; do
  [[ -e $b ]] && link "$REPO" "local/bin/$(basename "$b")" "$HOME/.local/bin/$(basename "$b")"
done

install_tide

if [[ -d "$REPO/local/share/icons/Dot-Dark" ]]; then
  link "$REPO" "local/share/icons/Dot-Dark" "$HOME/.local/share/icons/Dot-Dark"
  link "$REPO" "local/share/icons/Dot-Dark" "$HOME/.icons/Dot-Dark"
fi

}

if $AGENTS_ONLY; then
  if $PEER_ONLY; then echo "choose one install scope" >&2; exit 2; fi
  # No process management, desktop files, agent credentials or writable defaults.
  while IFS= read -r -d '' f; do
    link "$REPO" "$f" "$CONFIG/${f#config/}"
  done < <(list_repo_files "$REPO" config/agents)
else
  install_peer
  if $PEER_ONLY; then exit 0; fi
  install_desktop
fi

for f in omp/lsp.json; do
  [[ -e "$REPO/$f" ]] && link "$REPO" "$f" "$HOME/.omp/agent/${f#omp/}"
done
if ! $AGENTS_ONLY && [[ -d "$REPO/omp/herdr-local-files" ]]; then
  link "$REPO" "omp/herdr-local-files" "$HOME/.local/share/omp/herdr-local-files"
fi
while IFS= read -r -d '' f; do
  link "$REPO" "$f" "$HOME/.omp/agent/${f#omp/}"
done < <(list_repo_files "$REPO" omp/commands)
while IFS= read -r -d '' f; do
  link "$REPO" "$f" "$HOME/.omp/agent/${f#omp/}"
done < <(list_repo_files "$REPO" omp/hooks)
while IFS= read -r -d '' f; do
  link "$REPO" "$f" "$HOME/.omp/agent/${f#omp/}"
done < <(list_repo_files "$REPO" omp/rules)
while IFS= read -r -d '' f; do
  [[ $f == omp/skills/tern-agy/* ]] && continue
  link "$REPO" "$f" "$HOME/.omp/agent/${f#omp/}"
done < <(list_repo_files "$REPO" omp/skills)
while IFS= read -r -d '' f; do
  [[ $f == agents/skills/tern-peer/* ]] && continue
  link "$REPO" "$f" "$HOME/.agents/${f#agents/}"
done < <(list_repo_files "$REPO" agents/skills)
prune_dup_gemini_skill tern-android-deploy
prune_dup_gemini_skill ui-craft
prune_retired_omp_assets
prune_retired_agents_skill repo-deep-audit
if [[ -f "$REPO/tools/omp-lab/lab" ]]; then
  link "$REPO" "tools/omp-lab/lab" "$HOME/.local/bin/lab"
fi
if [[ -f "$REPO/tools/web-scout/bin/scout" ]]; then
  link "$REPO" "tools/web-scout/bin/scout" "$HOME/.local/bin/scout"
fi
for rule in verdict-first.md multipart-answer.md; do
  link "$REPO" "omp/rules/$rule" "$HOME/.gemini/config/rules/$rule"
done

# ── Optional private overlay ───────────────────────────────────────────────
WT_LOCAL=""
if $USE_PRIVATE && [[ -d "$PRIVATE_DIR" ]]; then
  echo "overlay: $PRIVATE_DIR"
  while IFS= read -r -d '' f; do
    if $AGENTS_ONLY && [[ $f != config/agents/* ]]; then continue; fi
    case "$f" in
      config/worktrunk/config.local.toml)
        WT_LOCAL="$PRIVATE_DIR/$f"
        continue
        ;;
      config/agents/*.example|config/worktrunk/*.example) continue ;;
    esac
    link "$PRIVATE_DIR" "$f" "$CONFIG/${f#config/}"
  done < <(list_repo_files "$PRIVATE_DIR" config)
  while IFS= read -r -d '' u; do
    $AGENTS_ONLY && continue
    link "$PRIVATE_DIR" "$u" "$CONFIG/$u"
  done < <(list_repo_files "$PRIVATE_DIR" systemd/user)
  while IFS= read -r -d '' f; do
    link "$PRIVATE_DIR" "$f" "$HOME/.agents/${f#agents/}"
  done < <(list_repo_files "$PRIVATE_DIR" agents/skills)
  [[ -e "$PRIVATE_DIR/gemini/GEMINI.md" ]] && link "$PRIVATE_DIR" "gemini/GEMINI.md" "$HOME/.gemini/GEMINI.md"
  while IFS= read -r -d '' f; do
    link "$PRIVATE_DIR" "$f" "$HOME/.gemini/${f#gemini/}"
  done < <(list_repo_files "$PRIVATE_DIR" gemini/config)
  while IFS= read -r -d '' f; do
    [[ $f == omp/config.yml ]] && continue
    link "$PRIVATE_DIR" "$f" "$HOME/.omp/agent/${f#omp/}"
  done < <(list_repo_files "$PRIVATE_DIR" omp)
  if [[ -f $PRIVATE_DIR/local/bin/omp-bridge ]]; then
    link "$PRIVATE_DIR" local/bin/omp-bridge "$HOME/.local/bin/omp-bridge"
  fi
  if [[ -f $PRIVATE_DIR/agents/skills/presenting/scripts/doc_diagram.py ]]; then
    link "$PRIVATE_DIR" agents/skills/presenting/scripts/doc_diagram.py "$HOME/.local/bin/doc-diagram"
  fi
  if [[ -f $PRIVATE_DIR/agents/skills/presenting/scripts/org_export.py ]]; then
    link "$PRIVATE_DIR" agents/skills/presenting/scripts/org_export.py "$HOME/.local/bin/org-export"
  fi
  if ! $AGENTS_ONLY; then
    if [[ -f "$PRIVATE_DIR/atuin/config.toml" ]]; then
      if [[ -f "$HOME/.atuin/config.toml" && ! -L "$HOME/.atuin/config.toml" ]]; then
        if cmp -s "$HOME/.atuin/config.toml" "$PRIVATE_DIR/atuin/config.toml"; then
          if $DRY; then
            echo "adopt $HOME/.atuin/config.toml -> $PRIVATE_DIR/atuin/config.toml"
          else
            ln -sfn "$PRIVATE_DIR/atuin/config.toml" "$HOME/.atuin/config.toml"
            echo "adopt $HOME/.atuin/config.toml"
          fi
        else
          bak="$HOME/.atuin/config.toml.bak.phase2"
          if [[ -e "$bak" || -L "$bak" ]]; then
            ts="$(date -u +%Y%m%dT%H%M%SZ)"
            bak="$HOME/.atuin/config.toml.bak.$ts"
            n=1
            while [[ -e "$bak" || -L "$bak" ]]; do
              bak="$HOME/.atuin/config.toml.bak.$ts.$n"
              n=$((n + 1))
            done
          fi
          if $DRY; then
            echo "backup $HOME/.atuin/config.toml -> $bak"
            echo "link  $HOME/.atuin/config.toml -> $PRIVATE_DIR/atuin/config.toml"
          else
            cp -a "$HOME/.atuin/config.toml" "$bak"
            echo "backup $HOME/.atuin/config.toml -> $bak"
            rm -f "$HOME/.atuin/config.toml"
            link "$PRIVATE_DIR" "atuin/config.toml" "$HOME/.atuin/config.toml"
          fi
        fi
      else
        link "$PRIVATE_DIR" "atuin/config.toml" "$HOME/.atuin/config.toml"
      fi
    fi
    if [[ -d "$PRIVATE_DIR/atuin/themes" ]]; then
      for theme in "$PRIVATE_DIR"/atuin/themes/*.toml; do
        [[ -f "$theme" ]] || continue
        link "$PRIVATE_DIR" "atuin/themes/$(basename "$theme")" "$HOME/.atuin/themes/$(basename "$theme")"
      done
    fi
  fi
  diagnostics="$PRIVATE_DIR/config/agents/config_diagnostics.py"
  if ! $DRY && [[ -f $diagnostics && -e $PRIVATE_DIR/.git ]]; then
    if ! python3 -B "$diagnostics" --home "$HOME" --config-home "$CONFIG" --check-drift "$PRIVATE_DIR" --human; then
      echo "WARN  agent profile differs from source; local settings preserved" >&2
      if $AGENTS_ONLY; then exit 1; fi
    fi
  fi
fi
if $AGENTS_ONLY; then exit 0; fi

# ── Merge Worktrunk config.toml (base + optional local overlay) ────────────
WT_BASE="$REPO/config/worktrunk/config.toml.example"
WT_OUT="$CONFIG/worktrunk/config.toml"
if [[ -f "$WT_BASE" ]]; then
  if $DRY; then
    echo "merge $WT_OUT <- $WT_BASE${WT_LOCAL:+ + $WT_LOCAL}"
  else
    mkdir -p "$(dirname "$WT_OUT")"
    python3 - "$WT_BASE" "${WT_LOCAL:-}" "$WT_OUT.tmp" <<'PYEOF'
from pathlib import Path
import re, sys, tomllib

base_p, local_p, out_p = sys.argv[1], sys.argv[2], sys.argv[3]

def parse_sections(text: str):
    """Split TOML into ordered (header, lines) preserving comments; header='' for root."""
    sections = []
    header = ""
    buf = []
    for line in text.splitlines():
        m = re.match(r"^\s*(\[[^\]]+\])\s*$", line)
        if m:
            sections.append((header, buf))
            header = m.group(1)
            buf = []
        else:
            buf.append(line)
    sections.append((header, buf))
    return sections

def kv_key(line: str):
    m = re.match(r"^\s*([A-Za-z0-9_-]+)\s*=", line)
    return m.group(1) if m else None

def merge_toml(base_text: str, local_text: str) -> str:
    order = []
    sec_map = {}
    for hdr, lines in parse_sections(base_text):
        if hdr not in sec_map:
            order.append(hdr)
            sec_map[hdr] = []
        sec_map[hdr].extend(lines)
    if local_text:
        for hdr, lines in parse_sections(local_text):
            if hdr not in sec_map:
                order.append(hdr)
                sec_map[hdr] = list(lines)
                continue
            local_keys = {kv_key(l) for l in lines if kv_key(l)}
            kept = [l for l in sec_map[hdr] if kv_key(l) not in local_keys]
            sec_map[hdr] = kept + ["# -- private overlay --"] + list(lines)
    out = ["# GENERATED by .dotfiles/install.sh — edit base or dotfiles-private/config/worktrunk/config.local.toml"]
    for hdr in order:
        if hdr:
            out.append("")
            out.append(hdr)
        out.extend(sec_map[hdr])
    return "\n".join(out).rstrip() + "\n"

base_text = Path(base_p).read_text(encoding="utf-8")
local_text = Path(local_p).read_text(encoding="utf-8") if local_p and Path(local_p).is_file() else ""
merged = merge_toml(base_text, local_text)
tomllib.loads(merged)  # fail-closed syntax validation
Path(out_p).write_text(merged, encoding="utf-8")
PYEOF
    mv "$WT_OUT.tmp" "$WT_OUT"
    echo "merge $WT_OUT"
  fi
fi

$DRY && exit 0
if command -v systemctl >/dev/null 2>&1; then
  systemctl --user daemon-reload || true
fi
