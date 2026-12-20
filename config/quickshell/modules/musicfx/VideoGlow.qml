import QtQuick
import qs.config
import qs.services

// WallpaperFx's accent glow over a video wallpaper, hosted inside DeskLayer's WlrLayer.Bottom window
// at z: 1 (below desktop widgets) without a separate PanelWindow per monitor.
Item {
    id: root

    readonly property bool active: MusicFx.glow && Cava.active && Wallpaper.video
    readonly property bool full: active || glow.shown > 0

    visible: full

    GlowOverlay {
        id: glow

        property real shown: root.active ? Math.min(1, Cava.bass * 0.9 * MusicFx.gain("glow")) : 0

        anchors.fill: parent
        strength: shown
        Behavior on shown {
            enabled: !root.active
            NumberAnimation { duration: Theme.anim * 2 }
        }
    }
}
