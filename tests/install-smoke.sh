#!/usr/bin/env bash
set -euo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
# Never reload the owner's services during a disposable install.
export DBUS_SESSION_BUS_ADDRESS="unix:path=$TMP/no-user-bus"
HOME="$TMP/h" XDG_CONFIG_HOME="$TMP/config" "$REPO/install.sh" --dry-run --no-private >/dev/null
HOME="$TMP/h" XDG_CONFIG_HOME="$TMP/config" "$REPO/install.sh" --no-private >/dev/null
test -f "$TMP/config/worktrunk/config.toml"
test -L "$TMP/config/worktrunk/projects/guarded-run"
test -L "$TMP/config/worktrunk/projects/resource_guard.py"
test -L "$TMP/config/worktrunk/projects/history-hygiene"
test -x "$TMP/config/worktrunk/projects/history-hygiene"
test -L "$TMP/config/worktrunk/projects/stop-worktree-dev"
test -x "$TMP/config/worktrunk/projects/stop-worktree-dev"
test -L "$TMP/config/hypr/scripts/apps-open.py"
test -L "$TMP/config/hypr/scripts/app_picker_overlay.py"
test -L "$TMP/config/tern/plugins/tg-post"
test -f "$TMP/config/tern/plugins/tg-post/plugin.toml"
test -f "$TMP/config/tern/plugins/tg-post/host.luau"
test -f "$TMP/config/tern/plugins/tg-post/tg-post.css"
! grep -Fq 'var(--code-bg)' "$TMP/config/tern/plugins/tg-post/tg-post.css"
test -L "$TMP/config/systemd/user/night-mode.service"
test -L "$TMP/config/systemd/user/skwd-walld.service.d/10-memory.conf"
test -L "$TMP/config/ayugram-stealth/design.json"
test -L "$TMP/h/.local/bin/ayugram-launch"
test -L "$TMP/h/.local/bin/agy"
test -L "$TMP/h/.nv/nvidia-application-profiles-rc.d/20-skwd-wall-no-load-monitor"
test ! -e "$TMP/config/user/night-mode.service"
agent="$TMP/h/.omp/agent"
test "$agent/extensions/agy/index.js" -ef "$REPO/omp/extensions/agy/index.js"
test "$agent/extensions/agy/runner.py" -ef "$REPO/omp/extensions/agy/runner.py"
test -L "$TMP/h/.gemini/config/skills/tern-peer"
test "$TMP/h/.agents/skills/tern-peer/SKILL.md" -ef "$TMP/h/.gemini/config/skills/tern-peer/SKILL.md"
test "$TMP/h/.agents/skills/tern-android-deploy/SKILL.md" -ef "$REPO/agents/skills/tern-android-deploy/SKILL.md"
test -L "$TMP/h/.gemini/config/skills/tern-android-deploy"
test "$TMP/h/.agents/skills/tern-android-deploy/SKILL.md" -ef "$TMP/h/.gemini/config/skills/tern-android-deploy/SKILL.md"
for rule in verdict-first.md multipart-answer.md; do
  test -L "$TMP/h/.gemini/config/rules/$rule"
  test "$TMP/h/.gemini/config/rules/$rule" -ef "$REPO/omp/rules/$rule"
done
test "$TMP/h/.agents/skills/ui-craft/SKILL.md" -ef "$REPO/agents/skills/ui-craft/SKILL.md"
for ref in contexts.md foundations.md web.md native.md redesign-and-recovery.md concept-packs.md knowledge.md; do
  test "$TMP/h/.agents/skills/ui-craft/references/$ref" -ef "$REPO/agents/skills/ui-craft/references/$ref"
done
test -x "$TMP/h/.agents/skills/ui-craft/scripts/ui-check.mjs"
test "$TMP/h/.agents/skills/ui-craft/scripts/ui-check.mjs" -ef "$REPO/agents/skills/ui-craft/scripts/ui-check.mjs"
test -x "$TMP/h/.agents/skills/ui-craft/scripts/refero-query.py"
test "$TMP/h/.agents/skills/ui-craft/scripts/refero-query.py" -ef "$REPO/agents/skills/ui-craft/scripts/refero-query.py"
test -x "$TMP/h/.agents/skills/ui-craft/scripts/build-design-index.py"
test "$TMP/h/.agents/skills/ui-craft/scripts/build-design-index.py" -ef "$REPO/agents/skills/ui-craft/scripts/build-design-index.py"
test "$agent/rules/frontend-design-flow.md" -ef "$REPO/omp/rules/frontend-design-flow.md"
test "$agent/tests/tern-agy.native.test.mjs" -ef "$REPO/omp/tests/tern-agy.native.test.mjs"
test "$(cat "$TMP/config/tern/plugins/omp-agy-peer.path")/window.luau" -ef "$REPO/omp/skills/tern-agy/bridge/window.luau"
for cmd in peer peer.list peer.ensure peer.read peer.ask peer.wait peer.context; do
  test -x "$TMP/h/.local/bin/$cmd"
  test "$TMP/h/.local/bin/$cmd" -ef "$agent/skills/tern-agy/scripts/api.mjs"
done
test ! -L "$agent/config.yml" && test ! -L "$agent/.env"
cmp "$agent/config.yml" "$REPO/omp/config.defaults.yml"
cmp "$agent/.env" "$REPO/omp/.env.example"
test "$(stat -c %a "$agent/.env")" = 600
printf 'tier:\n  openai: flex\n' > "$agent/config.yml"
printf 'PI_AGY_PATH=/custom/agy\n' > "$agent/.env"
HOME="$TMP/h" XDG_CONFIG_HOME="$TMP/config" "$REPO/install.sh" --peer-only --no-private >/dev/null
grep -qx '  openai: flex' "$agent/config.yml"
grep -qx 'PI_AGY_PATH=/custom/agy' "$agent/.env"
mkdir -p "$TMP/priv/omp"
printf 'skills:\n  manualSkills: [sample]\n' > "$TMP/priv/omp/config.yml"
HOME="$TMP/peer" XDG_CONFIG_HOME="$TMP/peer-config" DOTFILES_PRIVATE="$TMP/priv" "$REPO/install.sh" --peer-only >/dev/null
grep -qx '  openai: default' "$TMP/peer/.omp/agent/config.yml"
grep -Fqx '  manualSkills: [sample]' "$TMP/peer/.omp/agent/config.yml"
test ! -e "$TMP/peer-config/worktrunk/config.toml"
test ! -e "$TMP/peer-config/hypr"
# Agent-only installation is safe for a host with a running desktop.
mkdir -p "$TMP/priv/local/bin" "$TMP/skills/.omp/agent" "$TMP/priv/agents/skills/example"
printf 'managed\n' > "$TMP/priv/local/bin/omp-bridge"
printf 'shared\n' > "$TMP/priv/agents/skills/example/SKILL.md"
printf 'personal\n' > "$TMP/skills/.omp/agent/config.yml"
HOME="$TMP/skills" XDG_CONFIG_HOME="$TMP/agent-config" DOTFILES_PRIVATE="$TMP/priv" "$REPO/install.sh" --agents-only >/dev/null
test "$TMP/skills/.local/bin/omp-bridge" -ef "$TMP/priv/local/bin/omp-bridge"
test "$TMP/skills/.agents/skills/example/SKILL.md" -ef "$TMP/priv/agents/skills/example/SKILL.md"
test -L "$TMP/skills/.agents/skills/ui-craft/SKILL.md"
test -L "$TMP/skills/.gemini/config/rules/verdict-first.md"
test -L "$TMP/skills/.gemini/config/rules/multipart-answer.md"
grep -qx personal "$TMP/skills/.omp/agent/config.yml"
test ! -e "$TMP/agent-config/hypr"
test ! -e "$TMP/agent-config/worktrunk/config.toml"
test ! -e "$TMP/agent-config/systemd"

# Test overlay systemd/user destination and TOML [aliases] dedup merge
mkdir -p "$TMP/priv/systemd/user/sample.service.d" "$TMP/priv/config/worktrunk"
printf '[Service]\n' > "$TMP/priv/systemd/user/sample.service.d/10-test.conf"
printf '[aliases]\ncleanup = "python3 /opt/custom/cleanup {{ args }}"\nfoo = "echo ok"\n\n[projects."example/repo"]\nworktree-path = "{{ repo_path }}/.wt/{{ branch }}"\n' > "$TMP/priv/config/worktrunk/config.local.toml"
HOME="$TMP/h" XDG_CONFIG_HOME="$TMP/config" DOTFILES_PRIVATE="$TMP/priv" "$REPO/install.sh" >/dev/null
test -L "$TMP/config/systemd/user/sample.service.d/10-test.conf"
test ! -e "$TMP/config/user/sample.service.d/10-test.conf"
python3 -c "import tomllib, sys; d = tomllib.load(open('$TMP/config/worktrunk/config.toml', 'rb')); assert d['aliases']['cleanup'].startswith('python3 /opt/custom/'); assert d['aliases']['foo'] == 'echo ok'; assert 'deps' in d['aliases']; assert 'squash' in d['aliases']; assert 'history-hygiene' in d['pre-merge']; assert 'stop-dev' in d['pre-remove']; assert '\"{{' not in d['pre-remove']['stop-dev'] and '\"{{' not in d['pre-merge']['history-hygiene']"
echo "install-smoke: OK"
