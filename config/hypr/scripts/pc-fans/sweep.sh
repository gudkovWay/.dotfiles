#!/usr/bin/env bash
# sweep.sh — калибровка тихих ШИМ для каналов pc-fans.
#
#   bash ~/.config/hypr/scripts/pc-fans/sweep.sh [--yes]
#
# По каждому не-pump каналу из pc-fans.conf прогоняет ШИМ 0…100 % шагом 10 и
# печатает «pwm% → rpm»; для case-каналов дополнительно ищет минимальную ШИМ,
# с которой крыльчатка стартует с нуля и держится на ней. В конце возвращает
# каналы под BIOS-кривую (pc-fans.sh default) и печатает готовую строку
# FANS=() для вставки в pc-fans.conf. Конфиг сам не правит.
#
# Запускать из-под СВОЕГО пользователя: права на запись в pwm* выдаёт
# install.sh (udev-правило на группу q), root для свупа не нужен.
#
# ПОЧЕМУ ПОМПУ НЕ КАЛИБРУЮТ. Свуп останавливает канал (0 %) и гоняет его по
# всей шкале — для помпы это недопустимо. Роль pump в конфиге исключает канал
# из свупа целиком; если роль расставлена неверно, откажись от канала на
# вопрос скрипта (по умолчанию он и так отказывается).
#
# ПОЧЕМУ СПИН С НУЛЯ ОТДЕЛЬНО. Старт с места — самый тяжёлый режим: тихая ШИМ,
# на которой вентилятор крутится, но не раскручивается из остановки, хуже
# бесполезной — он щёлкает и стоит. Поэтому нижняя граница ищется запуском с
# нуля, а не точкой на шкале.
#
# PC_FANS_SWEEP_PAUSE задаёт фиксированную паузу вместо ожидания стабилизации
# (нужно только для проверок на фейковом дереве, где rpm не меняется и ждать
# нечего); PC_FANS_SWEEP_MAX ограничивает ожидание стабилизации, по умолчанию
# 24 с на точку.
set -euo pipefail

DIR="$(dirname "$(readlink -f "$0")")"
# shellcheck source=pc-fans.conf
source "$DIR/pc-fans.conf"

PAUSE="${PC_FANS_SWEEP_PAUSE:-}"
MAX_WAIT="${PC_FANS_SWEEP_MAX:-24}"
YES=0
[ "${1:-}" = "--yes" ] && YES=1

if [ "${#FANS[@]}" -eq 0 ]; then
    echo "Раскладка в $DIR/pc-fans.conf пуста: сначала опознай каналы" >&2
    echo "(pc-fans.sh status печатает все каналы чипа с оборотами) и отметь" >&2
    echo "роль pump — иначе свуп может принять помпу за корпусной вентилятор." >&2
    exit 3
fi

# Пауза после смены ШИМ. Фиксированных секунд не хватает: у этих вентиляторов
# инерция больше десяти секунд, и точка, снятая через 8 с после «воя», меряет
# ещё прошлый режим — на калибровке 21.09 из-за этого вышла V-образная
# «кривая»: 0 % показывал 1687 rpm, быстрее, чем 30 % (1002 rpm). Поэтому
# ждём не время, а стабилизацию: опрашиваем обороты каждые 2 с, пока два
# подряд не разойдутся меньше чем на 2 %, но не дольше PC_FANS_SWEEP_MAX
# (по умолчанию 24 с). PC_FANS_SWEEP_PAUSE задаёт фиксированную паузу вместо
# ожидания — только для проверок на фейковом дереве, где rpm не меняется.
step_pause() {
    local ch=$1 t=0 prev="" cur diff base
    if [ -n "${PC_FANS_SWEEP_PAUSE:-}" ]; then
        sleep "$PC_FANS_SWEEP_PAUSE"
        return 0
    fi
    sleep 2
    while [ "$t" -lt "$MAX_WAIT" ]; do
        t=$((t + 2))
        sleep 2
        cur=$(cat "$CHIP/fan${ch}_input" 2>/dev/null || echo 0)
        if [ -n "$prev" ]; then
            diff=$((cur > prev ? cur - prev : prev - cur))
            base=$((prev > 0 ? prev : 1))
            if [ $((diff * 100)) -lt $((base * 2)) ]; then
                return 0
            fi
        fi
        prev=$cur
    done
}

ask() {
    local idx=$1 role=$2 rpm=$3 ans
    if [ ! -t 0 ] && [ "$YES" -ne 1 ]; then
        echo "Нет tty для вопроса о канале $idx — перезапусти с --yes." >&2
        exit 64
    fi
    [ "$YES" -eq 1 ] && return 0
    # Обороты печатаем до вопроса: постоянные ~2500+ об/мин — примета помпы,
    # и по ним видно, стоит ли вообще соглашаться на калибровку канала.
    printf 'Канал pwm%s (роль %s), сейчас %s rpm. Калибровать? [y/N] ' \
        "$idx" "$role" "$rpm"
    read -r ans
    [ "$ans" = "y" ] || [ "$ans" = "Y" ]
}

need_write() {
    [ -w "$CHIP/pwm${1}_enable" ] && [ -w "$CHIP/pwm${1}" ] && return 0
    echo "Нет прав на запись в $CHIP/pwm${1}." >&2
    echo "Выполни: sudo bash $DIR/install.sh" >&2
    exit 2
}

# Свуп одного канала: печать «pwm% → rpm». Вывод не перехватывается, поэтому
# пишем прямо в stdout.
sweep_channel() {
    local idx=$1 pct pwm rpm
    for pct in 0 10 20 30 40 50 60 70 80 90 100; do
        pwm=$((pct * 255 / 100))
        # Точку печатаем ДО ожидания: 8 секунд тишины неотличимы от зависания.
        printf '  pwm %3d%% (%3d) ... ' "$pct" "$pwm"
        echo "$pwm" >"$CHIP/pwm${idx}"
        step_pause "$idx"
        rpm=$(cat "$CHIP/fan${idx}_input" 2>/dev/null || echo '?')
        echo "→ ${rpm} rpm"
    done
}

# Минимальная ШИМ, с которой канал стартует с нуля и на ней держится.
# Диагностика идёт в stderr, в stdout возвращается одно число — вызов
# перехватывается через $( ), и лишние строки сломали бы арифметику.
spinup_check() {
    local idx=$1 pwm=$2 min="" rpm
    echo 0 >"$CHIP/pwm${idx}"
    printf '  Проверка запуска с нуля (с pwm %d, шаг 5):\n' "$pwm" >&2
    sleep 3
    while [ "$pwm" -le 255 ]; do
        printf '  pwm %3d ... ' "$pwm" >&2
        echo "$pwm" >"$CHIP/pwm${idx}"
        sleep 1
        rpm=$(cat "$CHIP/fan${idx}_input" 2>/dev/null || echo 0)
        if [ "${rpm:-0}" -gt 0 ] 2>/dev/null; then
            echo "→ ${rpm} rpm — крутится" >&2
            min=$pwm
            break
        fi
        echo "→ стоит" >&2
        pwm=$((pwm + 5))
    done
    if [ -z "$min" ]; then
        echo "  Вердикт: с нуля не стартует даже на 100 % — тихая ШИМ ему не подходит." >&2
        echo 255
        return 0
    fi
    printf '  Держим pwm %d ... ' "$min" >&2
    step_pause "$idx"
    rpm=$(cat "$CHIP/fan${idx}_input" 2>/dev/null || echo 0)
    if [ "${rpm:-0}" -gt 0 ] 2>/dev/null; then
        echo "→ ${rpm} rpm — устойчиво" >&2
    else
        echo "→ заглох" >&2
        min=$((min + 15))
        if [ "$min" -gt 255 ]; then min=255; fi
        echo "  Вердикт: на грани, тихая ШИМ выше (взят запас)." >&2
    fi
    echo "$min"
}

# Чип ищем тем же обходом, что и pc-fans.sh: по имени, а не по номеру hwmon.
CHIP=""
for d in "${PC_FANS_SYSFS:-/sys}"/class/hwmon/hwmon*; do
    [ -r "$d/name" ] || continue
    case "$(cat "$d/name")" in it8*) CHIP=$d; break ;; esac
done
if [ -z "$CHIP" ]; then
    echo "Чип it87 не найден — выполни: sudo bash $DIR/install.sh" >&2
    exit 3
fi

declare -A RESULT=()
any=0
for entry in "${FANS[@]}"; do
    read -r idx role quiet <<<"$entry"
    [ "$role" = "pump" ] && continue
    if [ ! -e "$CHIP/pwm${idx}" ]; then
        echo "Канал pwm${idx} на чипе отсутствует — пропускаю." >&2
        continue
    fi
    rpm=$(cat "$CHIP/fan${idx}_input" 2>/dev/null || echo '?')
    ask "$idx" "$role" "$rpm" || continue
    any=1
    need_write "$idx"
    echo "== Канал pwm${idx}, роль ${role} =="
    # Исходный режим канала запоминаем ДО первой записи: свуп переводит каналы
    # в ручной режим сам, и без этой записи финальный `default` не нашёл бы,
    # что восстанавливать (каналы остались бы ручными на той ШИМ, где свуп их
    # бросил, — для корпусных это 0 %).
    "$DIR/pc-fans.sh" record
    # Ручной режим: без него чип держит канал на своей кривой и записи в pwm
    # игнорируются.
    echo 1 >"$CHIP/pwm${idx}_enable"
    sweep_channel "$idx"
    if [ "$role" = "case" ]; then
        min_pwm=$(spinup_check "$idx" 0)
        echo "  Нижняя граница запуска: pwm ${min_pwm}."
    else
        min_pwm=0
    fi
    if [ "$YES" -eq 1 ] || [ ! -t 0 ]; then
        RESULT[$idx]=$min_pwm
    else
        printf '  Тихая ШИМ для канала %s [%s]: ' "$idx" "$min_pwm"
        read -r ans || ans=""
        RESULT[$idx]=${ans:-$min_pwm}
    fi
done

# Возврат под BIOS-кривую: default вернёт enable из state и снимет state.
"$DIR/pc-fans.sh" default

if [ "$any" -eq 0 ]; then
    echo "Ни один канал не калиброван — pc-fans.conf не менялся." >&2
    exit 0
fi

echo
echo "Готовая строка для $DIR/pc-fans.conf:"
line="FANS=("
for entry in "${FANS[@]}"; do
    read -r idx role quiet <<<"$entry"
    line+=" \"$idx $role ${RESULT[$idx]:-$quiet}\""
done
line+=" )"
echo "$line"
