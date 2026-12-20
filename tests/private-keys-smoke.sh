#!/usr/bin/env bash
set -euo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
command -v fish >/dev/null 2>&1 || { echo "skip: fish not installed"; exit 0; }
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/dotfiles-private/keys"
printf 'dummy-deepseek-val\n' > "$TMP/dotfiles-private/keys/deepseek"
out="$(XDG_CONFIG_HOME="$TMP" fish -c "source '$REPO/config/fish/conf.d/api-keys.fish'; echo \$DEEPSEEK_API_KEY")"
test "$out" = "dummy-deepseek-val"
echo "private-keys-smoke: OK"
