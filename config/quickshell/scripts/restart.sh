#!/usr/bin/env bash
# Restarts Quickshell the way hyprland.lua starts it, at panel scale SCALE.
# Usage: restart.sh PID SCALE
set -u

pid=$1
scale=${2:-1}

# The respawn loop would bring it back at the old scale, next to the one started below
pkill -f '^bash .*/respawn\.sh env .*qs$'
kill -TERM "$pid" 2>/dev/null
for _ in $(seq 100); do
    kill -0 "$pid" 2>/dev/null || break
    sleep 0.05
done
mkdir -p "$HOME/.cache/quickshell/glcache"
hyprctl dispatch "hl.dsp.exec_cmd(\"~/.config/hypr/scripts/respawn.sh env QT_QPA_PLATFORM=wayland QSG_RENDER_LOOP=basic __EGL_VENDOR_LIBRARY_FILENAMES=/usr/share/glvnd/egl_vendor.d/10_nvidia.json __EGL_EXTERNAL_PLATFORM_CONFIG_FILENAMES=/usr/share/egl/egl_external_platform.d/09_nvidia_wayland2.json __NV_DISABLE_EXPLICIT_SYNC=1 __GL_SHADER_DISK_CACHE_PATH=$HOME/.cache/quickshell/glcache __GL_YIELD=USLEEP __GL_4718a5=0 MALLOC_CONF=narenas:1,dirty_decay_ms:1000,muzzy_decay_ms:0,tcache_max:4096,thp:never MALLOC_ARENA_MAX=2 QT_SCALE_FACTOR=$scale ~/.config/quickshell/scripts/nothp.py ~/.local/bin/qs\")"
