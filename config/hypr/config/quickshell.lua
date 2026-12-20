-- Quickshell — единственная оболочка: бар, лаунчер, панели, OSD, локскрин,
-- пикер обоев, медиа-шторка. Конфиг оболочки: ~/.config/quickshell (симлинк
-- в ~/dev/qol/linux/quickshell-dots/.config/quickshell).
--
-- Этот файл держит ТОЛЬКО автозапуск и те клавиши, которых не было в
-- config/binds.lua. Всё, что раньше шло через `noctalia msg`, переписано прямо
-- в binds.lua (старые строки там закомментированы для отката).
--
-- IPC-имена оболочки: qs ipc call <target> <fn>. Используемые targets:
-- launcher, quicksettings, settings, clipboard, notifcenter/notifs, osd,
-- wallpaper, theme, night, mediashade, powermenu, overview, lock.
-- Глобальные шорткаты регистрирует сама оболочка через Hyprland:
-- quickshell:overview, quickshell:overview-back, quickshell:lock,
-- quickshell:notifcenter.

local HOME = os.getenv("HOME")
local ipc = HOME .. "/.local/bin/qs ipc call "
local scripts = HOME .. "/.config/hypr/scripts/"

-- ── автозапуск ────────────────────────────────────────────────────────────
-- quickshell-start.sh: проверяет наличие бинаря и держит respawn-цикл
-- (перезапуск при падении, выход после смерти Hyprland).
hl.on("hyprland.start", function()
  hl.exec_cmd(scripts .. "quickshell-start.sh")
  -- idle → блокировка сессии (quickshell-lock). Гашение экранов и suspend
  -- по простою отключены: ~/.config/hypr/hypridle.conf
  hl.exec_cmd(scripts .. "respawn.sh hypridle")
end)

-- ── клавиши оболочки, которых нет в binds.lua ─────────────────────────────
hl.bind("SUPER + R", hl.dsp.exec_cmd(ipc .. "launcher toggle"))
hl.bind("SUPER + Space", hl.dsp.exec_cmd(ipc .. "launcher toggle"))
hl.bind("SUPER + I", hl.dsp.exec_cmd(ipc .. "quicksettings toggle"))
hl.bind("SUPER + comma", hl.dsp.exec_cmd(ipc .. "settings toggle"))
-- Обои: пикер Skwd Wall (свой layer-shell оверлей, движок awww — статичные
-- обои рисует тот же awww-daemon, что и раньше). Старый пикер оболочки жив и
-- остаётся в IPC (`qs ipc call wallpaper toggle`); ниже — откат байнда.
-- hl.bind("SUPER + SHIFT + W", hl.dsp.exec_cmd(ipc .. "wallpaper toggle"))
hl.bind("SUPER + SHIFT + W", hl.dsp.exec_cmd(HOME .. "/.local/bin/skwd-wall-v2"))
hl.bind("SUPER + ALT + bracketright", hl.dsp.exec_cmd(ipc .. "wallpaper next"))
hl.bind("SUPER + ALT + bracketleft", hl.dsp.exec_cmd(ipc .. "wallpaper prev"))
hl.bind("SUPER + SHIFT + N", hl.dsp.exec_cmd(ipc .. "night toggle"))
hl.bind("SUPER + M", hl.dsp.exec_cmd(ipc .. "mediashade toggle"))
hl.bind("SUPER + SHIFT + P", hl.dsp.exec_cmd(ipc .. "powermenu toggle"))
hl.bind("CTRL + ALT + Delete", hl.dsp.exec_cmd(ipc .. "powermenu toggle"))
hl.bind("SUPER + SHIFT + TAB", hl.dsp.global("quickshell:overview-back"))

-- Запись экрана: Shift+Print — регион/окно, SUPER+Shift+Print — монитор.
hl.bind("SHIFT + Print", hl.dsp.exec_cmd(scripts .. "record.sh"))
hl.bind("SUPER + SHIFT + Print", hl.dsp.exec_cmd(scripts .. "record.sh screen"))

-- rice: Super+Shift+Escape — выйти из Hyprland (у нас greetd, сессия
-- вернётся к грядущему приглашению). Локскрин остался на Super+Shift+L.
hl.bind("SUPER + SHIFT + Escape", hl.dsp.exit())
