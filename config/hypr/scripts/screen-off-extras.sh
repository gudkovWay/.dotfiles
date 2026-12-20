#!/usr/bin/env bash
# Точка перехода «тьма/пробуждение» для всего, что не мониторы: кулеров,
# профиля питания CPU, обоев и термосторожа. Вызывается синхронно клиентом
# wake-on-space.py — `dark` после того, как экраны погасли, `wake` при любом
# выходе из темноты (то же делает monitors.sh on, когда клиента убили сигналом).
#
#   screen-off-extras.sh dark   экраны погасли — термосторож поднят, профиль
#                               питания CPU переключён под режим шума,
#                               рендерер обоев остановлен
#   screen-off-extras.sh wake   тьма кончилась — сторож остановлен, кривые
#                               кулеров на место, профиль питания CPU
#                               восстановлен, обои запущены обратно
set -euo pipefail

BASE="$(dirname "$(readlink -f "$0")")/pc-fans"
RUNTIME_DIR="${XDG_RUNTIME_DIR:-/tmp}"
SYSTEMCTL_BIN="${SYSTEMCTL_BIN:-systemctl}"
SKWD_UNIT="skwd-walld.service"
SKWD_MARKER="${SCREEN_OFF_SKWD_MARKER:-$RUNTIME_DIR/screen-off-skwd-walld.active}"
# Устаревший фолбэк для Noctalia w-engine (активен только если noctalia установлена).
WE_PLUGIN="tadomika_ari/w-engine"
WE_MARKER="${SCREEN_OFF_WE_MARKER:-$RUNTIME_DIR/screen-off-w-engine.enabled}"

dark() {
    # Только сторож переводит каналы в ручной режим, после чтения датчиков.
    # Если он не запустится, плата продолжит сама управлять вентиляторами.
    if ! "$SYSTEMCTL_BIN" --user start pc-fans-guard.service; then
        echo "screen-off-extras: термосторож запустить не удалось" >&2
        "$BASE/pc-fans.sh" default || echo "Не удалось вернуть режимы платы" >&2
    fi

    # Переключаем CPU power profile (сохраняет исходный один раз, без перезаписи).
    if ! "$BASE/pc-fans.sh" apply-power; then
        echo "screen-off-extras: не удалось переключить профиль питания CPU" >&2
    fi

    # Обои: текущий сервис skwd-walld.service; старый Noctalia w-engine — лишь фолбэк.
    if "$SYSTEMCTL_BIN" --user is-active --quiet "$SKWD_UNIT" 2>/dev/null; then
        : > "$SKWD_MARKER"
        if ! "$SYSTEMCTL_BIN" --user stop "$SKWD_UNIT"; then
            rm -f "$SKWD_MARKER"
            echo "screen-off-extras: $SKWD_UNIT остановить не удалось" >&2
        fi
    elif command -v noctalia >/dev/null 2>&1; then
        local listing=""
        if ! listing=$(noctalia msg plugins list 2>/dev/null); then
            echo "screen-off-extras: не удалось прочитать список плагинов Noctalia" >&2
        fi
        if printf '%s\n' "$listing" | awk -v id="$WE_PLUGIN" \
                '$1 == id && $4 == "enabled" { found = 1 } END { exit !found }'; then
            : > "$WE_MARKER"
            if ! noctalia msg plugins disable "$WE_PLUGIN"; then
                rm -f "$WE_MARKER"
                echo "screen-off-extras: плагин $WE_PLUGIN выключить не удалось" >&2
            fi
        fi

        pkill linux-wallpaper 2>/dev/null || true
        local i
        for i in 1 2 3 4 5 6 7 8 9 10; do
            pgrep linux-wallpaper >/dev/null || break
            sleep 0.1
        done
        pkill -KILL linux-wallpaper 2>/dev/null || true
    fi
}

wake() {
    # stop дожидается остановки всех писателей и ExecStopPost. Повторяем
    # возврат только если остался state.
    "$SYSTEMCTL_BIN" --user stop pc-fans-guard.service || echo "Не удалось остановить термосторож" >&2
    "$BASE/pc-fans.sh" default || echo "Не удалось вернуть режимы платы" >&2

    # Восстанавливаем исходный профиль питания CPU (если сохранялся на dark).
    if ! "$BASE/pc-fans.sh" restore-power; then
        echo "screen-off-extras: не удалось восстановить профиль питания CPU" >&2
    fi

    # Обои возвращаем только если их остановил dark (по маркеру).
    if [ -e "$SKWD_MARKER" ]; then
        if "$SYSTEMCTL_BIN" --user start --no-block "$SKWD_UNIT"; then
            rm -f "$SKWD_MARKER"
        else
            echo "screen-off-extras: $SKWD_UNIT запустить не удалось — повтор при следующем wake" >&2
        fi
    fi

    if [ -e "$WE_MARKER" ] && command -v noctalia >/dev/null 2>&1; then
        if noctalia msg plugins enable "$WE_PLUGIN"; then
            rm -f "$WE_MARKER"
        else
            echo "screen-off-extras: плагин $WE_PLUGIN включить не удалось — повтор при следующем wake" >&2
        fi
    fi
}

case "${1:-}" in
    dark) dark ;;
    wake) wake ;;
    *)
        echo "Использование: $0 dark|wake" >&2
        exit 1
        ;;
esac
