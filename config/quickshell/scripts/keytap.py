#!/usr/bin/env python3
# Prints one character per typing key press on any keyboard, for typing sounds:
# "e" for enter, "b" for space, backspace, delete and tab, "k" for the rest.
# Arrows, Esc, F-keys and shortcuts stay quiet, except Ctrl+Backspace.
# Held characters and Backspace repeat after the compositor's delay.
# Which key it was is never printed.
# Needs read access to /dev/input (the "input" group).
import json, os, re, select, struct, subprocess, sys, time

EVENT = struct.Struct("llHHi")
ENTER = {28, 96}
BACKSPACE = 14
BIG = {BACKSPACE, 15, 57, 111}  # backspace, tab, space, delete
# Letters, digits, punctuation and the keypad
TYPING = set(range(2, 14)) | set(range(16, 28)) | set(range(30, 42)) | set(range(43, 54)) | {55, 86, 98} | set(range(71, 84)) | ENTER | BIG
REPEATING = TYPING - ENTER - {15, 111}  # Tab and Delete only sound on press.
# Ctrl, Alt, Super: shortcuts stay quiet except Ctrl+Backspace.
CTRL = {29, 97}
MODS = {29, 97, 56, 100, 125, 126}
held_mods = set()


def allows_sound(code):
    return not held_mods or (code == BACKSPACE and all(mod in CTRL for _, mod in held_mods))


def sound_for(code):
    return "e" if code in ENTER else "b" if code in BIG else "k"


# Wayland clients repeat keys according to Hyprland, not the kernel's EV_KEY repeat.
def repeat_settings():
    try:
        delay = json.loads(subprocess.check_output(["hyprctl", "-j", "getoption", "input:repeat_delay"], timeout=2))["int"]
        rate = json.loads(subprocess.check_output(["hyprctl", "-j", "getoption", "input:repeat_rate"], timeout=2))["int"]
        return max(0, delay) / 1000, max(0, rate)
    except (OSError, ValueError, KeyError, subprocess.SubprocessError):
        return 0.6, 25

repeat_delay, repeat_rate = repeat_settings()
# Sound every second repeat at the default 25 Hz, without changing typing speed.
repeat_interval = (max(1, round(repeat_rate * 0.08)) / repeat_rate) if repeat_rate else 0
repeat_key = None
next_repeat = None


KEY_Q, KEY_A, KEY_SPACE = 16, 30, 57


def key_bits(block):
    # The B: KEY= bitmap as one integer, bit n = key code n (words are listed high to low)
    m = re.search(r"B: KEY=(.*)", block)
    value = 0
    for word in (m.group(1).split() if m else []):
        value = (value << 64) | int(word, 16)
    return value


def keyboards():
    found = set()
    try:
        text = open("/proc/bus/input/devices").read()
    except OSError:
        return found
    for block in text.split("\n\n"):
        handlers = re.search(r"H: Handlers=(.*)", block)
        keys = key_bits(block)
        # Letters and space: a real keyboard, not a power button, PC speaker or mouse.
        # Not LEDs: a keyboard can send its keys on an interface without LEDs.
        if handlers and all(keys >> k & 1 for k in (KEY_Q, KEY_A, KEY_SPACE)):
            for h in handlers.group(1).split():
                if h.startswith("event"):
                    found.add("/dev/input/" + h)
    return found


fds = {}
last_scan = 0
while True:
    if time.monotonic() - last_scan > 5:
        last_scan = time.monotonic()
        for path in keyboards() - set(fds.values()):
            try:
                fds[os.open(path, os.O_RDONLY | os.O_NONBLOCK)] = path
            except OSError:
                pass
    if not fds:
        time.sleep(5)
        continue
    timeout = 5 if next_repeat is None else max(0, min(5, next_repeat - time.monotonic()))
    ready, _, _ = select.select(list(fds), [], [], timeout)
    for fd in ready:
        try:
            data = os.read(fd, EVENT.size * 64)
        except OSError:
            os.close(fd)
            del fds[fd]
            held_mods = {key for key in held_mods if key[0] != fd}
            if repeat_key is not None and repeat_key[0] == fd:
                repeat_key = next_repeat = None
            continue
        out = ""
        for i in range(0, len(data) - EVENT.size + 1, EVENT.size):
            _, _, type_, code, value = EVENT.unpack_from(data, i)
            if type_ != 1:
                continue
            key = fd, code
            if code in MODS:
                if value:
                    held_mods.add(key)
                else:
                    held_mods.discard(key)
            elif value == 0 and key == repeat_key:
                repeat_key = next_repeat = None
            elif value == 1 and code in TYPING:
                audible = allows_sound(code)
                if audible:
                    out += sound_for(code)
                if repeat_rate and code in REPEATING and (audible or code == BACKSPACE):
                    repeat_key = key
                    next_repeat = time.monotonic() + repeat_delay
        if out:
            sys.stdout.write(out + "\n")
            sys.stdout.flush()
    now = time.monotonic()
    if next_repeat is not None and now >= next_repeat:
        _, code = repeat_key
        if allows_sound(code):
            sys.stdout.write(sound_for(code) + "\n")
            sys.stdout.flush()
        while next_repeat <= now:
            next_repeat += repeat_interval
