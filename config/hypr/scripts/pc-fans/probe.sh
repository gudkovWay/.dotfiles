#!/usr/bin/env bash
# Проба каналов вентиляторов платы.
#
#   sudo bash ~/.config/hypr/scripts/pc-fans/probe.sh
#
# Печатает всё, что отдаёт драйвер it87: каналы pwm, их режимы (pwm_enable),
# обороты (fan*_input) и температуры чипа. В pwm* НИЧЕГО НЕ ПИШЕТ — только
# чтение. Копия вывода остаётся в /tmp/pc-fans-probe.txt (0644), чтобы файл
# можно было отдать целиком, не перепечатывая.
#
# ЗАЧЕМ. Обороты корпусных вентиляторов и СЖО на B650 AORUS ELITE AX V2
# управляются Super I/O IT8689E. Пока драйвер it87 не загружен, в
# /sys/class/hwmon нет ни pwm*, ни fan*_input — управлять нечем (проверено:
# только acpitz, nvme×3, k10temp, gigabyte_wmi, r8169, iwlwifi, amdgpu).
# Штатный `modprobe it87` на этой плате обычно упирается в ACPI resource
# conflict (Gigabyte держит регион Super I/O у себя) и чип не появляется,
# поэтому перебираются варианты с ignore_resource_conflict и, в крайнем
# случае, force_id.
#
# ПОЧЕМУ ПЕРЕБОР, А НЕ ОДИН ВЫЗОВ. Параметры модуля применяются только при
# загрузке; modprobe к уже загруженному модулю не делает ничего и молча
# возвращает успех. Поэтому перед каждой попыткой модуль выгружается
# (rmmod), иначе вторая попытка «проверит» первую.
#
# ПОЧЕМУ force_id — КРАЙНИЙ СЛУЧАЙ. Принудительный id заставляет драйвер
# работать с чипом как с указанной моделью; при неверном id каналы читаются и
# пишутся по чужим адресам. Читать пробой безопасно, писать в pwm после
# такой загрузки нельзя, пока температуры чипа не сойдутся с sensors.
set -uo pipefail

OUT=/tmp/pc-fans-probe.txt

it87_dirs() {
    local d n
    for d in /sys/class/hwmon/hwmon*; do
        n="$(cat "$d/name" 2>/dev/null)" || continue
        case "$n" in it87|it8*) printf '%s\n' "$d" ;; esac
    done
}

dump() {
    local d="$1" p idx en rpm t lab
    printf '\n== каналы %s (name=%s) ==\n' "$d" "$(cat "$d/name")"
    printf '%-7s %-8s %-9s %s\n' pwm enable rpm label
    for p in "$d"/pwm[0-9] "$d"/pwm[1-9][0-9]; do
        [ -e "$p" ] || continue
        idx="${p##*/pwm}"
        en="$(cat "$d/pwm${idx}_enable" 2>/dev/null || echo '?')"
        rpm="$(cat "$d/fan${idx}_input" 2>/dev/null || echo '-')"
        lab="$(cat "$d/fan${idx}_label" 2>/dev/null || true)"
        printf '%-7s %-8s %-9s %s\n' "pwm$idx" "$en" "$rpm" "$lab"
    done
    # Температуры чипа: при неверном force_id они бессмысленны (врут или
    # выходят за пределы), и по ним видно, можно ли доверять каналам вообще.
    printf '\n-- температуры чипа --\n'
    for t in "$d"/temp[0-9]_input "$d"/temp[1-9][0-9]_input; do
        [ -e "$t" ] || continue
        printf 'temp%-3s = %s °C  %s\n' "$(basename "$t" _input | tr -dc 0-9)" \
            "$(awk '{printf "%.1f", $1/1000}' "$t")" \
            "$(cat "${t%_input}_label" 2>/dev/null || true)"
    done
}

main() {
    local d opts found="" t

    [ "$(id -u)" -eq 0 ] || { printf 'нужен root: sudo bash %s\n' "$0" >&2; exit 1; }

    printf '== машина: %s %s, ядро %s ==\n' \
        "$(cat /sys/devices/virtual/dmi/id/board_vendor 2>/dev/null)" \
        "$(cat /sys/devices/virtual/dmi/id/board_name 2>/dev/null)" "$(uname -r)"
    printf '== cmdline: %s ==\n' "$(cat /proc/cmdline)"

    printf '\n== hwmon до загрузки it87 ==\n'
    for d in /sys/class/hwmon/hwmon*; do
        printf '%s %s\n' "$(basename "$d")" "$(cat "$d/name" 2>/dev/null || echo '?')"
    done

    for opts in "" "ignore_resource_conflict=1" \
                "ignore_resource_conflict=1 force_id=0x8689" \
                "ignore_resource_conflict=1 force_id=0x8688"; do
        rmmod it87 2>/dev/null
        sleep 0.3
        printf '\n== modprobe it87 %s ==\n' "${opts:-<без параметров>}"
        # shellcheck disable=SC2086
        modprobe -v it87 $opts 2>&1 || true
        sleep 1
        t="$(it87_dirs)"
        if [ -n "$t" ]; then found="$opts"; break; fi
        printf 'чип не появился\n'
    done

    printf '\n== dmesg про it87 ==\n'
    dmesg 2>/dev/null | grep -iE 'it87|it86[0-9][0-9]|resource conflict' | tail -20 ||
        printf '(пусто)\n'

    if [ -z "$found" ]; then
        printf '\n== ИТОГ: чип не найден ни с одним набором параметров ==\n'
        printf 'Следующий шаг — внешний драйвер:\n'
        printf '  linux-it87-dkms-git (AUR) + linux-cachyos-headers, далее повторный запуск пробы.\n'
        return 0
    fi

    printf '\n== ИТОГ: чип поднялся с параметрами: %s ==\n' "${found:-<без параметров>}"
    for d in $(it87_dirs); do dump "$d"; done

    printf '\n-- sensors (для сверки) --\n'
    sensors 2>/dev/null |
        awk '/^it8[0-9][0-9][0-9]-/ {p=1} p && NF==0 {exit} p {print}'

    case "$found" in
        *force_id*)
            printf '\nВНИМАНИЕ: загружено с force_id. Прежде чем писать в pwm*,\n'
            printf 'сверить температуры чипа с sensors и смотреть dmesg.\n'
            ;;
        *)
            printf '\nКаналы есть, но их ещё надо опознать (какой pwm — СЖО, какой — корпусной):\n'
            printf 'это делается свупом с записью в pwm* и чтением fan*_input.\n'
            ;;
    esac
}

main 2>&1 | tee "$OUT"
rc=${PIPESTATUS[0]}
chmod 644 "$OUT"
exit "$rc"
