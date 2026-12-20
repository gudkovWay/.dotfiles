#!/usr/bin/env bash
set -euo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
HOME="$TMP/h" XDG_CONFIG_HOME="$TMP/config" "$REPO/install.sh" --dry-run --no-private >/dev/null
HOME="$TMP/h" XDG_CONFIG_HOME="$TMP/config" "$REPO/install.sh" --no-private >/dev/null
test -f "$TMP/config/worktrunk/config.toml"
test -L "$TMP/config/worktrunk/projects/guarded-run"
test -L "$TMP/config/worktrunk/projects/resource_guard.py"
test -L "$TMP/config/systemd/user/night-mode.service"
test -L "$TMP/config/systemd/user/skwd-walld.service.d/10-memory.conf"
test -L "$TMP/h/.nv/nvidia-application-profiles-rc.d/20-skwd-wall-no-load-monitor"
test ! -e "$TMP/config/user/night-mode.service"
# Test overlay systemd/user destination too
mkdir -p "$TMP/priv/systemd/user/sample.service.d"
printf '[Service]\n' > "$TMP/priv/systemd/user/sample.service.d/10-test.conf"
HOME="$TMP/h" XDG_CONFIG_HOME="$TMP/config" DOTFILES_PRIVATE="$TMP/priv" "$REPO/install.sh" >/dev/null
test -L "$TMP/config/systemd/user/sample.service.d/10-test.conf"
test ! -e "$TMP/config/user/sample.service.d/10-test.conf"
echo "install-smoke: OK"
