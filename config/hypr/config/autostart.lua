-- Auto-start config
-- if you dont use UWSM add your auto start programs here, otherwise use XDG autostart https://wiki.archlinux.org/title/XDG_Autostart

hl.on("hyprland.start", function()
  hl.exec_cmd("hyprctl setcursor Dot-Dark 24")
  hl.exec_cmd("dbus-update-activation-environment --systemd --all")
  -- Аллокатор noctalia: инцидент 19.09 — за 3 дня VmData раздулся до 21.5 ГБ
  -- при RssAnon 100 МБ (инфляция арен glibc крупными транзиентами: образы
  -- буфера обмена ≤32 МиБ, декод 4K RGBA ~33 МБ). mmap_threshold фиксирован —
  -- это отключает динамический подъём до 32 МиБ (главный механизм «VmData
  -- растёт, RSS нет»): всё ≥1 МиБ живёт в mmap/munmap и сразу возвращается
  -- ОС; trim_threshold=2 МиБ возвращает вершины арен; arena_max=2 ограничивает
  -- число арен. Ряд роста: ~/.local/state/noctalia-leak/samples.log.
  -- Sacrifice loads separately; frame failures must not prevent shell startup.
  -- Оболочка теперь quickshell (config/quickshell.lua). hyprpm reload нужен для
  -- рамок/скинов (Hyprland-плагины), поэтому он остался отдельной строкой.
  hl.exec_cmd("hyprpm reload -n")
  -- Откат к noctalia: раскомментировать строку ниже и закомментировать
  -- автозапуск quickshell в config/quickshell.lua.
  -- hl.exec_cmd("hyprpm reload -n; exec $HOME/.local/bin/noctalia-session")
  hl.exec_cmd("hyprctl plugin load $HOME/.local/lib/kitty-skins/mina-sacrifice-r2/libmina-sacrifice.so; hyprctl plugin load $HOME/.local/lib/kitty-skins/libbamboo-02-f449388eea999b275179c3be1bee5ddf5e7b375428dc5575d684fe90d6bebec6.so; hyprctl eval \"require('config.system_design_frame').apply()\"")
  -- ── стек quickshell ─────────────────────────────────────────────────
  -- Обои: awww-daemon держит текущие обои и переживает рестарт оболочки
  -- (кэш ~/.cache/awww). Пикер и шейдерные переходы работают через него.
  hl.exec_cmd("awww-daemon")
  -- cliphist наполняется двумя вотчерами: текст и картинки.
  hl.exec_cmd("wl-paste --type text --watch cliphist store")
  hl.exec_cmd("wl-paste --type image --watch cliphist store")
  -- polkit-агент: без него не будет графических запросов на авторизацию
  -- (hyprpolkitagent ставится пакетом, путь фиксированный).
  hl.exec_cmd(os.getenv("HOME") .. "/.config/hypr/scripts/respawn.sh /usr/lib/hyprpolkitagent/hyprpolkitagent")
  -- Night light: owned by systemd user unit hyprsunset.service
  -- (uses custom hyprsunset-output-0.4.0 with HYPRSUNSET_OUTPUT=DP-2).
  -- Removed duplicate respawn.sh launch to avoid CTM manager conflict.

  hl.exec_cmd("xhost +SI:localuser:root")
  -- Pointer effects and wallpaper music effects belong to the shell now:
  -- modules/cursorfx draws the trail and the press pop, WallpaperFx draws over
  -- awww's copy of the current wallpaper. The old noctfx daemons stay off —
  -- they painted a second trail and a stale copy of the wallpaper (from
  -- ~/.local/share/noctalia/wallpapers/current.jpg) on the same layers.
  -- The music visualizer on the desktop is the shell's desktop widget.
  -- Mark DP-3 as the XWayland primary output so Wine/UE5 games use 2560x1440
  -- instead of the ultrawide DP-2 for their "windowed fullscreen" size.
  hl.exec_cmd("sh -c 'sleep 2; xrandr --output DP-3 --primary'")

  -- Autostarted apps. Their workspace placement lives in windowrules.lua
  -- (all "silent", so nothing steals focus while they come up).
  local launch = "uwsm app -- "
  hl.exec_cmd(launch .. "discord")
  -- Start AyuGram in tray at login (notifications, SNI tray, and MCP stay live;
  -- avoids eager NVIDIA GL surface/SHM allocation and enables idle compaction).
  hl.exec_cmd(launch .. os.getenv("HOME") .. "/.local/bin/AyuGram -startintray")
  -- Browser (Zen), Steam, and OpenRGB GUI tray removed from eager autostart
  -- (launch on demand; LED hardware and saved profile belong to
  -- openrgb-server.service + quickshell-openrgb-sync.service).
  -- Глобальное правило «окна моделей не видны»: переносит на скрытый
  -- воркспейс всё, что выросло из omp-сессий (см. windowrules.lua, слой 2).
  hl.exec_cmd(os.getenv("HOME") .. "/.local/bin/hypr-agent-guard")
end)
