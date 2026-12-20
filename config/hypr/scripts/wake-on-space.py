#!/usr/bin/env python3
"""Гасит экраны и ждёт, пока демон скажет, что нажали пробел.

Запускается из monitors.sh, руками звать незачем. Разделение на этот клиент и
демон нужно из-за прав: читать /dev/input/event* сессия не может и не должна
(это был бы кейлоггер для любого процесса, запущенного от твоего имени), а
разговаривать с Hyprland может только она — сокет композитора лежит в её
$XDG_RUNTIME_DIR. Поэтому клавиатуру слушает демон под отдельным
пользователем, а гасит и зажигает экраны этот клиент.
Заодно гасит RGB-подсветку в ноль: сразу ПЕРЕД dpms off ставит маркер-файл
(SCREEN_OFF_RGB_LOCK) и запускает обычный sync палитры — sync видит маркер и
сам выдаёт 0%. Маркер живёт всю темноту, так что фоновые sync'и (палитра,
night mode) во тьме не зажгут подсветку. При любом выходе из темноты маркер
снимается перед финальным полным ре-синком — цвет заново берётся из палитры,
запоминать «прежнее» состояние подсветки не нужно. Если маркер снять не
успели (SIGKILL), снимет его monitors.sh on; SIGTERM сознательно пропускает
очистку — пришедший следом `off` должен остаться тёмным.

Тем же переходом останавливает рендерер обоев, переключает профиль питания CPU
и поднимает термосторож с адаптивной кривой вентиляторов — всё это в
screen-off-extras.sh рядом; возврат делает он же в режиме wake.

Демон и его установка — в wake-on-space-daemon/ рядом.

    wake-on-space.py --probe   проверить, что демон отвечает (код 0/1)
    wake-on-space.py           погасить и ждать пробел
"""

import argparse
import os
import select
import socket
import subprocess
import sys
import time

SOCKET_PATH = "/run/wake-on-space/sock"
HYPRCTL = "hyprctl"
CONNECT_TIMEOUT = 2
POLL_TIMEOUT = 5
SCRIPT_DIR = os.path.dirname(os.path.realpath(__file__))
CONFIG_SCRIPTS_DIR = os.path.join(
    os.environ.get("XDG_CONFIG_HOME", os.path.join(os.path.expanduser("~"), ".config")),
    "hypr",
    "scripts",
)
# Подсветка на время темноты: скрипт, умеющий проталкивать палитру в OpenRGB.
# Сначала ищем рядом со скриптом, затем в ~/.config/hypr/scripts/.
_RGB_LOCAL = os.path.join(SCRIPT_DIR, "quickshell-openrgb-sync.sh")
RGB_SYNC = (
    _RGB_LOCAL
    if os.access(_RGB_LOCAL, os.X_OK)
    else os.path.join(CONFIG_SCRIPTS_DIR, "quickshell-openrgb-sync.sh")
)
# Маркер «экраны погашены»: путь переопределяемый, тот же, что в
# quickshell-openrgb-sync.sh и monitors.sh. Пока файл существует, sync держит
# подсветку на 0%, чем бы его ни дёргали фоном.
SCREEN_OFF_RGB_LOCK = os.environ.get(
    "SCREEN_OFF_RGB_LOCK",
    os.path.join(os.environ.get("XDG_RUNTIME_DIR", "/tmp"),
                 "screen-off-rgb.lock"))
# Экстра-переход тьмы: термосторож, профиль питания и старт/стоп обоев.
# Вызов синхронный — клиент живёт в transient-юните, который systemd вычищает
# на выходе, и фоновый ребёнок не пережил бы клиента, — но с таймаутом:
# зависший экстра-скрипт не должен задерживать ни гашение, ни пробуждение.
SCREEN_OFF_EXTRAS = os.path.join(SCRIPT_DIR, "screen-off-extras.sh")
EXTRAS_TIMEOUT = 5


def rgb_lock_create():
    """Поставить маркер тьмы (0% подсветки для всех sync'ов)."""
    try:
        with open(SCREEN_OFF_RGB_LOCK, "w"):
            pass
    except OSError:
        pass


def rgb_lock_remove():
    """Снять маркер тьмы перед восстановлением подсветки."""
    try:
        os.unlink(SCREEN_OFF_RGB_LOCK)
    except OSError:
        pass


def screen_off_extras(mode):
    """Переход тьмы («dark») или пробуждения («wake»): кулеры, питание, обои, сторож."""
    if not os.access(SCREEN_OFF_EXTRAS, os.X_OK):
        return
    try:
        subprocess.run([SCREEN_OFF_EXTRAS, mode], timeout=EXTRAS_TIMEOUT,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    except subprocess.TimeoutExpired:
        print(f"screen-off-extras {mode}: не уложился в {EXTRAS_TIMEOUT} с",
              file=sys.stderr)


def hypr(lua):
    subprocess.run([HYPRCTL, "eval", lua],
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def dpms_is_on():
    out = subprocess.run([HYPRCTL, "-j", "monitors"],
                         capture_output=True, text=True).stdout
    return '"dpmsStatus": true' in out


def rgb_sync(wait=False):
    """Протолкнуть палитру в OpenRGB; яркость решает сам sync-скрипт."""
    if not os.access(RGB_SYNC, os.X_OK):
        return None
    proc = subprocess.Popen([RGB_SYNC],
                            stdout=subprocess.DEVNULL,
                            stderr=subprocess.DEVNULL)
    if wait:
        proc.wait()
    return proc


class Lines:
    """Построчное чтение из сокета с таймаутом."""

    def __init__(self, sock):
        self.sock = sock
        self.buf = b""

    def readline(self, timeout):
        """Строка без \\n, "" если демон закрыл сокет, None если таймаут."""
        deadline = time.monotonic() + timeout
        while True:
            nl = self.buf.find(b"\n")
            if nl >= 0:
                line, self.buf = self.buf[:nl], self.buf[nl + 1:]
                return line.decode("utf-8", "replace").strip()
            left = deadline - time.monotonic()
            if left <= 0 or not select.select([self.sock], [], [], left)[0]:
                return None
            chunk = self.sock.recv(4096)
            if not chunk:
                return ""
            self.buf += chunk


def connect():
    """Подключается к демону и ждёт от него подтверждения готовности."""
    sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    sock.settimeout(CONNECT_TIMEOUT)
    sock.connect(SOCKET_PATH)
    sock.settimeout(None)
    lines = Lines(sock)
    reply = lines.readline(CONNECT_TIMEOUT)
    if reply != "armed":
        sock.close()
        raise OSError(f"демон ответил {reply!r}")
    return sock, lines


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--probe", action="store_true",
                    help="только проверить, что демон готов слушать клавиатуру")
    args = ap.parse_args()

    try:
        sock, lines = connect()
    except OSError as err:
        print(f"демон недоступен: {err}", file=sys.stderr)
        return 1
    if args.probe:
        sock.close()
        return 0

    rgb_lock_create()
    hypr('hl.dispatch(hl.dsp.dpms("off"))')
    screen_off_extras("dark")
    dim = rgb_sync()

    try:
        while True:
            try:
                line = lines.readline(POLL_TIMEOUT)
            except OSError:
                line = ""

            if line is None:
                if dpms_is_on():
                    return 0
                continue

            if line == "space":
                hypr('hl.dispatch(hl.dsp.dpms("on"))')
                return 0
            if line in ("", "no-keyboards"):
                hypr('hl.dispatch(hl.dsp.dpms("on"))')
                return 1
    finally:
        screen_off_extras("wake")
        rgb_lock_remove()
        # Keep DDC work outside the waker's cgroup and off the wake critical path.
        try:
            restored = subprocess.run(
                ["systemctl", "--user", "start", "--no-block",
                 "night-mode-restore.service"], timeout=2)
            if restored.returncode:
                print("night-mode restore could not be enqueued", file=sys.stderr)
        except (OSError, subprocess.TimeoutExpired) as err:
            print(f"night-mode restore could not be enqueued: {err}", file=sys.stderr)
        if dim is not None and dim.poll() is None:
            dim.wait()
        rgb_sync(wait=True)


if __name__ == "__main__":
    try:
        sys.exit(main())
    except KeyboardInterrupt:
        sys.exit(130)
