//@ pragma UseQApplication
//@ pragma IconTheme Suru++-Extra
//@ pragma Env QT_IMAGEIO_MAXALLOC=256
import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import qs.modules.bar
import qs.modules.clipboard
import qs.modules.cursorfx
import qs.modules.desk
import qs.modules.dock
import qs.modules.launcher
import qs.modules.limits
import qs.modules.lock
import qs.modules.media
import qs.modules.musicfx
import qs.modules.notifications
import qs.modules.osd
import qs.modules.overview
import qs.modules.power
import qs.modules.quicksettings
import qs.modules.screenshot
import qs.modules.settings
import qs.modules.wallpaper
import qs.services

ShellRoot {
    id: shell

    function focusedBar() {
        const name = Hyprland.focusedMonitor?.name;
        return bars.instances.find(b => b.screen?.name === name) ?? bars.instances[0] ?? null;
    }

    IpcHandler {
        target: "power"
        function toggle(): void { shell.focusedBar()?.togglePower(); }
    }

    IpcHandler {
        target: "media"
        function toggle(): void { shell.focusedBar()?.toggleMedia(); }
    }

    Variants {
        id: bars
        model: Quickshell.screens

        Bar {
            required property var modelData
            screen: modelData
        }
    }

    VideoFx {}

    Variants {
        model: Quickshell.screens

        Scope {
            id: desk
            required property var modelData

            // WallpaperTransition, VideoGlow and DeskClick are consolidated inside DeskLayer
            // (1 WlrLayer.Bottom PanelWindow per screen instead of 4).
            DeskLayer { screen: desk.modelData }

            // Background music wallpaper copy: only instantiated for static wallpapers
            LazyLoader {
                active: MusicFx.wallpaperFx && !Wallpaper.video && !Wallpaper.live
                WallpaperFx { screen: desk.modelData }
            }

            Dock { screen: desk.modelData }
            CursorFx { screen: desk.modelData }

            // 30ms cursor theme kick flash: loaded only while kicking, unloaded after a short cooldown
            property bool kickLoaded: false
            Connections {
                target: Cursor
                function onKickingChanged() {
                    if (Cursor.kicking) {
                        kickCool.stop();
                        desk.kickLoaded = true;
                    } else {
                        kickCool.restart();
                    }
                }
            }
            Timer {
                id: kickCool
                interval: 2000
                onTriggered: if (!Cursor.kicking) desk.kickLoaded = false
            }
            LazyLoader {
                active: Cursor.kicking || desk.kickLoaded
                CursorKick { screen: desk.modelData }
            }
        }
    }

    Notifications {}
    BatteryAlert {}
    NotificationCenter {}
    LimitsPanel {}
    Osd {}
    Overview {}
    Launcher {}
    Clipboard {}
    Lock {}
    PowerMenu {}
    MediaShade {}
    WallpaperPicker {}
    DeskEditor {}
    DeskEdge {}
    QuickSettingsCard {}
    SettingsWindow {}
    ScreenshotPicker {}
}
