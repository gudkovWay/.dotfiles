#!/usr/bin/env bash
# Ночной режим: плавная рампа яркости мониторов (ddcutil, VCP 0x10),
# тёплый оттенок через hyprsunset и затемнение LED.
#
# Почему так:
#  * Движок — systemd-таймер, раз в минуту. Скрипт делает ровно один проход
#    и выходит: никакого внутреннего сна, чтобы юнит оставался oneshot и
#    переживал рестарты без риска задвоения процессов.
#  * «Последнее применённое» хранится в файле-стейте: между тиками процеcc
#    умирает, поэтому память можно держать только на диске. Квантование
#    (шаг фактора и температуры) нужно именно ради этого файла — оно
#    гарантирует, что в тихие минуты тик не дёргает железо вообще.
#  * Всё применение завёрнуто в «применять только изменение»: упавший
#    ddcutil не ломает ход — на следующем тике значение останется
#    «неприменённым» и повторится само.
#  * Файл-фактор для LED-синка пишется по общему контракту: одна строка
#    `%.3f`, 1.000 = день. Драйвер — единственный писатель; читает его
#    только quickshell-openrgb-sync.sh.
#
# Тестирование — только через PATH-стабы (fake ddcutil/hyprctl/синк),
# живое железо здесь не трогается.
set -euo pipefail

# --- Конфиг (env-переменные с дефолтами) ------------------------------------
# Границы кривой, минуты суток. Спуск идёт ЧЕРЕЗ полночь: NIGHT_START ->
# полночь -> NIGHT_BOTTOM, затем дно ДЕРЖИТСЯ до NIGHT_RISE, и только потом
# начинается подъём до NIGHT_END. Поэтому интервалы считаются в модульной
# арифметике +1440, а не «наивным» сравнением минут.
NIGHT_START="${NIGHT_START:-17:00}"      # начало спуска
NIGHT_BOTTOM="${NIGHT_BOTTOM:-21:00}"    # момент достижения дна
NIGHT_RISE="${NIGHT_RISE:-04:00}"        # конец удержания дна, начало подъёма
NIGHT_END="${NIGHT_END:-06:30}"          # возврат к 100%
NIGHT_MIN_FACTOR="${NIGHT_MIN_FACTOR:-0.5832}" # предыдущий минимум 0.648 минус 10%
NIGHT_TEMP_DAY="${NIGHT_TEMP_DAY:-6500}"
NIGHT_TEMP_NIGHT="${NIGHT_TEMP_NIGHT:-4500}"
NIGHT_TEMP_STEP="${NIGHT_TEMP_STEP:-50}" # квант температуры, K
NIGHT_GAMMA_MIN="${NIGHT_GAMMA_MIN:-100}" # compositor gamma at the monitor-brightness floor, %
NIGHT_RGB_STEP="${NIGHT_RGB_STEP:-0.01}" # квант фактора для LED
# Записи "модель:дневная база[:ночная яркость]", разделённые «;». Модель —
# как в `ddcutil detect` (EDID Model), выбор через `ddcutil --model` не
# зависит от порядка i2c-шин. Значения — по шкале VCP 0..100.
# Без отдельной ночной яркости цель = round(база * фактор); с ней —
# плавный переход от дневной базы к указанному ночному минимуму.
# Шкалы VCP у мониторов несравнимы (MSI при 70 визуально темнее Xiaomi при
# 14). Базы 91/14 заданы хозяином вечером 18.09 от яркости (70/11):
# день +30%. Минимальный фактор 0.5832 — исходный 0.72 × 0.9 × 0.9.
# Xiaomi — пресет User1 (50/47/44, слегка тёплый); гейны — только OSD.
# Ночной минимум MSI поднят 20 -> 40 (07.12). Причина: раньше gamma-слой
# hyprsunset лежал (мёртвый IPC), и пол 20 настраивался против голого DDC;
# теперь к нему добавляется композиторное затемнение (gamma 60..65%),
# и 20*0.65 превращало монитор в 21% дневной яркости против 42% у Xiaomi.
# 40 при том же gamma даёт ~29% дневной — ровно «заметно темнее, но читаемо».
#
# Тот же вечер, шаг второй: CTM-затемнение снято как источник «мутной гаммы»,
# и без него 40/9 оказались «слишком ярко» — слой ведь давал ~35% света.
# Поэтому полы опущены так, чтобы воспринимаемая яркость вернулась к прежней,
# но уже честной подсветкой: MSI 22, Xiaomi 6 (43% дневной против 44%).
#
# Шаг третий, по просьбе хозяина «ещё темнее»: полы ×0.65 — MSI 14, Xiaomi 4.
# Это уже нижний край, где подсветка ещё линейна относительно восприятия;
# следующий шаг (если попросят) — не полы, а NIGHT_GAMMA_MIN=90..85, чтобы
# поймать остаток не линейным умножением CTM, а плавной кривой рампы.
# An explicitly empty list disables physical DDC control (e.g. virtual outputs).
NIGHT_DISPLAYS="${NIGHT_DISPLAYS-Mi monitor:14:4;MAG 274QF X24:91:14}"
# Путь к LED-синку: по умолчанию сосед по каталогу — оба скрипта живут
# вместе, и переезд каталога не должен рвать связь.
NIGHT_RGB_SYNC="${NIGHT_RGB_SYNC:-$(dirname "$0")/quickshell-openrgb-sync.sh}"
# Backoff on transient DDC/I2C EIO errors during periodic timer ticks (seconds).
NIGHT_DDC_BACKOFF_BASE="${NIGHT_DDC_BACKOFF_BASE:-120}"
NIGHT_DDC_BACKOFF_MAX="${NIGHT_DDC_BACKOFF_MAX:-1800}"
# Suppress libddcutil's per-call syslog chatter (Wayland DPMS warnings & EIO
# retries); night-mode captures stderr itself and deduplicates errors.
NIGHT_DDCUTIL_SYSLOG="${NIGHT_DDCUTIL_SYSLOG:-NEVER}"

STATE_FILE="${XDG_RUNTIME_DIR:-/tmp}/night-mode.last"
FACTOR_FILE="${XDG_STATE_HOME:-$HOME/.local/state}/night-mode/factor"

# --- Вспомогательные функции -------------------------------------------------

# "HH:MM" -> минуты с полуночи. Ошибка формата = ошибка конфига, молчать
# нельзя: тихий выход оставил бы мониторы в ночном состоянии на весь день.
to_min() {
    local t="$1"
    [[ $t =~ ^([0-9]{1,2}):([0-9]{2})$ ]] || {
        printf 'night-mode: bad time %q\n' "$t" >&2
        return 1
    }
    local h=${BASH_REMATCH[1]} m=${BASH_REMATCH[2]}
    (( 10#$h < 24 && 10#$m < 60 )) || {
        printf 'night-mode: bad time %q\n' "$t" >&2
        return 1
    }
    echo $(( 10#$h * 60 + 10#$m ))
}

# Фактор и температура (identity днём). Только на спуске добавляем
# прошедшие минуты и длину спуска для независимой кривой DDC.
# Вся математика — в целых числах: квантование всё равно целочисленное,
# а дробная арифметика в bash только добавила бы зависимости.
curve() {
    local now=$1
    local start bottom rise end
    start=$(to_min "$NIGHT_START")
    bottom=$(to_min "$NIGHT_BOTTOM")
    rise=$(to_min "$NIGHT_RISE")
    end=$(to_min "$NIGHT_END")

    # Приводим всё к одной оси «от старта»: точка ночи, чья минута суток
    # меньше старта, лежит на СЛЕДУЮЩИЕ сутки (+1440); большая — в те же
    # (22:00 при старте 18:00). Между NIGHT_END и NIGHT_START — день.
    local ax
    ax() { if (( $1 > start )); then echo "$1"; else echo $(( $1 + 1440 )); fi; }
    local bot_low rise_at end_at
    bot_low=$(ax "$bottom")
    rise_at=$(ax "$rise")
    end_at=$(ax "$end")

    local t
    if (( now >= start )); then
        t=$now
    elif (( now < end )); then
        t=$(( now + 1440 ))
    else
        echo "1.000"; echo "identity"; return
    fi

    local span frac_num
    if (( t < bot_low )); then
        # Спуск: start -> дно. Фактор падает от 1 к минимуму, температура —
        # от дневной к ночной.
        span=$(( bot_low - start ))
        frac_num=$(( (t - start) * 1000 / span )) # 0..1000, тысячные
        emit "down" "$frac_num"
        printf '%d\n' "$(( t - start ))" "$span"
    elif (( t < rise_at )); then
        # Удержание дна: минимум и ночная температура без движения —
        # отдельный сегмент, чтобы подъём не начинался раньше NIGHT_RISE.
        # Дно = спуск, дошедший до конца (frac=1000): тот же emit, без
        # дублирования форматирования.
        emit "down" 1000
    else
        # Подъём: rise -> end на общей оси.
        span=$(( end_at - rise_at ))
        frac_num=$(( (t - rise_at) * 1000 / span ))
        emit "up" "$frac_num"
    fi
}

# По направлению (down|up) и доле интервала (0..1000) эхо фактора и
# целевой температуры (или слова identity: температура не ниже дневной
# означает «CTM отключён», даже внутри первого мига спуска).
emit() {
    local dir=$1 frac_num=$2
    local min_f
    min_f=$(awk -v x="$NIGHT_MIN_FACTOR" 'BEGIN{ printf "%.0f", x*1000 }')
    local f_num
    if [[ $dir == down ]]; then
        f_num=$(( 1000 - (1000 - min_f) * frac_num / 1000 ))
    else
        f_num=$(( min_f + (1000 - min_f) * frac_num / 1000 ))
    fi
    awk -v f="$f_num" -v d="$NIGHT_TEMP_DAY" -v n="$NIGHT_TEMP_NIGHT" \
        -v frac="$frac_num" -v dir="$dir" 'BEGIN{
        printf "%.3f\n", f/1000
        if (dir == "down") t = d + (n - d) * frac / 1000
        else               t = n + (d - n) * frac / 1000
        if (t >= d) print "identity"
        else printf "%.0f\n", t
    }'
}

# Hyprsunset's temperature filter alone does not dim the rendered image.
# Hardware DDC brightness is still applied below, but HDR-capable outputs can
# ignore its visual effect, so a compositor-side floor exists as a second,
# independent dimming path; identity restores the daylight matrix.
#
# Умолчание переведено 60 -> 100 (07.12): CTM-«gamma» в hyprsunset — это
# линейное умножение всей матрицы, а не кривая. Сложенное с аппаратным
# затемнением (MSI: пол 40 из 100 плюс gamma 65%) оно даёт ровно тот эффект,
# на который жаловался хозяин — «дело не в яркости, а в гамме»: картинка
# не столько темнеет, сколько мутнеет и теряет контраст. DDC-подсветка
# затемняет без потери контраста и остаётся единственным источником
# затемнения; 100 = слой выключен, но остаётся аварийным путём для выходов,
# которые игнорируют VCP 0x10.
gamma_target() {
    awk -v f="$1" -v m="$NIGHT_MIN_FACTOR" -v g="$NIGHT_GAMMA_MIN" 'BEGIN{
        if (f >= 1) target = 100
        else if (f <= m) target = g
        else target = g + (100 - g) * (f - m) / (1 - m)
        printf "%.0f", target
    }'
}

# Отдельный ночной минимум использует то же расписание и прогресс кривой,
# но не меняет дневную базу или затемнение остальных потребителей.
display_target() {
    local base=$1 minimum=$2 factor=$3
    awk -v b="$base" -v n="$minimum" -v f="$factor" \
        -v elapsed="${4:-0}" -v span="${5:-0}" -v m="$NIGHT_MIN_FACTOR" 'BEGIN{
        m = sprintf("%.0f", m * 1000) / 1000
        # За 15 минут снимаем 30% дневной яркости, затем замедляемся
        # к минимуму. Для короткого спуска оставляем линейный переход.
        if (span > 15) {
            if (n == "") n = b * m
            knee = 0.7 * b
            if (knee < n) knee = n
            if (elapsed <= 15) target = b + (knee - b) * elapsed / 15
            else target = n + (knee - n) * ((span - elapsed) / (span - 15)) ^ 2
        }
        else if (n == "") target = b * f
        else if (f >= 1) target = b
        else target = n + (b - n) * (f - m) / (1 - m)
        printf "%.0f", target
    }'
}

# RGB keeps the linear schedule and its own 5% minimum.
rgb_target() {
    awk -v f="$1" -v m="$NIGHT_MIN_FACTOR" -v s="$NIGHT_RGB_STEP" 'BEGIN{
        m = sprintf("%.0f", m * 1000) / 1000
        if (f >= 1) target = 1
        else if (f <= m) target = 0.05
        else target = 0.05 + 0.95 * (f - m) / (1 - m)
        target = int(target / s + 0.0001) * s
        if (target < 0.05) target = 0.05
        if (f >= 1) target = 1
        printf "%.3f", target
    }'
}

# --- Режим print --------------------------------------------------------------
if [[ ${1:-} == print ]]; then
    now_min=$(to_min "${2:-$(date +%H:%M)}")
    readarray -t res < <(curve "$now_min")
    echo "factor: ${res[0]}"
    echo "rgb-factor: $(rgb_target "${res[0]}")"
    if [[ ${res[1]} == identity ]]; then
        echo "temp: identity"
    else
        echo "temp: ${res[1]}K"
    fi
    IFS=';' read -ra displays <<<"$NIGHT_DISPLAYS"
    for pair in "${displays[@]}"; do
        IFS=':' read -r spec base minimum <<<"$pair"
        target=$(display_target "$base" "$minimum" "${res[0]}" "${res[@]:2}")
        echo "display: $spec -> $target"
    done
    exit 0
fi

# --- Применение (один проход) --------------------------------------------------
case "${1:-apply}" in
    apply|restore) ;;
    *) printf 'usage: night-mode.sh [apply|restore|print [HH:MM]]\n' >&2; exit 2 ;;
esac

mkdir -p "$(dirname "$STATE_FILE")"
exec 9>"${STATE_FILE}.lock"
flock -w 10 9 || { printf 'night-mode: another pass is still running\n' >&2; exit 75; }
restore_pending="${STATE_FILE}.restore"
[[ ${1:-} != restore ]] || touch "$restore_pending"
restore=false
if [[ -e $restore_pending ]]; then
    restore=true
    # A failed restore must also invalidate the next timer tick, not just this pass.
    sed -i '/^DISPLAY:/d;/^FACTOR=/d;/^DDCBACKOFF:/d' "$STATE_FILE" 2>/dev/null || [[ ! -e $STATE_FILE ]]
fi

desktops=":${XDG_CURRENT_DESKTOP:-}:"
if [[ $desktops == *":Hyprland:"* ]]; then
    ready=false
    attempts=1
    [[ $restore != true ]] || attempts=10
    for (( attempt=0; attempt<attempts; attempt++ )); do
        if outputs=$(timeout 0.3 hyprctl -j monitors 2>/dev/null) &&
                jq -e --argjson awake "$restore" \
                    'length > 0 and all(.[]; .disabled == false and .width > 0 and .height > 0 and (if $awake then .dpmsStatus == true else true end))' \
                    <<<"$outputs" >/dev/null; then
            ready=true
            break
        fi
        [[ $restore != true ]] || sleep 0.2
    done
    if [[ $ready != true ]]; then
        printf 'night-mode: session outputs are not ready; pending restore retained\n' >&2
        exit 75
    fi
else
    printf 'night-mode: graphical session is not ready (XDG_CURRENT_DESKTOP=%s)\n' "${XDG_CURRENT_DESKTOP:-<empty>}" >&2
    exit 75
fi
result=0

now_min=$(to_min "$(date +%H:%M)")
readarray -t res < <(curve "$now_min")
# Пустой вывод curve = сломанный конфиг времён (to_min уже кричал в stderr).
# Без guard пустой фактор превратился бы в 0.000: LED гаснут, мониторы в ноль.
(( ${#res[@]} == 2 || ${#res[@]} == 4 )) || { printf 'night-mode: curve failed\n' >&2; exit 1; }
factor=${res[0]}
temp_target=${res[1]}

rgb_factor=$(rgb_target "$factor")
# Квантование температуры до NIGHT_TEMP_STEP, кроме дня (день = identity).
if [[ $temp_target == identity ]]; then
    temp_action="identity"
else
    temp_action=$(awk -v t="$temp_target" -v s="$NIGHT_TEMP_STEP" 'BEGIN{
        printf "%.0f", int(t / s + 0.5) * s
    }')
fi

# Стейт «последнее применённое». С guard на source: файл в XDG_RUNTIME_DIR,
# но привычка сорсить без проверки — источник неприятностей.
last_applied() {
    local key=$1
    [[ -r $STATE_FILE ]] || return 1
    # Имя ключа формируем сами, значения берём только из KEY=VAL-строк.
    local line
    line=$(sed -n "s/^${key}=//p" "$STATE_FILE" | head -n1)
    [[ -n $line ]] || return 1
    echo "$line"
}

mkdir -p "$(dirname "$STATE_FILE")"
touch "$STATE_FILE"

# --- c) Температура -------------------------------------------------------------
# Температура применяется КАЖДЫЙ тик безусловно, в отличие от ddcutil и LED:
# бэкенд могут перезапустить или пережить ребут, его CTM слетит к дефолту,
# а стейт «уже применено» этого не заметит. Повторная установка того же
# значения восстанавливает фильтр после перезапуска hyprsunset.
# Сообщаем только о первом сбое серии (TEMPFAIL в STATE_FILE).
temp_ok=false
temp_error=""
if command -v hyprctl >/dev/null 2>&1; then
    temp_backend="hyprland"
    # Успех — только по коду выхода hyprctl; exit 0 с warning в stderr
    # провалом не считается, но текст печатаем как диагностику.
    #
    # Оба потока забираем в переменную НЕ как `2>&1 >/dev/null`: hyprctl
    # печатает «Couldn't connect to …» в stdout, и старая перекачка молча
    # съедала текст ошибки — серия становилась «unknown error», а
    # самолечение ниже (оно ищет «Couldn't connect») не срабатывало никогда.
    # Живой случай 07.12: сокет hyprsunset остался от прошлого инстанса
    # Hyprland, тик падал 40 минут, оттенок и gamma не применялись.
    if [[ $temp_action == identity ]]; then
        # `identity` снимает только CTM: gamma живёт отдельным профилем и
        # сама не возвращается, поэтому день обязан выставить её на 100%
        # явно — иначе после первой ночи композитор остаётся затемнённым
        # до перезапуска демона.
        if temp_error=$(timeout 5 hyprctl hyprsunset identity 2>&1) &&
                gamma_error=$(timeout 5 hyprctl hyprsunset gamma 100 2>&1); then
            temp_ok=true
            temp_error=""
        else
            temp_error="hyprctl hyprsunset identity: ${temp_error:-${gamma_error:-unknown error}}"
        fi
    else
        if temp_error=$(timeout 5 hyprctl hyprsunset temperature "$temp_action" 2>&1) &&
                gamma_error=$(timeout 5 hyprctl hyprsunset gamma "$(gamma_target "$factor")" 2>&1); then
            temp_ok=true
            temp_error=""
        else
            temp_error="hyprctl hyprsunset filter update failed: ${temp_error:-${gamma_error:-unknown error}}"
        fi
    fi
else
    temp_backend="none"
    temp_error="night-mode: для настройки температуры в Hyprland нужен hyprctl"
fi

# Самолечение: после перезахода в сессию у hyprsunset остаётся сокет от прошлого
# инстанса Hyprland, и hyprctl не может к нему подключиться. Один перезапуск
# демона (respawn вернёт его с текущим окружением) лечит серию, не дожидаясь релогина.
if [[ $temp_ok != true && $temp_error == *"Couldn't connect"* ]]; then
    if timeout 5 pkill -x hyprsunset; then
        # respawn.sh поднимает демон только через sleep 1 после выхода, а
        # новому процессу нужно ещё привязаться к wayland и создать сокет:
        # прежний сон 0.6 с заканчивался раньше демона, повтор падал так же,
        # и серия жила до следующего тика. Ждём до 10 с, проверяя сокет
        # собственным запросом, а не по появлению файла.
        healed=false
        for (( heal_try = 0; heal_try < 20; heal_try++ )); do
            sleep 0.5
            if [[ $temp_action == identity ]]; then
                temp_error=$(timeout 5 hyprctl hyprsunset identity 2>&1) || continue
                gamma_error=$(timeout 5 hyprctl hyprsunset gamma 100 2>&1) || continue
            else
                temp_error=$(timeout 5 hyprctl hyprsunset temperature "$temp_action" 2>&1) || continue
                gamma_error=$(timeout 5 hyprctl hyprsunset gamma "$(gamma_target "$factor")" 2>&1) || continue
            fi
            healed=true
            break
        done
        if [[ $healed == true ]]; then
            temp_ok=true
            temp_error=""
        fi
    fi
fi

if [[ $temp_ok == true ]]; then
    # Успех или явный deferred: серию сбоев снимаем. Диагностику из вывода
    # (например, deferred native) печатаем, но железом это не считаем.
    sed -i '/^TEMPFAIL=/d' "$STATE_FILE"
    [[ -z $temp_error ]] || printf 'night-mode: temperature diagnostic:\n%s\n' \
        "$temp_error" >&2
else
    result=1
    temp_series="${temp_backend}:${WAYLAND_DISPLAY:-}:${temp_action}"
    if [[ $(last_applied TEMPFAIL || true) != "$temp_series" ]]; then
        printf 'night-mode: temperature failed (%s):\n%s\n' \
            "$temp_series" "$temp_error" >&2
        sed -i '/^TEMPFAIL=/d' "$STATE_FILE"
        echo "TEMPFAIL=$temp_series" >>"$STATE_FILE"
    fi
fi
# --- a) LED: файл-фактор + вызов синка ----------------------------------------
if [[ $(last_applied FACTOR || true) != "$rgb_factor" ]]; then
    mkdir -p "$(dirname "$FACTOR_FILE")"
    printf '%.3f\n' "$rgb_factor" >"$FACTOR_FILE"
    if "$NIGHT_RGB_SYNC"; then
        sed -i '/^FACTOR=/d' "$STATE_FILE"
        echo "FACTOR=$rgb_factor" >>"$STATE_FILE"
    else
        # Синк упал — факт применения не фиксируем: следующий тик повторит.
        printf 'night-mode: RGB sync failed\n' >&2
        result=1
    fi
fi

# Check whether the display is powered on (DPMS active) in the cached
# `hyprctl -j monitors` output. When outputs carry a `model` field (real
# Hyprland), match the exact monitor model; for minimal stubs without `model`,
# fall back to checking whether any output is awake.
display_is_awake() {
    local model=$1 monitors_json=$2
    [[ -n $monitors_json ]] || return 0
    jq -e --arg model "$model" '
        if any(.[]; has("model")) then
            any(.[]; .model == $model and .disabled == false and .dpmsStatus == true)
        else
            any(.[]; .disabled == false and (.dpmsStatus // true) == true)
        end
    ' <<<"$monitors_json" >/dev/null 2>&1
}

is_transient_ddc_eio() {
    local err=$1
    [[ $err =~ (EIO|DDCRC_IO|ddc_write_read|DDC[[:space:]]communication[[:space:]]failed|Display[[:space:]]not[[:space:]]found|i2c|timed[[:space:]]out) ]]
}

# --- b) Мониторы ---------------------------------------------------------------
now_epoch="${NIGHT_NOW_EPOCH:-$(date +%s)}"
ddc_opts=()
[[ -z $NIGHT_DDCUTIL_SYSLOG ]] || ddc_opts+=(--syslog="$NIGHT_DDCUTIL_SYSLOG")
IFS=';' read -ra displays <<<"$NIGHT_DISPLAYS"
for pair in "${displays[@]}"; do
    [[ -n $pair ]] || continue
    IFS=':' read -r spec base minimum <<<"$pair"
    target=$(display_target "$base" "$minimum" "$factor" "${res[@]:2}")
    key="DISPLAY:${spec}"
    failkey="DDCFAIL:${spec}"
    backoffkey="DDCBACKOFF:${spec}"
    if [[ $(last_applied "$key" || true) != "$target" ]]; then
        if [[ $restore != true ]]; then
            # Skip sleeping/DPMS-off displays cleanly: on Wayland libddcutil
            # cannot trust DRM sysfs DPMS state and hits sleeping i2c buses
            # with EIO every 60s. Leaving DISPLAY unset guarantees the target
            # applies as soon as the monitor wakes up.
            if ! display_is_awake "$spec" "${outputs:-}"; then
                continue
            fi
            # Respect active transient EIO backoff window on periodic ticks.
            if backoff_val=$(last_applied "$backoffkey"); then
                backoff_until=${backoff_val%%:*}
                if [[ $backoff_until =~ ^[0-9]+$ ]] && (( now_epoch < backoff_until )); then
                    continue
                fi
            fi
        fi
        # Модель монитора содержит пробелы — передаём как один аргумент,
        # чтобы она не разрывалась на слова.
        #
        # Ошибку ddcutil (трейс стека на ~80 строк: EIO на i2c-шине и т.п.)
        # в журнал даём только при ПЕРВОЙ неудаче для этого целевого
        # значения: тик повторяет setvcp каждую минуту, и без затейки каждый
        # повтор плескал бы трейс заново — файлы журнала ротировались за
        # часы (инцидент 19.09: 4083 строки ddcutil на 25 минут архива).
        # Успех или смена цели затейку снимает: новая серия сбоев снова
        # станет заметной. Ретраи при этом не меняются — только тишина.
        # После DPMS MSI может отдавать верный VCP 10 при яркой подсветке.
        # Нужна смена значения. Даже при ошибке первого шага возвращаем цель.
        step_ok=true
        if [[ $restore == true && $spec == 'MAG 274QF X24' ]]; then
            adjacent=$(( target > 0 ? target - 1 : 1 ))
            if ! step_err=$(timeout 10 ddcutil "${ddc_opts[@]}" --model "$spec" setvcp 10 "$adjacent" 2>&1); then
                step_ok=false
            fi
        fi

        applied=false
        ddc_rc=0
        if err=$(timeout 10 ddcutil "${ddc_opts[@]}" --model "$spec" setvcp 10 "$target" 2>&1); then
            applied=true
            if [[ $step_ok == false ]]; then
                applied=false
                err="wake brightness step failed: $step_err"
            elif [[ $restore == true ]]; then
                if current=$(timeout 10 ddcutil "${ddc_opts[@]}" --model "$spec" --brief getvcp 10 2>&1); then
                    value=$(awk '$1 == "VCP" && $2 == "10" && $3 == "C" { print $4 }' <<<"$current")
                    if [[ $value != "$target" ]]; then
                        applied=false
                        err="brightness readback mismatch: expected $target, got $current"
                    fi
                else
                    applied=false
                    err="brightness readback failed: $current"
                fi
            fi
        else
            ddc_rc=$?
            [[ -n $err ]] || err="ddcutil exited with code $ddc_rc"
        fi
        if [[ $applied == true ]]; then
            sed -i "/^${key}=/d;/^${failkey}=/d;/^${backoffkey}=/d" "$STATE_FILE"
            echo "${key}=${target}" >>"$STATE_FILE"
        elif [[ $restore != true ]] && { (( ddc_rc == 124 )) || is_transient_ddc_eio "$err"; }; then
            prev_count=0
            if backoff_val=$(last_applied "$backoffkey"); then
                prev_count=${backoff_val##*:}
                [[ $prev_count =~ ^[0-9]+$ ]] || prev_count=0
            fi
            fail_count=$(( prev_count + 1 ))
            delay=$NIGHT_DDC_BACKOFF_BASE
            for (( b = 1; b < fail_count && delay < NIGHT_DDC_BACKOFF_MAX; b++ )); do
                delay=$(( delay * 2 ))
            done
            (( delay <= NIGHT_DDC_BACKOFF_MAX )) || delay=$NIGHT_DDC_BACKOFF_MAX
            next_try=$(( now_epoch + delay ))
            sed -i "/^${backoffkey}=/d" "$STATE_FILE"
            echo "${backoffkey}=${next_try}:${fail_count}" >>"$STATE_FILE"
            if [[ $(last_applied "$failkey" || true) != "$target" ]]; then
                printf 'night-mode: ddcutil transient EIO for %s (target %s); backing off %ss:\n%s\n' \
                    "$spec" "$target" "$delay" "$err" >&2
                sed -i "/^${failkey}=/d" "$STATE_FILE"
                echo "${failkey}=$target" >>"$STATE_FILE"
            fi
        else
            result=1
            if [[ $(last_applied "$failkey" || true) != "$target" ]]; then
                printf 'night-mode: ddcutil failed for %s (target %s):\n%s\n' \
                    "$spec" "$target" "$err" >&2
                sed -i "/^${failkey}=/d" "$STATE_FILE"
                echo "${failkey}=$target" >>"$STATE_FILE"
            fi
        fi
    fi
done


if [[ $result == 0 ]]; then
    rm -f "$restore_pending"
fi
exit "$result"
