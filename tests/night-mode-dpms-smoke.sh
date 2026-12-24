#!/usr/bin/env bash
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="$REPO/config/hypr/scripts/night-mode.sh"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

STUB_BIN="$TMP/bin"
mkdir -p "$STUB_BIN" "$TMP/run" "$TMP/state"

cat >"$STUB_BIN/hyprctl" <<'EOF'
#!/usr/bin/env bash
if [[ $1 == "-j" && $2 == "monitors" ]]; then
    cat "$FAKE_MONITORS_FILE"
    exit 0
fi
exit 0
EOF

cat >"$STUB_BIN/ddcutil" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$FAKE_DDC_LOG"
mode=$(cat "$FAKE_DDC_MODE" 2>/dev/null || echo ok)
case "$mode" in
    ok)
        if [[ $* == *"getvcp 10"* ]]; then
            target=$(cat "$FAKE_DDC_READBACK" 2>/dev/null || echo 14)
            echo "VCP 10 C $target 100"
        fi
        exit 0
        ;;
    eio)
        echo "Error detecting VCP version using VCP feature xDF: Error_Info[EIO in ddc_write_read_with_retry, causes: EIO]" >&2
        exit 1
        ;;
    *)
        echo "unexpected failure" >&2
        exit 1
        ;;
esac
EOF

cat >"$STUB_BIN/fake-rgb-sync" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
chmod +x "$STUB_BIN/hyprctl" "$STUB_BIN/ddcutil" "$STUB_BIN/fake-rgb-sync"

export PATH="$STUB_BIN:$PATH"
export XDG_CURRENT_DESKTOP="Hyprland"
export WAYLAND_DISPLAY="wayland-1"
export XDG_RUNTIME_DIR="$TMP/run"
export XDG_STATE_HOME="$TMP/state"
export NIGHT_RGB_SYNC="$STUB_BIN/fake-rgb-sync"
export NIGHT_DISPLAYS="Mi monitor:14:4;MAG 274QF X24:91:14"
export FAKE_MONITORS_FILE="$TMP/monitors.json"
export FAKE_DDC_LOG="$TMP/ddc.log"
export FAKE_DDC_MODE="$TMP/ddc.mode"
export FAKE_DDC_READBACK="$TMP/ddc.readback"

reset_case() {
    rm -f "$XDG_RUNTIME_DIR"/night-mode.last* "$FAKE_DDC_LOG"
    : >"$FAKE_DDC_LOG"
    echo ok >"$FAKE_DDC_MODE"
}

assert_ddc_calls() {
    local expected=$1 label=$2 actual
    actual=$(wc -l <"$FAKE_DDC_LOG")
    if (( actual != expected )); then
        printf 'FAIL (%s): expected %d ddcutil calls, got %d\n' "$label" "$expected" "$actual" >&2
        cat "$FAKE_DDC_LOG" >&2
        exit 1
    fi
}

# 1. Both monitors DPMS off -> skip ddcutil completely, exit 0, leave DISPLAY unset.
reset_case
cat >"$FAKE_MONITORS_FILE" <<'EOF'
[
  {"name":"DP-2","model":"Mi monitor","disabled":false,"width":3440,"height":1440,"dpmsStatus":false},
  {"name":"DP-3","model":"MAG 274QF X24","disabled":false,"width":2560,"height":1440,"dpmsStatus":false}
]
EOF
NIGHT_NOW_EPOCH=1000 bash "$SCRIPT"
assert_ddc_calls 0 "both monitors DPMS off"
if grep -q '^DISPLAY:' "$XDG_RUNTIME_DIR/night-mode.last"; then
    printf 'FAIL: DISPLAY state should not be saved while DPMS off\n' >&2
    exit 1
fi

# 2. One monitor awake, one asleep -> only awake monitor receives ddcutil with --syslog=NEVER.
cat >"$FAKE_MONITORS_FILE" <<'EOF'
[
  {"name":"DP-2","model":"Mi monitor","disabled":false,"width":3440,"height":1440,"dpmsStatus":true},
  {"name":"DP-3","model":"MAG 274QF X24","disabled":false,"width":2560,"height":1440,"dpmsStatus":false}
]
EOF
NIGHT_NOW_EPOCH=1060 bash "$SCRIPT"
assert_ddc_calls 1 "one monitor awake"
if ! grep -q -- '--syslog=NEVER --model Mi monitor setvcp 10 ' "$FAKE_DDC_LOG"; then
    printf 'FAIL: expected --syslog=NEVER call for Mi monitor\n' >&2
    cat "$FAKE_DDC_LOG" >&2
    exit 1
fi

# 3. Second monitor wakes -> only second monitor runs ddcutil now.
: >"$FAKE_DDC_LOG"
cat >"$FAKE_MONITORS_FILE" <<'EOF'
[
  {"name":"DP-2","model":"Mi monitor","disabled":false,"width":3440,"height":1440,"dpmsStatus":true},
  {"name":"DP-3","model":"MAG 274QF X24","disabled":false,"width":2560,"height":1440,"dpmsStatus":true}
]
EOF
NIGHT_NOW_EPOCH=1120 bash "$SCRIPT"
assert_ddc_calls 1 "second monitor wakes"
if ! grep -q -- '--model MAG 274QF X24 setvcp 10 ' "$FAKE_DDC_LOG"; then
    printf 'FAIL: expected call for MAG 274QF X24 after wake\n' >&2
    cat "$FAKE_DDC_LOG" >&2
    exit 1
fi

# 4. Transient EIO while awake -> exit 0, logs once, exponential backoff skips
#    ticks during window, retries after window, and clears on recovery.
reset_case
echo eio >"$FAKE_DDC_MODE"
cat >"$FAKE_MONITORS_FILE" <<'EOF'
[
  {"name":"DP-2","model":"Mi monitor","disabled":false,"width":3440,"height":1440,"dpmsStatus":true},
  {"name":"DP-3","model":"MAG 274QF X24","disabled":false,"width":2560,"height":1440,"dpmsStatus":true}
]
EOF
err1=$(NIGHT_DDC_BACKOFF_BASE=120 NIGHT_DDC_BACKOFF_MAX=600 NIGHT_NOW_EPOCH=2000 bash "$SCRIPT" 2>&1)
assert_ddc_calls 2 "initial transient EIO"
if [[ $err1 != *"backing off 120s"* ]]; then
    printf 'FAIL: expected 120s backoff log, got:\n%s\n' "$err1" >&2
    exit 1
fi

# Next tick 60s later is inside the 120s backoff -> zero ddcutil calls, exit 0.
: >"$FAKE_DDC_LOG"
err2=$(NIGHT_DDC_BACKOFF_BASE=120 NIGHT_DDC_BACKOFF_MAX=600 NIGHT_NOW_EPOCH=2060 bash "$SCRIPT" 2>&1)
assert_ddc_calls 0 "skipped inside backoff window"
if [[ -n $err2 ]]; then
    printf 'FAIL: expected silent skip inside backoff, got:\n%s\n' "$err2" >&2
    exit 1
fi

# Tick at t=2120 (after 120s) retries and backs off 240s (still silent due to DDCFAIL dedup).
: >"$FAKE_DDC_LOG"
NIGHT_DDC_BACKOFF_BASE=120 NIGHT_DDC_BACKOFF_MAX=600 NIGHT_NOW_EPOCH=2120 bash "$SCRIPT"
assert_ddc_calls 2 "retry after backoff expiry"
if ! grep -q '^DDCBACKOFF:Mi monitor=2360:2$' "$XDG_RUNTIME_DIR/night-mode.last"; then
    printf 'FAIL: expected doubled backoff 2360:2 in state file:\n' >&2
    cat "$XDG_RUNTIME_DIR/night-mode.last" >&2
    exit 1
fi

# Recovery at t=2360 succeeds and clears DDCBACKOFF & DDCFAIL.
: >"$FAKE_DDC_LOG"
echo ok >"$FAKE_DDC_MODE"
NIGHT_DDC_BACKOFF_BASE=120 NIGHT_DDC_BACKOFF_MAX=600 NIGHT_NOW_EPOCH=2360 bash "$SCRIPT"
assert_ddc_calls 2 "recovery after EIO"
if grep -qE '^(DDCBACKOFF|DDCFAIL):' "$XDG_RUNTIME_DIR/night-mode.last"; then
    printf 'FAIL: expected DDCBACKOFF/DDCFAIL cleared after recovery:\n' >&2
    cat "$XDG_RUNTIME_DIR/night-mode.last" >&2
    exit 1
fi

# 5. restore clears active backoff and fails non-zero on EIO (preserving .restore).
reset_case
echo eio >"$FAKE_DDC_MODE"
NIGHT_DDC_BACKOFF_BASE=120 NIGHT_NOW_EPOCH=3000 bash "$SCRIPT" 2>/dev/null
: >"$FAKE_DDC_LOG"
if NIGHT_NOW_EPOCH=3010 bash "$SCRIPT" restore 2>/dev/null; then
    printf 'FAIL: restore must fail non-zero on EIO\n' >&2
    exit 1
fi
if [[ ! -e "$XDG_RUNTIME_DIR/night-mode.last.restore" ]]; then
    printf 'FAIL: restore sentinel should remain after failed restore\n' >&2
    exit 1
fi
if (( $(wc -l <"$FAKE_DDC_LOG") < 2 )); then
    printf 'FAIL: restore must bypass previous EIO backoff\n' >&2
    exit 1
fi

printf 'PASS: 5 night-mode DPMS, syslog, and EIO backoff cases (stubbed; no hardware access)\n'
