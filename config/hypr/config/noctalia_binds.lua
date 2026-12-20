-- Noctalia v5.7.0 (native C++/GLES2 fork) binds — overrides quickshell defaults from binds.lua.
-- Rollback: swap require("config.noctalia_binds") back to require("config.quickshell") in hyprland.lua.

local HOME = os.getenv("HOME")
local noct = HOME .. "/.local/bin/noctalia msg "
local scripts = HOME .. "/.config/hypr/scripts/"

-- Core shell panels & launcher
hl.bind("SUPER + R", hl.dsp.exec_cmd(noct .. "panel-toggle launcher"))
hl.bind("SUPER + Space", hl.dsp.exec_cmd(noct .. "panel-toggle launcher"))
hl.bind("SUPER + period", hl.dsp.exec_cmd(noct .. "panel-toggle launcher /emo"))
hl.bind("SUPER + Tab", hl.dsp.exec_cmd(noct .. "window-switcher toggle"))
hl.bind("SUPER + SHIFT + TAB", hl.dsp.exec_cmd(noct .. "window-switcher toggle all backward"))

-- Settings & Control Center
hl.bind("SUPER + I", hl.dsp.exec_cmd(noct .. "panel-toggle control-center"))
hl.bind("SUPER + X", hl.dsp.exec_cmd(noct .. "panel-toggle control-center"))
hl.bind("SUPER + Z", hl.dsp.exec_cmd(noct .. "settings-toggle"))
hl.bind("SUPER + comma", hl.dsp.exec_cmd(noct .. "settings-toggle"))
hl.bind("SUPER + ALT + C", hl.dsp.exec_cmd(noct .. "panel-toggle control-center calendar"))
hl.bind("SUPER + ALT + B", hl.dsp.exec_cmd(noct .. "panel-toggle control-center bluetooth"))
hl.bind("SUPER + ALT + O", hl.dsp.exec_cmd(noct .. "panel-toggle control-center audio"))
hl.bind("SUPER + ALT + N", hl.dsp.exec_cmd(noct .. "panel-toggle control-center network"))
hl.bind("SUPER + ALT + A", hl.dsp.exec_cmd(noct .. "panel-toggle q/ai-triage:ai-triage-panel"))

-- Media Shade + tmus queue + compact bar MediaPopout (1:1 with Quickshell)
hl.bind("SUPER + M", hl.dsp.exec_cmd(noct .. "panel-toggle media-shade"))
hl.bind("SUPER + ALT + M", hl.dsp.exec_cmd(noct .. "panel-toggle media-shade queue"))
hl.bind("SUPER + SHIFT + M", hl.dsp.exec_cmd(noct .. "panel-toggle media-popout"))

-- Wallpaper (Skwd Wall video/WE picker + Quickshell-style native horizontal bottom carousel)
hl.bind("SUPER + SHIFT + W", hl.dsp.exec_cmd(HOME .. "/.local/bin/skwd-wall-v2"))
hl.bind("SUPER + ALT + W", hl.dsp.exec_cmd(noct .. "panel-toggle wallpaper-strip"))
hl.bind("SUPER + ALT + bracketright", hl.dsp.exec_cmd(noct .. "wallpaper-next"))
hl.bind("SUPER + ALT + bracketleft", hl.dsp.exec_cmd(noct .. "wallpaper-previous"))

-- Session, lock, clipboard, notifications, night light
hl.bind("SUPER + SHIFT + P", hl.dsp.exec_cmd(noct .. "panel-toggle session"))
hl.bind("SUPER + ALT + P", hl.dsp.exec_cmd(noct .. "panel-toggle session"))
hl.bind("CTRL + ALT + Delete", hl.dsp.exec_cmd(noct .. "panel-toggle session"))
hl.bind("SUPER + SHIFT + L", hl.dsp.exec_cmd(noct .. "session lock"))
hl.bind("SUPER + ALT + L", hl.dsp.exec_cmd(noct .. "session lock"))
hl.bind("SUPER + V", hl.dsp.exec_cmd(noct .. "panel-toggle clipboard"))
hl.bind("SUPER + N", hl.dsp.exec_cmd(noct .. "panel-toggle control-center notifications"))
hl.bind("SUPER + ALT + D", hl.dsp.exec_cmd(noct .. "notification-dnd-toggle"))
hl.bind("SUPER + SHIFT + N", hl.dsp.exec_cmd(noct .. "nightlight-toggle"))

-- Volume & brightness OSD (native Noctalia OSD)
hl.bind("XF86AudioRaiseVolume", hl.dsp.exec_cmd(noct .. "volume-up"), { locked = true, repeating = true })
hl.bind("XF86AudioLowerVolume", hl.dsp.exec_cmd(noct .. "volume-down"), { locked = true, repeating = true })
hl.bind("XF86AudioMute", hl.dsp.exec_cmd(noct .. "volume-mute"), { locked = true })
hl.bind("XF86AudioMicMute", hl.dsp.exec_cmd(noct .. "mic-mute"), { locked = true })
hl.bind("XF86MonBrightnessUp", hl.dsp.exec_cmd(noct .. "brightness-up"), { locked = true, repeating = true })
hl.bind("XF86MonBrightnessDown", hl.dsp.exec_cmd(noct .. "brightness-down"), { locked = true, repeating = true })

-- Screen recording & exit
hl.bind("SHIFT + Print", hl.dsp.exec_cmd(scripts .. "record.sh"))
hl.bind("SUPER + SHIFT + Print", hl.dsp.exec_cmd(scripts .. "record.sh screen"))
hl.bind("SUPER + SHIFT + Escape", hl.dsp.exit())
