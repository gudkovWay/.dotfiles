#!/usr/bin/env bash
# pc-fans.sh — управление вентиляторами (чип Super I/O IT8689E / it87),
# режимами шума Screen Off и профилями питания CPU.
#
#   pc-fans.sh quiet                   тихий профиль вручную (curve 0)
#   pc-fans.sh curve N                 0…100 % пути от тихой ШИМ канала до 255
#   pc-fans.sh default                 вернуть исходные режимы платы при выходе сторожа
#   pc-fans.sh record                  запомнить исходные режимы каналов, ничего не меняя
#   pc-fans.sh status [--json]         таблица «канал роль pwm enable rpm», ничего не пишет
#   pc-fans.sh mode [whisper|quiet|auto]
#                                      показать или атомарно сохранить режим шума Screen Off;
#                                      если экраны уже погашены, сразу обновляет powerprofilesctl
#   pc-fans.sh apply-power [mode]      сохранить исходный профиль питания (один раз) и
#                                      применить профиль, соответствующий режиму шума
#   pc-fans.sh restore-power           восстановить сохранённый профиль питания и убрать маркер
#
# Коды выхода: 0 — ок; 2 — нет прав на запись (нужен install.sh); 3 — чип не
# найден или в pc-fans.conf не заполнена раскладка каналов; 64 — неверный аргумент.
set -euo pipefail

DIR="$(dirname "$(readlink -f "$0")")"
RUNTIME_DIR="${XDG_RUNTIME_DIR:-/tmp}"
# Изолированное дерево не должно читать или снимать state живой сессии.
SYSFS="${PC_FANS_SYSFS:-/sys}"
STATE="$RUNTIME_DIR/pc-fans.state"
if [[ "$SYSFS" != /sys ]]; then
    STATE="$SYSFS/pc-fans.state"
fi
SCREEN_OFF_RGB_LOCK="${SCREEN_OFF_RGB_LOCK:-$RUNTIME_DIR/screen-off-rgb.lock}"
POWER_SAVED="${SCREEN_OFF_POWER_SAVED:-$RUNTIME_DIR/screen-off-power-profile.saved}"
POWERPROFILESCTL="${POWERPROFILESCTL_BIN:-powerprofilesctl}"

if [[ ${1:-} == default ]]; then
    [[ -f "$STATE" ]] || exit 0
else
    # Для аварийного возврата достаточно state, даже если конфиг повреждён.
    # shellcheck source=pc-fans.conf
    source "$DIR/pc-fans.conf"
fi

die_perm() {
    echo "Нет прав на запись в $1." >&2
    echo "Выполни: sudo bash $DIR/install.sh" >&2
    exit 2
}

CHIP=""
find_chip() {
    local d
    for d in "$SYSFS"/class/hwmon/hwmon*; do
        [ -r "$d/name" ] || continue
        case "$(cat "$d/name")" in it8*) printf '%s\n' "$d"; return 0 ;; esac
    done
    return 1
}

require_chip() {
    if [[ -n "$CHIP" ]]; then
        return 0
    fi
    CHIP="$(find_chip)" || {
        echo "Чип it87 не найден в $SYSFS/class/hwmon — модуль не загружен." >&2
        echo "Выполни: sudo bash $DIR/install.sh" >&2
        exit 3
    }
}

mode_file() {
    if [[ -n "${PC_FANS_MODE_FILE:-}" ]]; then
        printf '%s\n' "$PC_FANS_MODE_FILE"
    else
        printf '%s\n' "${XDG_STATE_HOME:-$HOME/.local/state}/pc-fans/screen-off-mode"
    fi
}

read_mode() {
    local f m=""
    f="$(mode_file)"
    if [[ -r "$f" ]]; then
        m="$(tr -d '[:space:]' <"$f" 2>/dev/null || true)"
    fi
    case "$m" in
        whisper|quiet|auto) printf '%s\n' "$m" ;;
        *) printf '%s\n' "${GUARD_DEFAULT_MODE:-whisper}" ;;
    esac
}

valid_power_profile() {
    case "${1:-}" in
        performance|balanced|power-saver) return 0 ;;
        *) return 1 ;;
    esac
}

save_power_profile_once() {
    [[ -f "$POWER_SAVED" ]] && return 0
    command -v "$POWERPROFILESCTL" >/dev/null 2>&1 || return 0
    local cur dir tmp
    cur="$("$POWERPROFILESCTL" get 2>/dev/null | tr -d '[:space:]')" || return 1
    valid_power_profile "$cur" || return 1
    dir="$(dirname "$POWER_SAVED")"
    mkdir -p "$dir"
    tmp="$(mktemp "$dir/.screen-off-power-profile.XXXXXX")"
    printf '%s\n' "$cur" >"$tmp"
    mv -f -- "$tmp" "$POWER_SAVED"
}

apply_power_for_mode() {
    local m="${1:-$(read_mode)}" target="" saved=""
    command -v "$POWERPROFILESCTL" >/dev/null 2>&1 || return 0
    save_power_profile_once || return 1
    case "$m" in
        whisper) target="power-saver" ;;
        quiet)   target="balanced" ;;
        auto)
            if [[ -r "$POWER_SAVED" ]]; then
                saved="$(tr -d '[:space:]' <"$POWER_SAVED" 2>/dev/null || true)"
            fi
            if valid_power_profile "$saved"; then
                target="$saved"
            else
                target="performance"
            fi
            ;;
        *) return 64 ;;
    esac
    "$POWERPROFILESCTL" set "$target"
}

cmd_apply_power() {
    local m="${1:-$(read_mode)}"
    case "$m" in
        whisper|quiet|auto) ;;
        *)
            echo "Неверный режим: $m (допустимы: whisper, quiet, auto)" >&2
            return 64
            ;;
    esac
    apply_power_for_mode "$m"
}

cmd_restore_power() {
    [[ -f "$POWER_SAVED" ]] || return 0
    command -v "$POWERPROFILESCTL" >/dev/null 2>&1 || { rm -f "$POWER_SAVED"; return 0; }
    local saved=""
    saved="$(tr -d '[:space:]' <"$POWER_SAVED" 2>/dev/null || true)"
    if ! valid_power_profile "$saved"; then
        rm -f "$POWER_SAVED"
        return 0
    fi
    "$POWERPROFILESCTL" set "$saved"
    rm -f "$POWER_SAVED"
}

cmd_mode() {
    if [[ $# -eq 0 || -z "${1:-}" ]]; then
        read_mode
        return 0
    fi
    local m="$1" f dir tmp
    case "$m" in
        whisper|quiet|auto) ;;
        *)
            echo "Неверный режим: $m (допустимы: whisper, quiet, auto)" >&2
            return 64
            ;;
    esac
    f="$(mode_file)"
    dir="$(dirname "$f")"
    mkdir -p "$dir"
    tmp="$(mktemp "$dir/.screen-off-mode.XXXXXX")"
    printf '%s\n' "$m" >"$tmp"
    mv -f -- "$tmp" "$f"
    # Если мониторы уже погашены, сразу синхронизируем профиль питания CPU.
    if [[ -e "$SCREEN_OFF_RGB_LOCK" ]]; then
        apply_power_for_mode "$m" || true
    fi
    printf '%s\n' "$m"
}

is_pump() {
    local entry idx role quiet
    for entry in "${FANS[@]}"; do
        read -r idx role quiet <<<"$entry"
        [ "$idx" = "$1" ] && [ "$role" = "pump" ] && return 0
    done
    return 1
}

managed_channels() {
    local entry idx role quiet
    for entry in "${FANS[@]}"; do
        read -r idx role quiet <<<"$entry"
        is_pump "$idx" && continue
        [ -e "$CHIP/pwm${idx}" ] || continue
        printf '%s %s\n' "$idx" "$quiet"
    done
}

require_write() {
    local idx quiet found=0
    while read -r idx quiet; do
        found=1
        [ -w "$CHIP/pwm${idx}_enable" ] && [ -w "$CHIP/pwm${idx}" ] ||
            die_perm "$CHIP/pwm${idx}"
    done < <(managed_channels)
    if [ "$found" -eq 0 ]; then
        echo "Ни одного управляемого канала: в $DIR/pc-fans.conf нет не-pump каналов," >&2
        echo "которые есть на чипе $CHIP. Раскладку заполняют после install.sh." >&2
        exit 3
    fi
}

# Исходные режимы — до первого перевода в ручной режим, и только один раз.
record_state() {
    [ -f "$STATE" ] && return 0
    local idx quiet enable
    local -a modes=()
    while read -r idx quiet; do
        enable=$(<"$CHIP/pwm${idx}_enable")
        [[ $enable =~ ^[0-9]+$ ]] || return 1
        modes+=("$idx $enable")
    done < <(managed_channels)
    printf '%s\n' "${modes[@]}" >"$STATE.tmp"
    mv -f -- "$STATE.tmp" "$STATE"
}

cmd_curve() {
    local level=$1 idx quiet pwm
    [[ $level =~ ^(0|[1-9][0-9]?|100)$ ]] || return 64
    require_chip
    require_write
    record_state
    while read -r idx quiet; do
        pwm=$((quiet + ((255 - quiet) * level + 50) / 100))
        if [[ $(<"$CHIP/pwm${idx}_enable") != 1 ]]; then
            echo 1 >"$CHIP/pwm${idx}_enable"
        fi
        echo "$pwm" >"$CHIP/pwm${idx}"
    done < <(managed_channels)
}

cmd_default() {
    require_chip
    local idx enable path failed=0
    while read -r idx enable; do
        path="$CHIP/pwm${idx}_enable"
        if [[ ! -e $path ]] || ! echo "$enable" >"$path" || [[ $(<"$path") != "$enable" ]]; then
            echo "Не удалось восстановить $path (режим $enable)" >&2
            failed=1
        fi
    done <"$STATE"
    (( failed == 0 )) || return 1
    rm -f "$STATE"
}

cmd_record() {
    require_chip
    require_write
    record_state
}

cmd_status() {
    require_chip
    if [[ ${1:-} == "--json" ]]; then
        local mode manual="false" first=1 entry idx role quiet pwm enable rpm pwm_pct
        mode="$(read_mode)"
        [ -f "$STATE" ] && manual="true"
        printf '{"mode":"%s","manual":%s,"fans":[' "$mode" "$manual"
        for entry in "${FANS[@]}"; do
            read -r idx role quiet <<<"$entry"
            pwm=$(cat "$CHIP/pwm${idx}" 2>/dev/null || echo 0)
            enable=$(cat "$CHIP/pwm${idx}_enable" 2>/dev/null || echo 0)
            rpm=$(cat "$CHIP/fan${idx}_input" 2>/dev/null || echo 0)
            pwm_pct=$(( (pwm * 100 + 127) / 255 ))
            (( first )) || printf ','
            first=0
            printf '{"channel":%s,"role":"%s","pwm":%s,"pwmPct":%s,"enable":%s,"rpm":%s}' \
                "$idx" "$role" "$pwm" "$pwm_pct" "$enable" "$rpm"
        done
        printf ']}\n'
        return 0
    fi
    local entry idx role quiet pwm enable rpm
    printf '%-7s %-6s %-6s %-8s %-8s\n' канал роль pwm enable rpm
    if [ "${#FANS[@]}" -eq 0 ]; then
        for pwm in "$CHIP"/pwm[0-9] "$CHIP"/pwm[1-9][0-9]; do
            [ -f "$pwm" ] || continue
            idx="${pwm##*pwm}"
            printf '%-7s %-6s %-6s %-8s %-8s\n' "$idx" '-' "$(cat "$pwm")" \
                "$(cat "$CHIP/pwm${idx}_enable" 2>/dev/null || echo '-')" \
                "$(cat "$CHIP/fan${idx}_input" 2>/dev/null || echo '-')"
        done
        echo "Раскладка в $DIR/pc-fans.conf пуста — роли каналов не назначены."
    else
        for entry in "${FANS[@]}"; do
            read -r idx role quiet <<<"$entry"
            pwm=$(cat "$CHIP/pwm${idx}" 2>/dev/null || echo '-')
            enable=$(cat "$CHIP/pwm${idx}_enable" 2>/dev/null || echo '-')
            rpm=$(cat "$CHIP/fan${idx}_input" 2>/dev/null || echo '-')
            printf '%-7s %-6s %-6s %-8s %-8s\n' "$idx" "$role" "$pwm" "$enable" "$rpm"
        done
    fi
    echo "режим тьмы: $(read_mode)"
    if [ -f "$STATE" ]; then
        echo "ручной режим: да (state $STATE)"
    else
        echo "ручной режим: нет"
    fi
}

case "${1:-}" in
    quiet) cmd_curve 0 ;;
    curve) cmd_curve "${2:-}" ;;
    default) cmd_default ;;
    record) cmd_record ;;
    status) cmd_status "${2:-}" ;;
    mode) shift; cmd_mode "$@" ;;
    apply-power) shift; cmd_apply_power "${1:-}" ;;
    restore-power) cmd_restore_power ;;
    *)
        echo "Использование: pc-fans.sh quiet|curve 0…100|default|record|status [--json]|mode [whisper|quiet|auto]|apply-power|restore-power" >&2
        exit 64
        ;;
esac
