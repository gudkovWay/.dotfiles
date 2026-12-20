#!/usr/bin/env bash
# Idempotent symlink installer for public `.dotfiles` + optional `dotfiles-private` overlay.
# Never overwrites a regular file (prints WARN unless --adopt matches byte-for-byte).
# Merges worktrunk `config.toml.example` + private `config.local.toml` into `~/.config/worktrunk/config.toml`.
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG="${XDG_CONFIG_HOME:-$HOME/.config}"
PRIVATE_DIR="${DOTFILES_PRIVATE:-$CONFIG/dotfiles-private}"
if [[ ! -d $PRIVATE_DIR && -d "$(dirname "$REPO")/dotfiles-private" ]]; then
  PRIVATE_DIR="$(dirname "$REPO")/dotfiles-private"
fi

DRY=false
ADOPT=false
USE_PRIVATE=true
for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY=true ;;
    --adopt) ADOPT=true ;;
    --no-private) USE_PRIVATE=false ;;
    *) echo "usage: install.sh [--dry-run] [--adopt] [--no-private]" >&2; exit 2 ;;
  esac
done

link() {  # link <base_dir> <rel_path> <dst>
  local src="$1/$2" dst="$3"
  if [[ ! -e $src && ! -L $src ]]; then
    echo "skip  $2"
    return
  fi
  if [[ -e $dst && ! -L $dst ]]; then
    if $ADOPT && [[ -f $src && -f $dst ]] && cmp -s "$src" "$dst"; then
      $DRY && { echo "adopt $dst -> $src"; return; }
      rm "$dst"
      mkdir -p "$(dirname "$dst")"
      ln -s "$src" "$dst"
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

list_repo_files() {
  local base="$1" prefix="$2"
  if git -C "$base" rev-parse --git-dir >/dev/null 2>&1; then
    git -C "$base" ls-files -z -- "$prefix"
  elif [[ -d "$base/$prefix" ]]; then
    find "$base/$prefix" -type f -print0 | sed -z "s|^$base/||"
  fi
}

# ── Public core ────────────────────────────────────────────────────────────
while IFS= read -r -d '' f; do
  case "$f" in
    config/worktrunk/config.toml.example) continue ;;
  esac
  link "$REPO" "$f" "$CONFIG/${f#config/}"
done < <(list_repo_files "$REPO" config)

while IFS= read -r -d '' u; do
  link "$REPO" "$u" "$CONFIG/$u"
done < <(list_repo_files "$REPO" systemd/user)

while IFS= read -r -d '' n; do
  link "$REPO" "$n" "$HOME/.${n}"
done < <(list_repo_files "$REPO" nv)

for b in "$REPO"/local/bin/*; do
  [[ -e $b ]] && link "$REPO" "local/bin/$(basename "$b")" "$HOME/.local/bin/$(basename "$b")"
done

if [[ -d "$REPO/local/share/icons/Dot-Dark" ]]; then
  link "$REPO" "local/share/icons/Dot-Dark" "$HOME/.local/share/icons/Dot-Dark"
  link "$REPO" "local/share/icons/Dot-Dark" "$HOME/.icons/Dot-Dark"
fi

for f in omp/lsp.json; do
  [[ -e "$REPO/$f" ]] && link "$REPO" "$f" "$HOME/.omp/agent/${f#omp/}"
done
[[ -d "$REPO/omp/herdr-local-files" ]] && link "$REPO" "omp/herdr-local-files" "$HOME/.local/share/omp/herdr-local-files"
while IFS= read -r -d '' f; do
  link "$REPO" "$f" "$HOME/.omp/agent/${f#omp/}"
done < <(list_repo_files "$REPO" omp/hooks)
while IFS= read -r -d '' f; do
  link "$REPO" "$f" "$HOME/.omp/agent/${f#omp/}"
done < <(list_repo_files "$REPO" omp/rules)
while IFS= read -r -d '' f; do
  link "$REPO" "$f" "$HOME/.omp/agent/${f#omp/}"
done < <(list_repo_files "$REPO" omp/skills)
while IFS= read -r -d '' f; do
  link "$REPO" "$f" "$HOME/.omp/agent/${f#omp/}"
done < <(list_repo_files "$REPO" omp/skill-bundles)
while IFS= read -r -d '' f; do
  link "$REPO" "$f" "$HOME/.agents/${f#agents/}"
done < <(list_repo_files "$REPO" agents/skills)

# ── Optional private overlay ───────────────────────────────────────────────
WT_LOCAL=""
if $USE_PRIVATE && [[ -d "$PRIVATE_DIR" ]]; then
  echo "overlay: $PRIVATE_DIR"
  while IFS= read -r -d '' f; do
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
    link "$PRIVATE_DIR" "$f" "$HOME/.omp/agent/${f#omp/}"
  done < <(list_repo_files "$PRIVATE_DIR" omp)
fi

# ── Merge Worktrunk config.toml (base + optional local overlay) ────────────
WT_BASE="$REPO/config/worktrunk/config.toml.example"
WT_OUT="$CONFIG/worktrunk/config.toml"
if [[ -f "$WT_BASE" ]]; then
  if $DRY; then
    echo "merge $WT_OUT <- $WT_BASE${WT_LOCAL:+ + $WT_LOCAL}"
  else
    mkdir -p "$(dirname "$WT_OUT")"
    {
      echo "# GENERATED by .dotfiles/install.sh — edit base or dotfiles-private/config/worktrunk/config.local.toml"
      cat "$WT_BASE"
      if [[ -n "$WT_LOCAL" && -f "$WT_LOCAL" ]]; then
        printf "\n# ── Private overlay (%s) ──\n" "$WT_LOCAL"
        cat "$WT_LOCAL"
      fi
    } > "$WT_OUT.tmp"
    mv "$WT_OUT.tmp" "$WT_OUT"
    echo "merge $WT_OUT"
  fi
fi

$DRY && exit 0
if command -v systemctl >/dev/null 2>&1; then
  systemctl --user daemon-reload || true
fi
