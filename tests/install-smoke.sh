#!/usr/bin/env bash
set -euo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
# Never reload the owner's services during a disposable install.
export DBUS_SESSION_BUS_ADDRESS="unix:path=$TMP/no-user-bus"
export XDG_DATA_HOME="$TMP/data"
tide="$XDG_DATA_HOME/noctalia-app-picker"
movie="$TMP/h/Pictures/Wallpapers/Anime/zero-two-water-tide.mp4"
mkdir -p "$TMP/config/tern/plugins" "$TMP/h/.gemini/config/skills" "$TMP/h/.omp/agent/rules" "$TMP/h/.omp/agent/skills/design-taste-frontend/references" "$TMP/h/.agents/skills/repo-deep-audit/references" "$TMP/h/.agents/skills/repo-deep-audit/scripts"
printf '/tmp/legacy/tern-wt-flow/tern-plugin\n' > "$TMP/config/tern/plugins/wt-flow.path"
# Legacy duplicate ~/.gemini/config/skills symlinks should be pruned on real install, preserved on --dry-run.
for dup in tern-peer tern-android-deploy ui-craft; do
  ln -s "$REPO/agents/skills/$dup" "$TMP/h/.gemini/config/skills/$dup"
done
# Retired OMP assets should be pruned on real install, preserved on --dry-run.
ln -s "$REPO/omp/rules/frontend-design-flow.md" "$TMP/h/.omp/agent/rules/frontend-design-flow.md"
ln -s "$TMP/retired/omp/rules/local-linux-keyboard-ui.md" "$TMP/h/.omp/agent/rules/local-linux-keyboard-ui.md"
ln -s "$REPO/omp/skills/design-taste-frontend/SKILL.md" "$TMP/h/.omp/agent/skills/design-taste-frontend/SKILL.md"
ln -s "$REPO/omp/skills/design-taste-frontend/references/app-screens.md" "$TMP/h/.omp/agent/skills/design-taste-frontend/references/app-screens.md"
# Retired ~/.agents/skills/repo-deep-audit real dir with managed symlinks: preserved on --dry-run, pruned on real install.
ln -s "$REPO/agents/skills/repo-deep-audit/SKILL.md" "$TMP/h/.agents/skills/repo-deep-audit/SKILL.md"
ln -s "$REPO/agents/skills/repo-deep-audit/references/prompts.md" "$TMP/h/.agents/skills/repo-deep-audit/references/prompts.md"
ln -s "$REPO/agents/skills/repo-deep-audit/scripts/audit_workflow.py" "$TMP/h/.agents/skills/repo-deep-audit/scripts/audit_workflow.py"
HOME="$TMP/h" XDG_CONFIG_HOME="$TMP/config" "$REPO/install.sh" --dry-run --no-private >/dev/null
test -f "$TMP/config/tern/plugins/wt-flow.path"
for dup in tern-peer tern-android-deploy ui-craft; do
  test -L "$TMP/h/.gemini/config/skills/$dup"
done
test -L "$TMP/h/.omp/agent/rules/frontend-design-flow.md"
test -L "$TMP/h/.omp/agent/rules/local-linux-keyboard-ui.md"
test -L "$TMP/h/.omp/agent/skills/design-taste-frontend/SKILL.md"
test -L "$TMP/h/.agents/skills/repo-deep-audit/SKILL.md"
test -L "$TMP/h/.agents/skills/repo-deep-audit/references/prompts.md"
test -L "$TMP/h/.agents/skills/repo-deep-audit/scripts/audit_workflow.py"
test ! -e "$tide"
test ! -L "$tide"
test ! -e "$movie"
HOME="$TMP/h" XDG_CONFIG_HOME="$TMP/config" "$REPO/install.sh" --no-private >/dev/null
test ! -e "$TMP/config/tern/plugins/wt-flow.path"
test -L "$TMP/config/tern/plugins/wt-flow"
test "$TMP/config/tern/plugins/wt-flow/plugin.toml" -ef "$REPO/tools/tern-wt-flow/tern-plugin/plugin.toml"
test -L "$TMP/h/.local/bin/tern-wt-flow"
test -x "$TMP/h/.local/bin/tern-wt-flow"
test "$TMP/h/.local/bin/tern-wt-flow" -ef "$REPO/tools/tern-wt-flow/bin/tern-wt-flow"
test -L "$TMP/h/.local/bin/lab"
test -x "$TMP/h/.local/bin/lab"
test "$TMP/h/.local/bin/lab" -ef "$REPO/tools/omp-lab/lab"
test -L "$TMP/h/.local/bin/scout"
test -x "$TMP/h/.local/bin/scout"
test "$TMP/h/.local/bin/scout" -ef "$REPO/tools/web-scout/bin/scout"
test -f "$TMP/config/worktrunk/config.toml"
test -L "$TMP/config/worktrunk/projects/guarded-run"
test -L "$TMP/config/worktrunk/projects/resource_guard.py"
test -L "$TMP/config/worktrunk/projects/env-dispatch"
test -x "$TMP/config/worktrunk/projects/env-dispatch"
test -L "$TMP/config/worktrunk/projects/deps-dispatch"
test -x "$TMP/config/worktrunk/projects/deps-dispatch"
test -L "$TMP/config/worktrunk/projects/history-hygiene"
test -x "$TMP/config/worktrunk/projects/history-hygiene"
test -L "$TMP/config/worktrunk/projects/stop-worktree-dev"
test -x "$TMP/config/worktrunk/projects/stop-worktree-dev"
test -L "$TMP/config/hypr/scripts/apps-open.py"
test -L "$TMP/config/hypr/scripts/app_picker_overlay.py"
test "$TMP/config/hypr/scripts/app_picker_tide.py" -ef "$REPO/config/hypr/scripts/app_picker_tide.py"
test "$TMP/config/hypr/scripts/app_picker.frag" -ef "$REPO/config/hypr/scripts/app_picker.frag"
test "$tide/tide.png" -ef "$REPO/local/share/noctalia-app-picker/tide.png"
test "$tide/marks/so.stencil.tern.png" -ef "$REPO/local/share/noctalia-app-picker/marks/so.stencil.tern.png"
test -f "$movie"
test ! -L "$movie"
cmp "$movie" "$REPO/assets/wallpapers/zero-two-water-tide.mp4"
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
test -L "$TMP/h/.local/bin/tern-voice-dictate"
test -x "$TMP/h/.local/bin/tern-voice-dictate"
test "$TMP/h/.local/bin/tern-voice-dictate" -ef "$REPO/local/bin/tern-voice-dictate"
test -L "$TMP/h/.nv/nvidia-application-profiles-rc.d/20-skwd-wall-no-load-monitor"
test ! -e "$TMP/config/user/night-mode.service"
agent="$TMP/h/.omp/agent"
test "$agent/extensions/agy/index.js" -ef "$REPO/omp/extensions/agy/index.js"
test "$agent/extensions/agy/runner.py" -ef "$REPO/omp/extensions/agy/runner.py"
test "$TMP/h/.agents/skills/tern-peer/SKILL.md" -ef "$REPO/agents/skills/tern-peer/SKILL.md"
test "$TMP/h/.agents/skills/tern-android-deploy/SKILL.md" -ef "$REPO/agents/skills/tern-android-deploy/SKILL.md"
test "$TMP/h/.agents/skills/tern-release/SKILL.md" -ef "$REPO/agents/skills/tern-release/SKILL.md"
test "$TMP/config/worktrunk/projects/tern_release.py" -ef "$REPO/config/worktrunk/projects/tern_release.py"
test "$TMP/h/.agents/skills/ui-craft/SKILL.md" -ef "$REPO/agents/skills/ui-craft/SKILL.md"
test "$TMP/h/.agents/skills/web-research-fieldnotes/SKILL.md" -ef "$REPO/agents/skills/web-research-fieldnotes/SKILL.md"
test "$TMP/h/.agents/skills/craft-anything/SKILL.md" -ef "$REPO/agents/skills/craft-anything/SKILL.md"
test "$TMP/h/.agents/skills/craft-anything/references/recovery.md" -ef "$REPO/agents/skills/craft-anything/references/recovery.md"
test "$TMP/h/.agents/skills/reverse-engineer-anything/SKILL.md" -ef "$REPO/agents/skills/reverse-engineer-anything/SKILL.md"
test "$TMP/h/.agents/skills/reverse-engineer-anything/references/evidence-workflows.md" -ef "$REPO/agents/skills/reverse-engineer-anything/references/evidence-workflows.md"
test "$TMP/h/.agents/skills/ru-market-scout/SKILL.md" -ef "$REPO/agents/skills/ru-market-scout/SKILL.md"
for dup in tern-peer tern-android-deploy ui-craft; do
  test ! -e "$TMP/h/.gemini/config/skills/$dup"
  test ! -L "$TMP/h/.gemini/config/skills/$dup"
done
# Zero duplicate skill names across all discovery roots.
python3 - "$TMP/h" <<'PYEOF'
from pathlib import Path
import sys
home = Path(sys.argv[1])
seen = {}
for root in (home / ".agents/skills", home / ".omp/agent/skills", home / ".gemini/config/skills"):
    if not root.is_dir():
        continue
    for child in sorted(root.iterdir()):
        if child.is_dir() and (child / "SKILL.md").is_file():
            seen.setdefault(child.name, []).append(str(child))
dups = {k: v for k, v in seen.items() if len(v) > 1}
assert not dups, f"duplicate skill roots found: {dups}"
PYEOF
for rule in verdict-first.md multipart-answer.md; do
  test -L "$TMP/h/.gemini/config/rules/$rule"
  test "$TMP/h/.gemini/config/rules/$rule" -ef "$REPO/omp/rules/$rule"
done
# Every installed AGY rule must have a valid `trigger:` frontmatter key (and shared rules keep `alwaysApply: true`).
python3 - "$TMP/h/.gemini/config/rules" <<'PYEOF'
from pathlib import Path
import re, sys
rules_dir = Path(sys.argv[1])
valid_triggers = {"always_on", "model_decision", "glob", "manual"}
rules = sorted(rules_dir.glob("*.md"))
assert rules, "expected installed AGY rules"
for rule in rules:
    text = rule.read_text(encoding="utf-8")
    m = re.match(r"^---\n(.*?)\n---\n", text, re.S)
    assert m, f"{rule.name}: missing YAML frontmatter"
    fm = m.group(1)
    tm = re.search(r"^trigger:\s*(\S+)\s*$", fm, re.M)
    assert tm and tm.group(1) in valid_triggers, f"{rule.name}: invalid or missing trigger in frontmatter"
    assert re.search(r"^alwaysApply:\s*true\s*$", fm, re.M), f"{rule.name}: missing alwaysApply: true"
PYEOF
for ref in contexts.md foundations.md web.md native.md native-concepts.md ux-review.md redesign-and-recovery.md concept-packs.md knowledge.md; do
  test "$TMP/h/.agents/skills/ui-craft/references/$ref" -ef "$REPO/agents/skills/ui-craft/references/$ref"
done
for ref in fetch-ladder.md exa-playbook.md deep-research.md attribution.md claim-triage.md capability-layers.md; do
  test "$TMP/h/.agents/skills/web-research-fieldnotes/references/$ref" -ef "$REPO/agents/skills/web-research-fieldnotes/references/$ref"
done
test -x "$TMP/h/.agents/skills/ui-craft/scripts/ui-check.mjs"
test "$TMP/h/.agents/skills/ui-craft/scripts/ui-check.mjs" -ef "$REPO/agents/skills/ui-craft/scripts/ui-check.mjs"
test -x "$TMP/h/.agents/skills/ui-craft/scripts/refero-query.py"
test "$TMP/h/.agents/skills/ui-craft/scripts/refero-query.py" -ef "$REPO/agents/skills/ui-craft/scripts/refero-query.py"
test -x "$TMP/h/.agents/skills/ui-craft/scripts/build-design-index.py"
test "$TMP/h/.agents/skills/ui-craft/scripts/build-design-index.py" -ef "$REPO/agents/skills/ui-craft/scripts/build-design-index.py"
test ! -e "$agent/rules/frontend-design-flow.md"
test ! -L "$agent/rules/frontend-design-flow.md"
test ! -e "$agent/rules/local-linux-keyboard-ui.md"
test ! -L "$agent/rules/local-linux-keyboard-ui.md"
test ! -e "$agent/skills/design-taste-frontend"
test ! -L "$agent/skills/design-taste-frontend"
test ! -e "$TMP/h/.agents/skills/repo-deep-audit"
test ! -L "$TMP/h/.agents/skills/repo-deep-audit"
test "$agent/commands/ux-review.md" -ef "$REPO/omp/commands/ux-review.md"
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
test ! -e "$TMP/peer/Pictures"
# Agent-only installation is safe for a host with a running desktop.
mkdir -p "$TMP/priv/local/bin" "$TMP/skills/.omp/agent" "$TMP/priv/agents/skills/example" "$TMP/priv/agents/skills/deep-analysis" \
  "$TMP/skills/.agents/skills/repo-deep-audit/references" "$TMP/skills/.agents/skills/repo-deep-audit/scripts" "$TMP/skills/.agents/skills/repo-deep-audit/empty-sub"
printf 'managed\n' > "$TMP/priv/local/bin/omp-bridge"
printf 'shared\n' > "$TMP/priv/agents/skills/example/SKILL.md"
printf -- '---\nname: deep-analysis\n---\n' > "$TMP/priv/agents/skills/deep-analysis/SKILL.md"
printf 'personal\n' > "$TMP/skills/.omp/agent/config.yml"
# Pre-populate retired repo-deep-audit dir with managed symlinks (public + private),
# an unmanaged symlink, and regular user files to verify safe rmdir-only pruning.
printf 'external\n' > "$TMP/external-note.md"
ln -s "$REPO/agents/skills/repo-deep-audit/SKILL.md" "$TMP/skills/.agents/skills/repo-deep-audit/SKILL.md"
ln -s "$TMP/priv/agents/skills/repo-deep-audit/references/prompts.md" "$TMP/skills/.agents/skills/repo-deep-audit/references/prompts.md"
ln -s "$REPO/agents/skills/repo-deep-audit/scripts/audit_workflow.py" "$TMP/skills/.agents/skills/repo-deep-audit/scripts/audit_workflow.py"
ln -s "$REPO/agents/skills/repo-deep-audit/empty-sub/retired.md" "$TMP/skills/.agents/skills/repo-deep-audit/empty-sub/retired.md"
ln -s "$TMP/external-note.md" "$TMP/skills/.agents/skills/repo-deep-audit/references/custom-link.md"
printf 'keep-me\n' > "$TMP/skills/.agents/skills/repo-deep-audit/user-notes.md"
printf 'keep-script\n' > "$TMP/skills/.agents/skills/repo-deep-audit/scripts/local-helper.sh"
HOME="$TMP/skills" XDG_CONFIG_HOME="$TMP/agent-config" DOTFILES_PRIVATE="$TMP/priv" "$REPO/install.sh" --dry-run --agents-only >/dev/null
test -L "$TMP/skills/.agents/skills/repo-deep-audit/SKILL.md"
test -L "$TMP/skills/.agents/skills/repo-deep-audit/references/prompts.md"
test -L "$TMP/skills/.agents/skills/repo-deep-audit/scripts/audit_workflow.py"
test -L "$TMP/skills/.agents/skills/repo-deep-audit/empty-sub/retired.md"
test -L "$TMP/skills/.agents/skills/repo-deep-audit/references/custom-link.md"
test -f "$TMP/skills/.agents/skills/repo-deep-audit/user-notes.md"
test -f "$TMP/skills/.agents/skills/repo-deep-audit/scripts/local-helper.sh"
HOME="$TMP/skills" XDG_CONFIG_HOME="$TMP/agent-config" DOTFILES_PRIVATE="$TMP/priv" "$REPO/install.sh" --agents-only >/dev/null
test ! -L "$TMP/skills/.agents/skills/repo-deep-audit/SKILL.md"
test ! -L "$TMP/skills/.agents/skills/repo-deep-audit/references/prompts.md"
test ! -L "$TMP/skills/.agents/skills/repo-deep-audit/scripts/audit_workflow.py"
test ! -e "$TMP/skills/.agents/skills/repo-deep-audit/empty-sub"
test -f "$TMP/skills/.agents/skills/repo-deep-audit/user-notes.md"
grep -qx keep-me "$TMP/skills/.agents/skills/repo-deep-audit/user-notes.md"
test -f "$TMP/skills/.agents/skills/repo-deep-audit/scripts/local-helper.sh"
grep -qx keep-script "$TMP/skills/.agents/skills/repo-deep-audit/scripts/local-helper.sh"
test -L "$TMP/skills/.agents/skills/repo-deep-audit/references/custom-link.md"
test "$(readlink "$TMP/skills/.agents/skills/repo-deep-audit/references/custom-link.md")" = "$TMP/external-note.md"
test "$TMP/skills/.agents/skills/deep-analysis/SKILL.md" -ef "$TMP/priv/agents/skills/deep-analysis/SKILL.md"
test "$TMP/skills/.local/bin/omp-bridge" -ef "$TMP/priv/local/bin/omp-bridge"
test "$TMP/skills/.local/bin/lab" -ef "$REPO/tools/omp-lab/lab"
test -L "$TMP/skills/.local/bin/scout"
test -x "$TMP/skills/.local/bin/scout"
test "$TMP/skills/.local/bin/scout" -ef "$REPO/tools/web-scout/bin/scout"
test "$TMP/skills/.agents/skills/example/SKILL.md" -ef "$TMP/priv/agents/skills/example/SKILL.md"
test -L "$TMP/skills/.agents/skills/ui-craft/SKILL.md"
test -L "$TMP/skills/.agents/skills/web-research-fieldnotes/SKILL.md"
test "$TMP/skills/.agents/skills/web-research-fieldnotes/SKILL.md" -ef "$REPO/agents/skills/web-research-fieldnotes/SKILL.md"
test -L "$TMP/skills/.agents/skills/craft-anything/SKILL.md"
test "$TMP/skills/.agents/skills/craft-anything/SKILL.md" -ef "$REPO/agents/skills/craft-anything/SKILL.md"
test -L "$TMP/skills/.agents/skills/reverse-engineer-anything/SKILL.md"
test "$TMP/skills/.agents/skills/reverse-engineer-anything/SKILL.md" -ef "$REPO/agents/skills/reverse-engineer-anything/SKILL.md"
test -L "$TMP/skills/.agents/skills/ru-market-scout/SKILL.md"
test "$TMP/skills/.agents/skills/ru-market-scout/SKILL.md" -ef "$REPO/agents/skills/ru-market-scout/SKILL.md"
test "$TMP/skills/.omp/agent/commands/ux-review.md" -ef "$REPO/omp/commands/ux-review.md"
test ! -e "$TMP/skills/.gemini/config/skills/ui-craft"
test ! -L "$TMP/skills/.gemini/config/skills/ui-craft"
test -L "$TMP/skills/.gemini/config/rules/verdict-first.md"
test -L "$TMP/skills/.gemini/config/rules/multipart-answer.md"
grep -qx personal "$TMP/skills/.omp/agent/config.yml"
test ! -e "$TMP/agent-config/hypr"
test ! -e "$TMP/agent-config/worktrunk/config.toml"
test ! -e "$TMP/agent-config/systemd"
test ! -e "$TMP/skills/Pictures"

# A second full install must not replace custom art or an edited wallpaper.
unlink "$tide"
ln -s "$TMP/custom-tide" "$tide"
printf 'mine\n' > "$movie"

# Test overlay systemd/user destination, generic overlay dispatchers/extensions, and TOML [aliases] dedup merge
mkdir -p "$TMP/priv/systemd/user/sample.service.d" "$TMP/priv/config/worktrunk/projects" "$TMP/priv/omp/extensions"
printf '[Service]\n' > "$TMP/priv/systemd/user/sample.service.d/10-test.conf"
printf '#!/bin/sh\nexec "$@"\n' > "$TMP/priv/config/worktrunk/projects/toolchain-dispatch"
printf '#!/bin/sh\nexit 0\n' > "$TMP/priv/config/worktrunk/projects/review-dispatch"
chmod +x "$TMP/priv/config/worktrunk/projects/toolchain-dispatch" "$TMP/priv/config/worktrunk/projects/review-dispatch"
printf 'export default function () {}\n' > "$TMP/priv/omp/extensions/sample-scope.js"
printf '[aliases]\ncleanup = "python3 /opt/custom/cleanup {{ args }}"\nfoo = "echo ok"\n\n[projects."example/repo"]\nworktree-path = "{{ repo_path }}/.wt/{{ branch }}"\n' > "$TMP/priv/config/worktrunk/config.local.toml"
HOME="$TMP/h" XDG_CONFIG_HOME="$TMP/config" DOTFILES_PRIVATE="$TMP/priv" "$REPO/install.sh" >/dev/null
test "$(readlink "$tide")" = "$TMP/custom-tide"
grep -qx mine "$movie"
test -L "$TMP/config/systemd/user/sample.service.d/10-test.conf"
test ! -e "$TMP/config/user/sample.service.d/10-test.conf"
test -L "$TMP/config/worktrunk/projects/toolchain-dispatch"
test -x "$TMP/config/worktrunk/projects/toolchain-dispatch"
test -L "$TMP/config/worktrunk/projects/review-dispatch"
test -x "$TMP/config/worktrunk/projects/review-dispatch"
test -L "$TMP/h/.omp/agent/extensions/sample-scope.js"
python3 -c "import tomllib, sys; d = tomllib.load(open('$TMP/config/worktrunk/config.toml', 'rb')); assert d['aliases']['cleanup'].startswith('python3 /opt/custom/'); assert d['aliases']['foo'] == 'echo ok'; assert 'deps-dispatch' in d['aliases']['deps']; assert 'env-dispatch' in d['aliases']['env']; assert 'squash' in d['aliases']; assert 'history-hygiene' in d['pre-merge']; assert 'stop-dev' in d['pre-remove']; assert '\"{{' not in d['pre-remove']['stop-dev'] and '\"{{' not in d['pre-merge']['history-hygiene']"
echo "install-smoke: OK"
