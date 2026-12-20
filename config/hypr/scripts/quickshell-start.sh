#!/usr/bin/env bash
export PATH="$HOME/.cargo/bin:$HOME/.local/bin:$PATH"
# Проверяем запуск до respawn.sh: при неполной установке не нужен цикл рестартов.
#
# - QSG_RENDER_LOOP=basic: один общий OpenGL/EGL контекст на все окна вместо
#   отдельного контекста NVIDIA на каждый PanelWindow;
# - QT_QPA_PLATFORM=wayland + __EGL_VENDOR_LIBRARY_FILENAMES=10_nvidia.json:
#   не грузим libEGL_mesa/libgallium/libLLVM (~100 MB) и libGLX/libnvidia-glcore (~24 MB);
# - __GL_YIELD=USLEEP: не крутим user-space spinloop в драйвере NVIDIA;
# - MALLOC_CONF: noctalia-qs слинкован с libjemalloc.so.2 (игнорирует MALLOC_ARENA_MAX),
#   ограничиваем арены и время жизни dirty/muzzy страниц;
# - nothp.py + thp:never: выключаем THP для мелких куч.
set -u
# Ask the same wrapper that starts the shell. A local build does not require
# the distribution package, and an absent launcher must not enter respawn.
launcher="$HOME/.local/bin/qs"
if [[ ! -x "$launcher" || ! -x "$HOME/.config/quickshell/scripts/nothp.py" ]] ||
   ! "$launcher" --resolve-binary >/dev/null; then
    echo "quickshell-start: нет исполняемого qs, nothp.py или Quickshell" >&2
    exit 1
fi

mkdir -p "$HOME/.cache/quickshell/glcache"

exec "$HOME/.config/hypr/scripts/respawn.sh" \
    env QT_QPA_PLATFORM=wayland \
        QSG_RENDER_LOOP=basic \
        __EGL_VENDOR_LIBRARY_FILENAMES=/usr/share/glvnd/egl_vendor.d/10_nvidia.json \
        __EGL_EXTERNAL_PLATFORM_CONFIG_FILENAMES=/usr/share/egl/egl_external_platform.d/09_nvidia_wayland2.json \
        __NV_DISABLE_EXPLICIT_SYNC=1 \
        __GL_SHADER_DISK_CACHE_PATH="$HOME/.cache/quickshell/glcache" \
        __GL_YIELD=USLEEP \
        __GL_4718a5=0 \
        MALLOC_CONF="narenas:1,dirty_decay_ms:1000,muzzy_decay_ms:0,tcache_max:4096,thp:never" \
        MALLOC_ARENA_MAX=2 \
        QT_SCALE_FACTOR=1 \
    "$HOME/.config/quickshell/scripts/nothp.py" "$launcher"
