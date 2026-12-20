local mainMod = "SUPER"
-- noctalia выключена: её подкоманды больше не вызываются. Оставлены только
-- закомментированные строки для отката (см. *.bak.*-pre-quickshell).
local noctCall = "noctalia msg "
-- Клиент музыкального демона. Полный путь, а не имя: ~/.cargo/bin в
-- PATH у Hyprland нет.
local tmus = os.getenv("HOME") .. "/.cargo/bin/tmus "
local launchPrefix = "uwsm app -- " -- if you are not using UWSM, make this empty (e.g. "")

---------------------------
---- WINDOW MANAGEMENT ----
---------------------------

-- Window manipulation
hl.bind(mainMod .. " + Escape", hl.dsp.exec_cmd("hyprctl kill"))
hl.bind(mainMod .. " + Q", hl.dsp.window.close())

-- Toggle float; when floating, force 1280x720 centered on the window's own monitor
local function floatCentered()
  local w = hl.get_active_window()
  if not w then
    return
  end
  local wasFloating = w.floating
  hl.dispatch(hl.dsp.window.float({ action = "toggle" }))
  if not wasFloating then
    hl.dispatch(hl.dsp.window.resize({ x = 1280, y = 720, relative = false }))
    hl.dispatch(hl.dsp.window.center())
  end
end
hl.bind(mainMod .. " + A", floatCentered)
hl.bind(mainMod .. " + F", hl.dsp.window.fullscreen())
hl.bind(mainMod .. " + ALT + J", hl.dsp.layout("togglesplit"))

-- Change focus
hl.bind(mainMod .. " + Left", hl.dsp.focus({ direction = "left" }))
hl.bind(mainMod .. " + Right", hl.dsp.focus({ direction = "right" }))
hl.bind(mainMod .. " + Up", hl.dsp.focus({ direction = "up" }))
hl.bind(mainMod .. " + Down", hl.dsp.focus({ direction = "down" }))
--# Vim-style focus
hl.bind(mainMod .. " + H", hl.dsp.focus({ direction = "left" }))
hl.bind(mainMod .. " + L", hl.dsp.focus({ direction = "right" }))
hl.bind(mainMod .. " + K", hl.dsp.focus({ direction = "up" }))
hl.bind(mainMod .. " + J", hl.dsp.focus({ direction = "down" }))
hl.bind("ALT + Tab", hl.dsp.window.cycle_next())
-- Quickshell: overview вместо переключателя окон noctalia (сам переключатель —
-- лаунчер с запросом "@": `qs ipc call launcher search "@"`).
hl.bind(mainMod .. " + Tab", hl.dsp.global("quickshell:overview"))

-- Move active window around workspaces & monitors
hl.bind(mainMod .. " + SHIFT + Up", hl.dsp.window.move({ direction = "u" }))
hl.bind(mainMod .. " + SHIFT + Right", hl.dsp.window.move({ direction = "r" }))
hl.bind(mainMod .. " + SHIFT + Left", hl.dsp.window.move({ direction = "l" }))
hl.bind(mainMod .. " + SHIFT + Down", hl.dsp.window.move({ direction = "d" }))
--# Vim-style window move
hl.bind(mainMod .. " + SHIFT + K", hl.dsp.window.move({ direction = "u" }))
-- rice: Super+Shift+L — системная клавиша. Вимо-перенос вправо остаётся на
-- Super+Shift+Right, поэтому алиас ниже уступает локскрину.
-- hl.bind(mainMod .. " + SHIFT + L", hl.dsp.window.move({ direction = "r" }))
hl.bind(mainMod .. " + SHIFT + L", hl.dsp.global("quickshell:lock"))
hl.bind(mainMod .. " + SHIFT + H", hl.dsp.window.move({ direction = "l" }))
hl.bind(mainMod .. " + SHIFT + J", hl.dsp.window.move({ direction = "d" }))
hl.bind(mainMod .. " + SHIFT + mouse_up", hl.dsp.window.move({ monitor = "-1" }))
hl.bind(mainMod .. " + SHIFT + mouse_down", hl.dsp.window.move({ monitor = "+1" }))
hl.bind(mainMod .. " + CONTROL + SHIFT + Right", hl.dsp.window.move({ workspace = "m+1" }))
hl.bind(mainMod .. " + CONTROL + SHIFT + Left", hl.dsp.window.move({ workspace = "m-1" }))
hl.bind(mainMod .. " + CONTROL + SHIFT + mouse_up", hl.dsp.window.move({ workspace = "m-1" }))
hl.bind(mainMod .. " + CONTROL + SHIFT + mouse_down", hl.dsp.window.move({ workspace = "m+1" }))
for i = 1, NUM_WPM do
  local key = i % 10
  hl.bind(mainMod .. " + SHIFT + CONTROL + " .. key, hl.dsp.window.move({ workspace = "m~" .. i }))
end

-- Move & Resize with mouse
hl.bind(mainMod .. " + mouse:272", hl.dsp.window.drag())
hl.bind(mainMod .. " + mouse:273", hl.dsp.window.resize())

-- Zoom
local function zoomfunction(value)
  local zoomvalue = hl.get_config("cursor:zoom_factor")
  if (zoomvalue + value) > 3.0 then
    hl.config({ cursor = { zoom_factor = 3.0 } })
  elseif (zoomvalue + value) < 1.0 then
    hl.config({ cursor = { zoom_factor = 1.0 } })
  else
    hl.config({ cursor = { zoom_factor = zoomvalue + value } })
  end
end
hl.bind(mainMod .. " + Minus", function() zoomfunction(-0.3) end, { repeating = true })
hl.bind(mainMod .. " + Plus", function() zoomfunction(0.3) end, { repeating = true })

--# Zoom with keypad
hl.bind(mainMod .. " + code:82", function() zoomfunction(-0.3) end, { repeating = true })
hl.bind(mainMod .. " + code:86", function() zoomfunction(0.3) end, { repeating = true })


------------------
---- LAUNCHER ----
------------------

hl.bind(mainMod .. " + Return", hl.dsp.exec_cmd(launchPrefix .. os.getenv("HOME") .. "/.local/bin/tern"))
hl.bind(mainMod .. " + E", hl.dsp.exec_cmd(launchPrefix .. FILE_MANAGER))
hl.bind(mainMod .. " + T", hl.dsp.exec_cmd(launchPrefix .. os.getenv("HOME") .. "/.local/bin/AyuGram"))
hl.bind(mainMod .. " + C", hl.dsp.exec_cmd(launchPrefix .. CALCULATOR))
hl.bind(mainMod .. " + B", hl.dsp.exec_cmd(launchPrefix .. BROWSER))
hl.bind("XF86Calculator", hl.dsp.exec_cmd(launchPrefix .. CALCULATOR))
hl.bind("CONTROL + SHIFT + Escape", hl.dsp.exec_cmd(launchPrefix .. TERMINAL .. " -e btop"))
hl.bind(mainMod .. " + Z", hl.dsp.exec_cmd(os.getenv("HOME") .. "/.local/bin/qs ipc call settings toggle"))
hl.bind(mainMod .. " + X", hl.dsp.exec_cmd(os.getenv("HOME") .. "/.local/bin/qs ipc call quicksettings toggle"))
hl.bind(mainMod .. " + D", hl.dsp.exec_cmd("$HOME/.config/hypr/scripts/apps-open.py"))
-- Кинолента: тот же пикер, что открывается тряской пада, но по всем
-- разобранным играм (Steam + desktop entries), а не только по списку
-- ~/.config/hypr/games.toml. Пад открывает --mode curated.
-- Откат: вернуть "$HOME/.config/hypr/scripts/games-open.py all" (файл на месте).
hl.bind(mainMod .. " + G", hl.dsp.exec_cmd("$HOME/.local/bin/filmstrip-picker --toggle --mode all"))
hl.bind(mainMod .. " + period", hl.dsp.exec_cmd(os.getenv("HOME") .. "/.local/bin/qs ipc call launcher search ':'"))
hl.bind(mainMod .. " + ALT + L", hl.dsp.global("quickshell:lock"))
-- quickshell не умеет deep-link на страницу календаря: открываем быстрые настройки.
hl.bind(mainMod .. " + ALT + C", hl.dsp.exec_cmd(os.getenv("HOME") .. "/.local/bin/qs ipc call quicksettings toggle"))
-- Обои: полноэкранный portal-пикер (`wallpaper-picker`, свой процесс).
-- Панели в плагине больше нет; тот же лаунчер открывает плитка в баре.
-- Пикер обоев теперь один — из rice: Super+Shift+W (quickshell).
-- Старый портал-пикер выключен; строка ниже — откат.
-- hl.bind(mainMod .. " + ALT + W", hl.dsp.exec_cmd("$HOME/.local/bin/wallpaper-picker --toggle"))
-- Панель скинов wallpaper-studio — плагин noctalia; в quickshell аналога нет.
-- Пикер обоев оболочки: SUPER + SHIFT + W (см. config/quickshell.lua).
-- hl.bind(mainMod .. " + ALT + SHIFT + W", hl.dsp.exec_cmd(noctCall .. "panel-toggle q/wallpaper-studio:skins"))
hl.bind(mainMod .. " + ALT + P", hl.dsp.exec_cmd(os.getenv("HOME") .. "/.local/bin/qs ipc call powermenu toggle"))
hl.bind(mainMod .. " + ALT + B", hl.dsp.exec_cmd(os.getenv("HOME") .. "/.local/bin/qs ipc call quicksettings toggle"))
hl.bind(mainMod .. " + ALT + O", hl.dsp.exec_cmd(os.getenv("HOME") .. "/.local/bin/qs ipc call quicksettings toggle"))
hl.bind(mainMod .. " + ALT + N", hl.dsp.exec_cmd(os.getenv("HOME") .. "/.local/bin/qs ipc call quicksettings toggle"))
-- Разбор сессий: панель плагина q/ai-triage (счётчик живёт в баре справа).
-- Панель q/ai-triage — плагин noctalia; в quickshell аналога нет.
-- Лимиты моделей: панель quickshell (modules/limits), тот же слот, что у q/ai-triage.
hl.bind(mainMod .. " + ALT + A", hl.dsp.exec_cmd(os.getenv("HOME") .. "/.local/bin/qs ipc call limits toggle"))
-- Музыка: панель плагина q/tmus — библиотека, очередь, поиск.
-- Библиотека tmus — теперь панель quickshell (modules/media/TmusPane.qml):
-- очередь, поиск, библиотека прямо из демона, в оформлении rice.
hl.bind(mainMod .. " + ALT + M", hl.dsp.exec_cmd(os.getenv("HOME") .. "/.local/bin/qs ipc call mediashade queue"))

---------------------------
---- HARDWARE CONTROLS ----
---------------------------

local ternEffortBind
local function updateTernEffortBind()
  local window = hl.get_active_window()
  ternEffortBind:set_enabled(window ~= nil and window.class == "so.stencil.tern")
end

-- Physical ScrollLock; its keysym is not assigned in every keyboard layout.
ternEffortBind = hl.bind("code:78", function()
  local window = hl.get_active_window()
  if not window or window.class ~= "so.stencil.tern" then return end
  local target = "address:" .. window.address
  hl.dispatch(hl.dsp.send_key_state({ mods = "CTRL SUPER", key = "F12", state = "down", window = target }))
  hl.dispatch(hl.dsp.send_key_state({ mods = "CTRL SUPER", key = "F12", state = "up", window = target }))
end, { description = "OMP effort in Tern", repeating = false })
hl.on("window.active", updateTernEffortBind)
updateTernEffortBind()

-- Audio
hl.bind("XF86AudioRaiseVolume", hl.dsp.exec_cmd(os.getenv("HOME") .. "/.config/hypr/scripts/qs-osd.sh volume raise"), { locked = true, repeating = true })
hl.bind("XF86AudioLowerVolume", hl.dsp.exec_cmd(os.getenv("HOME") .. "/.config/hypr/scripts/qs-osd.sh volume lower"), { locked = true, repeating = true })
hl.bind("XF86AudioMute", hl.dsp.exec_cmd(os.getenv("HOME") .. "/.config/hypr/scripts/qs-osd.sh volume mute"), { locked = true })
hl.bind("XF86AudioMicMute", hl.dsp.exec_cmd(os.getenv("HOME") .. "/.config/hypr/scripts/qs-osd.sh mic mute"), { locked = true })

-- Media — прибито к tmus напрямую, а не через `noctalia msg media`.
--
-- Причина: `noctalia msg media` адресует АКТИВНОМУ плееру на шине, а
-- кого считать активным решает она. Когда рядом висит
-- org.mpris.MediaPlayer2.AyuGramDesktop, «дальше» уезжало в телеграм —
-- замерено. Прямой вызов всегда попадает в музыку.
--
-- Полный путь обязателен: ~/.cargo/bin в PATH у Hyprland нет, и
-- короткое `tmus` молча ничего не делало бы.
--
-- Системная громкость осталась на noctalia выше: это громкость всего
-- звука, а не плеера.
--
-- Next/Prev с repeating: зажатие = серия скипов, демон отменяет
-- промежуточные резолвы (gen-механика tmus-player), так что шторм
-- прессов дёшев. Toggle/Stop без repeating сознательно: зажатый
-- play/pause стробил бы паузу.
hl.bind("XF86AudioPlay", hl.dsp.exec_cmd(tmus .. "toggle"), { locked = true })
hl.bind("XF86AudioPause", hl.dsp.exec_cmd(tmus .. "toggle"), { locked = true })
hl.bind("XF86AudioNext", hl.dsp.exec_cmd(tmus .. "next"), { locked = true, repeating = true })
hl.bind("XF86AudioPrev", hl.dsp.exec_cmd(tmus .. "prev"), { locked = true, repeating = true })
hl.bind("XF86AudioStop", hl.dsp.exec_cmd(tmus .. "stop"), { locked = true })

-- Brightness
hl.bind("XF86MonBrightnessUp", hl.dsp.exec_cmd(os.getenv("HOME") .. "/.config/hypr/scripts/qs-osd.sh brightness raise"), { locked = true, repeating = true })
hl.bind("XF86MonBrightnessDown", hl.dsp.exec_cmd(os.getenv("HOME") .. "/.config/hypr/scripts/qs-osd.sh brightness lower"), { locked = true, repeating = true })

-------------------
---- UTILITIES ----
-------------------

-- Screen Capture
hl.bind(mainMod .. " + P", hl.dsp.exec_cmd("hyprpicker -a -n"))
hl.bind("Print", hl.dsp.exec_cmd(os.getenv("HOME") .. "/.config/hypr/scripts/screenshot.sh"), { locked = true })
hl.bind(mainMod .. " + Print", hl.dsp.exec_cmd(os.getenv("HOME") .. "/.config/hypr/scripts/screenshot.sh screen"), { locked = true })

-- Theming and Wallpaper
-- hl.bind(mainMod .. " + SHIFT + W", hl.dsp.exec_cmd(noctCall .. "panel-toggle wallpaper"))

-- Clipboard
hl.bind(mainMod .. " + V", hl.dsp.exec_cmd(os.getenv("HOME") .. "/.local/bin/qs ipc call clipboard toggle"))

-- Notifications
hl.bind(mainMod .. " + N", hl.dsp.global("quickshell:notifcenter"))
-- DND-режим: тумблер «не беспокоить», уведомления перестают всплывать
hl.bind(mainMod .. " + ALT + D", hl.dsp.exec_cmd(os.getenv("HOME") .. "/.local/bin/qs ipc call notifs dnd toggle"))

-------------------------------
---- WORKSPACES & MONITORS ----
-------------------------------
--

-- Switch workspaces with mainMod + [0-9]
-- Move active window to a workspace with mainMod + SHIFT + [0-9]
-- Keys map relative to the focused monitor: 1-10 on DP-3, 11-20 on DP-2
local function wsForFocusedMonitor(n)
  local mon = hl.get_active_monitor()
  if mon and mon.name == "DP-2" then
    return n + 10
  end
  return n
end

for i = 1, 10 do
  local key = i % 10 -- 10 maps to key 0
  hl.bind(mainMod .. " + " .. key, function()
    hl.dispatch(hl.dsp.focus({ workspace = wsForFocusedMonitor(i) }))
  end)
  hl.bind(mainMod .. " + SHIFT + " .. key, function()
    hl.dispatch(hl.dsp.window.move({ workspace = wsForFocusedMonitor(i) }))
  end)
  -- Silent move: send window to workspace without following it (keep current focus)
  hl.bind(mainMod .. " + CTRL + " .. key, function()
    hl.dispatch(hl.dsp.window.move({ workspace = wsForFocusedMonitor(i), follow = false }))
  end)
end

-- Example special workspace (scratchpad)
hl.bind(mainMod .. " + S", hl.dsp.workspace.toggle_special("magic"))
hl.bind(mainMod .. " + SHIFT + S", hl.dsp.window.move({ workspace = "special:magic" }))


-- Scroll through existing workspaces with mainMod + scroll
hl.bind(mainMod .. " + mouse_down", hl.dsp.focus({ workspace = "e+1" }))
hl.bind(mainMod .. " + mouse_up", hl.dsp.focus({ workspace = "e-1" }))

-- Move/resize windows with mainMod + LMB/RMB and dragging
hl.bind(mainMod .. " + mouse:272", hl.dsp.window.drag(), { mouse = true })
hl.bind(mainMod .. " + mouse:273", hl.dsp.window.resize(), { mouse = true })

-- Pointer press effect and wallpaper music effects are the shell's
-- (modules/cursorfx, WallpaperFx), so the old noctfx daemon and its mouse binds
-- are gone: two of them drew on the same layers.
-- Music effects panel: the shell's media popout (its tune button opens the
-- effects page with every wallpaper effect).
hl.bind("SUPER + SHIFT + M", hl.dsp.exec_cmd(os.getenv("HOME") .. "/.local/bin/qs ipc call media toggle"))
