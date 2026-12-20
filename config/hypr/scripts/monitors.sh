#!/usr/bin/env bash
# Гасит и зажигает мониторы, не трогая раскладку окон.
#
#   monitors.sh off      погасить
#   monitors.sh on       зажечь
#   monitors.sh toggle   переключить (на хоткей)
#   monitors.sh state    печатает on или off
#
# Погашенные экраны будит только пробел. Ловит его wake-on-space.py — клиент
# демона, который читает клавиатуру под отдельным пользователем (см. ниже).
# Если демон не отвечает, скрипт честно откатывается на «будит любая клавиша»
# средствами Hyprland и говорит об этом уведомлением: остаться с тёмными
# экранами, которые нечем зажечь, хуже, чем проснуться не от той клавиши.
#
# Вместе с экранами гасится RGB-подсветка: wake-on-space.py сразу ПЕРЕД dpms
# off ставит маркер-файл (${XDG_RUNTIME_DIR:-/tmp}/screen-off-rgb.lock, путь
# переопределяется SCREEN_OFF_RGB_LOCK) и зовёт обычный sync палитры —
# quickshell-openrgb-sync.sh видит маркер и выдаёт 0%; любой фоновый sync во
# тьме делает то же. При любом пробуждении маркер снимается и делает полный
# ре-синк — цвет заново берётся из палитры, хранить «прежнее» состояние не
# нужно. `on` ниже делает то же самое: ждун убит сигналом и маркер снять не
# успел, поэтому on снимает его сам после `dpms on`. Запасной режим (демон
# молчит, будит любая клавиша) подсветку не трогает: будильщика нет, и
# возвращать яркость было бы некому.
#
# ПОЧЕМУ ДЕМОН, А НЕ БИНД. Пока DPMS выключен, Hyprland не обрабатывает бинды
# вовсе — проверено на живой сессии: сабмап во тьме активен, бинд на пробел в
# нём зарегистрирован, нажатие не делает ничего (ни Lua-колбэк, ни exec_cmd),
# а при зажжённых экранах тот же бинд срабатывает мгновенно. Отсюда и evdev:
# демон читает клавиатуру напрямую, мимо композитора.
#
# ПОЧЕМУ ЮНИТ, А НЕ `setsid &`. Панель запускает команды в transient-юните,
# и по завершении юнита systemd вычищает его cgroup целиком — вместе с фоновым
# ждуном: setsid рвёт сессию и группу процессов, но из cgroup не выносит.
# Оставленный так ждун умирал сразу после гашения (экраны тёмные, пробел мёртв),
# а его предсмертный `dpms off` мог прилететь даже после чужого `on`. Поэтому
# ждун поднимается собственным юнитом через systemd-run — он сиблинг
# вызывающему, а не потомок, и cgroup вызывающего его не заберёт. Фолбэк на
# старый путь — для запуска там, где user-менеджер недоступен.
#
# ЧТОБЫ РАБОТАЛ ПРОБЕЛ, нужен доступ к /dev/input/event*, а узлы клавиатур
# лежат root:input. Выдавать этот доступ себе (правилом с uaccess) нельзя:
# тогда читать все нажатия сможет любой процесс, запущенный от твоего имени.
# Поэтому клавиатуру слушает демон под отдельным системным пользователем
# screenwake, а сессия получает от него по сокету одно слово. Ставится один
# раз, из-под root:
#
#   sudo ~/.config/hypr/scripts/wake-on-space-daemon/install.sh
#
# Проверить, отвечает ли демон: `wake-on-space.py --probe` (код 0 — да).
#
# Почему DPMS, а не отключение монитора. `hyprctl keyword monitor …,disable`
# убирает монитор из вывода — Hyprland переносит его рабочие столы на
# оставшийся и перестраивает окна, а при включении обратно раскладка уже не та.
# `dispatch dpms` гасит только сигнал: композитор продолжает считать монитор
# подключённым, окна остаются где были.
#
# Гашение не блокирует сеанс. Явный лок (lock/lock_and_suspend, хоткей)
# сам зажигает экраны.
#
# Конфиг здесь на Lua, и старый `hyprctl keyword` на нём не работает вовсе:
# отвечает «keyword can't work with non-legacy parsers. Use eval.» и молча
# ничего не меняет. Всё на лету ставится через `hyprctl eval` тем же
# `hl.config`/`hl.dispatch`, каким написан сам конфиг.
set -euo pipefail

SCRIPT_DIR="$(dirname "$(readlink -f "$0")")"
CONFIG_SCRIPTS_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/hypr/scripts"
WAKER="$SCRIPT_DIR/wake-on-space.py"
RGB_SYNC="$SCRIPT_DIR/quickshell-openrgb-sync.sh"
[ -x "$RGB_SYNC" ] || RGB_SYNC="$CONFIG_SCRIPTS_DIR/quickshell-openrgb-sync.sh"
# Экстра-переход тьмы (кулеры, сторож, профиль питания, обои) — тот же скрипт,
# что зовёт клиент wake-on-space.py. Здесь он нужен для пути «on без клиента»:
# ждуна убивают сигналом, и его finally не выполняется, поэтому возврат делает
# кто-то ещё.
EXTRAS="$SCRIPT_DIR/screen-off-extras.sh"
# Маркер тьмы: тот же путь, что в wake-on-space.py и quickshell-openrgb-sync.sh.
# Существует, пока экраны погашены, и держит подсветку на 0%.
SCREEN_OFF_RGB_LOCK="${SCREEN_OFF_RGB_LOCK:-${XDG_RUNTIME_DIR:-/tmp}/screen-off-rgb.lock}"
PIDFILE="${XDG_RUNTIME_DIR:-/tmp}/monitors-waker.pid"

# Убиваем именно своего ждуна: pid из файла и только если по этому pid
# действительно он — за время сна номер могли переиспользовать.
stop_waker() {
    local pid
    systemctl --user stop monitors-waker >/dev/null 2>&1 || true
    [ -r "$PIDFILE" ] || return 0
    pid=$(cat "$PIDFILE" 2>/dev/null) || true
    if [ -n "${pid:-}" ] && grep -qa "wake-on-space.py" "/proc/$pid/cmdline" 2>/dev/null; then
        kill "$pid" 2>/dev/null || true
    fi
    rm -f "$PIDFILE"
}

# mouse_move_enables_dpms будит движением и кликом мыши, key_press_enables_dpms
# — любой клавишей. Оба выключены и здесь, и в config/misc.lua: иначе экраны
# загораются от любого шевеления, в том числе от того самого нажатия, которым
# их только что погасили.
wake_by_any_key() {
    hyprctl eval "hl.config({misc = {mouse_move_enables_dpms = false,
                                     key_press_enables_dpms  = $1}})" >/dev/null
}

off() {
    stop_waker
    if "$WAKER" --probe 2>/dev/null; then
        wake_by_any_key false
        local -a run_env=(-E "PATH=$PATH")
        if [ -n "${HYPRLAND_INSTANCE_SIGNATURE:-}" ]; then
            run_env+=(-E "HYPRLAND_INSTANCE_SIGNATURE=$HYPRLAND_INSTANCE_SIGNATURE")
        fi
        if systemd-run --user --unit=monitors-waker --collect \
                "${run_env[@]}" \
                "$WAKER" >/dev/null 2>&1; then
            local pid="" i
            for i in 1 2 3 4 5; do
                pid="$(systemctl --user show monitors-waker -p MainPID --value 2>/dev/null)" || true
                if [ "$pid" -gt 0 ] 2>/dev/null; then
                    echo "$pid" > "$PIDFILE"
                    break
                fi
                pid=""
                sleep 0.1
            done
        else
            setsid "$WAKER" >/dev/null 2>&1 &
            echo $! > "$PIDFILE"
        fi
    else
        wake_by_any_key true
        hyprctl eval 'hl.dispatch(hl.dsp.dpms("off"))' >/dev/null
        if command -v noctalia >/dev/null 2>&1; then
            noctalia msg notification-show "Мониторы" \
                "Демон пробуждения не отвечает — экраны разбудит любая клавиша, не только пробел" \
                >/dev/null 2>&1 || true
        fi
    fi
}

# dpmsStatus возвращается в true не мгновенно: мониторам нужно пересинхрониться,
# на этих двух — пара секунд. Так что сразу после `on` проверка `state` ещё
# может честно ответить off; это не ошибка.
on() {
    systemctl --user kill --kill-who=all --signal=SIGKILL monitors-waker \
        >/dev/null 2>&1 || true
    stop_waker
    hyprctl eval 'hl.dispatch(hl.dsp.dpms("on"))' >/dev/null
    rm -f "$SCREEN_OFF_RGB_LOCK"
    # A separate oneshot survives this caller and does not delay display wake.
    if ! timeout 2 systemctl --user start --no-block night-mode-restore.service; then
        printf 'monitors: could not enqueue night-mode restore\n' >&2
    fi
    timeout 5 "$EXTRAS" wake >/dev/null 2>&1 || true
    if [ -x "$RGB_SYNC" ]; then
        "$RGB_SYNC" >/dev/null 2>&1 </dev/null || true
    fi
}

state() {
    hyprctl -j monitors | grep -o '"dpmsStatus": *[a-z]*' | head -1 |
        grep -q true && echo on || echo off
}

case "${1:-toggle}" in
    off)    off ;;
    on)     on ;;
    toggle) [ "$(state)" = on ] && off || on ;;
    state)  state ;;
    *)      echo "monitors.sh [off|on|toggle|state]" >&2; exit 1 ;;
esac
