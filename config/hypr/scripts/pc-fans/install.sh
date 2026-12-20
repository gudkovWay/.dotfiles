#!/usr/bin/env bash
# Установка подсистемы кулеров: драйвер it87, права на запись в ШИМ, проверка.
#
#   sudo bash ~/.config/hypr/scripts/pc-fans/install.sh
#
# Идемпотентен: повторный запуск перезаписывает те же файлы тем же
# содержимым, зря не перезагружает модуль и заново ставит права. Нужен root —
# раскладывает файлы в /etc и /usr/local/lib и грузит модуль ядра.
#
# ЧТО КЛАДЁТ
#   /etc/modprobe.d/pc-fans.conf       options it87 ignore_resource_conflict=1
#   /etc/modules-load.d/pc-fans.conf   грузить it87 при старте
#   /usr/local/lib/pc-fans/grant.sh    выдача группе q записи в pwm*
#   /etc/udev/rules.d/99-pc-fans.rules зовёт grant.sh на каждое hwmon-устройство
#
# ПОЧЕМУ ignore_resource_conflict. Gigabyte держит регион Super I/O под ACPI, и
# без этого параметра драйвер отказывается брать чип (resource conflict в
# dmesg): каналов ШИМ в /sys не появляется вовсе, и управлять нечем.
#
# ПОЧЕМУ МОДУЛЬ ПЕРЕЗАГРУЖАЕТСЯ ПРИ ЧУЖИХ ПАРАМЕТРАХ. probe.sh перебирает
# варианты с force_id — с ним драйвер считает чип другой моделью, и запись в
# pwm пошла бы по чужим адресам. Модуль, загруженный не с нашими параметрами,
# выгружается и грузится заново; если выгрузить не удалось, дальше печатается
# запрет на запись, а не «всё хорошо».
#
# ПОЧЕМУ ПРАВА СТАВЯТСЯ И СЕЙЧАС, И ПРАВИЛОМ. Правило udev сработает на
# следующей загрузке (и на любое добавление hwmon), но проверять установку
# нужно в тот же запуск — поэтому grant.sh зовётся ещё и отсюда руками.
set -euo pipefail

[ "${EUID:-$(id -u)}" -eq 0 ] || {
    echo "Нужен root: sudo bash $0" >&2
    exit 1
}

SELF="$(dirname "$(readlink -f "$0")")"
# Корень sysfs переопределяется только для проверок на фейковом дереве;
# модуль ядра ищется всегда в /sys — он не часть дерева-заглушки.
SYSFS_ROOT="${PC_FANS_SYSFS:-/sys}"
LIB=/usr/local/lib/pc-fans

install -D -o root -g root -m 0644 "$SELF/it87.conf"              /etc/modprobe.d/pc-fans.conf
install -D -o root -g root -m 0644 "$SELF/modules-load-it87.conf" /etc/modules-load.d/pc-fans.conf
install -D -o root -g root -m 0755 "$SELF/grant.sh"               "$LIB/grant.sh"
install -D -o root -g root -m 0644 "$SELF/99-pc-fans.rules"       /etc/udev/rules.d/99-pc-fans.rules
echo "Файлы разложены: modprobe.d, modules-load.d, udev.rules, $LIB/grant.sh"

# Модуль: перезагружаем явно. Сверить параметры через sysfs нельзя — у этого
# драйвера (it87-dkms-git, форк Frank Crawford) параметры объявлены без прав
# доступа, и каталога /sys/module/it87/parameters нет вовсе. Гадать «тот ли
# mmio включён» нечем, а контроль ШИМ на новых платах Gigabyte держится именно
# на mmio (см. README форка: «necessary for fan control with newer Gigabyte
# motherboards»); секунда простоя датчиков на установке дешевле молчаливо
# неработающего управления. Если выгрузить не удалось (модуль занят),
# продолжаем с тем, что есть, и не притворяемся, что всё в порядке.
if [ -d /sys/module/it87 ]; then
    if rmmod it87 2>/dev/null; then
        echo "Модуль it87 перезагружен с параметрами из modprobe.d."
    else
        echo "ВНИМАНИЕ: it87 загружен и не выгружается — параметры не применял." >&2
    fi
fi
modprobe it87

udevadm control --reload
udevadm trigger --subsystem-match=hwmon

# Чип ищем по имени, а не по номеру hwmon: номера плавают между загрузками.
chip=""
for base in "$SYSFS_ROOT"/class/hwmon/hwmon*; do
    [ -r "$base/name" ] || continue
    case "$(cat "$base/name")" in
        it8*) chip="$base"; break ;;
    esac
done
if [ -z "$chip" ]; then
    echo "Чип it87 не появился после modprobe — управлять вентиляторами нечем." >&2
    echo "dmesg про it87:" >&2
    dmesg 2>&1 | grep -i it87 | tail -n 20 >&2 || true
    echo "Если там resource conflict — проверь /etc/modprobe.d/pc-fans.conf." >&2
    echo "Если чип не опознан вовсе — нужен внешний драйвер:" >&2
    echo "  linux-it87-dkms-git (AUR) + linux-cachyos-headers, затем повторный запуск." >&2
    exit 1
fi
echo "Чип: $(cat "$chip/name") ($chip)"

# Проверка, что управление вообще может работать. Форк it87 (it87-dkms-git)
# даёт имя с идентификатором чипа — it8689_90060606, — а модуль из ядра
# отдаёт просто it8689. Разница не косметическая: у модуля из ядра нет
# MMIO-моста, и на этой плате его записи в pwm принимаются, читаются обратно
# и НЕ двигают обороты (замерено 21.09.2026). Молчаливое «установка прошла» в
# этом случае хуже предупреждения: тихий профиль будет делать вид, что
# работает.
case "$(cat "$chip/name")" in
    *_*) ;;
    *)
        echo "ВНИМАНИЕ: драйвер it87 загружен из ядра — управление кулерами на этой" >&2
        echo "плате он не поддерживает (нет MMIO-моста): записи в pwm не двигают обороты." >&2
        echo "Нужен пакет it87-dkms-git (AUR): paru -S it87-dkms-git, затем повторить установку." >&2
        ;;
esac

# Права — сразу, не дожидаясь события udev.
"$LIB/grant.sh" "$chip" || {
    echo "grant.sh не смог выдать права — проверь группу q" >&2
    exit 1
}

# Проверка, что права достались не только root: запись в pwm* выдаёт группе q
# udev-правило, и без неё тихий профиль из сессии не заработает.
sample=""
for pwm in "$chip"/pwm[0-9] "$chip"/pwm[1-9][0-9]; do
    [ -f "$pwm" ] || continue
    sample="$pwm"
    break
done
if [ -z "$sample" ]; then
    echo "У чипа нет ни одного pwm-канала — это сенсорный драйвер, не управляющий." >&2
    exit 1
fi
if runuser -u q -- test -w "$sample" 2>/dev/null; then
    echo "Права: пользователь q может писать в $sample — ок"
else
    echo "Права: q НЕ может писать в $sample — udev-правило не сработало." >&2
    echo "Проверь /etc/udev/rules.d/99-pc-fans.rules и $LIB/grant.sh." >&2
    exit 1
fi

# Таблицу печатает тот же скрипт, что работает в бою: вторая реализация
# обхода sysfs здесь уже один раз разошлась с рабочей (пустой FANS ронял
# разбор ролей), а при пустой раскладке `status` перечисляет все каналы чипа
# — ровно то, по чему каналы и опознаются.
echo
PC_FANS_SYSFS="$SYSFS_ROOT" bash "$SELF/pc-fans.sh" status || true

echo
echo "Дальше: заполни раскладку каналов в $SELF/pc-fans.conf по этой таблице"
echo "(роль pump — помпа, её не трогают ни свуп, ни тихий профиль), затем"
echo "калибровка: bash $SELF/sweep.sh из-под своего пользователя."
