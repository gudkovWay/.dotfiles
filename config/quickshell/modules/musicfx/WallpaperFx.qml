import QtQuick
import QtQuick.Effects
import Quickshell
import Quickshell.Wayland
import qs.config
import qs.services

// Music-reactive copy of the wallpaper on top of awww: zoom on the bass, blur and shake on kicks,
// accent glow (see GlowOverlay), and the WallFx shader effects. Only mapped while music plays, so awww shows through otherwise.
PanelWindow {
    id: root

    property string source: Wallpaper.image
    // Hidden while awww runs its own transition, so that one stays visible
    property bool swapping: false
    property real time: 0

    // Off over a video wallpaper, which a still copy would only freeze, and off over a video or
    // Wallpaper Engine scene that Skwd Wall renders itself: repainting the still (only a poster or a
    // workshop thumbnail) over it would freeze and blur it.
    readonly property bool active: MusicFx.wallpaperFx && Cava.active && source !== "" && !swapping && !Wallpaper.video && !Wallpaper.live
    readonly property real zoom: MusicFx.zoom ? Cava.bass * 0.04 * MusicFx.gain("zoom") : 0
    // Trauma squared, as in game screen shake, so small kicks stay subtle
    readonly property real shakeAmp: MusicFx.shake ? Cava.kick * Cava.kick * 14 * MusicFx.gain("shake") : 0

    visible: active || stage.opacity > 0

    WlrLayershell.namespace: "wallpaper-fx"
    WlrLayershell.layer: WlrLayer.Background
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
    exclusionMode: ExclusionMode.Ignore
    anchors {
        top: true
        bottom: true
        left: true
        right: true
    }
    color: "transparent"
    mask: Region {}

    Connections {
        target: Wallpaper
        // Side switches grow over this copy (WallpaperTransition): it stays on and takes the image
        // once one has covered it, instead of dropping out mid-zoom
        function onImageChanged() {
            if (Wallpaper.grows.count > 0)
                return;
            root.swapping = true;
            swap.restart();
        }
        function onGrowCovered(path) {
            swap.stop();
            root.swapping = false;
            root.source = path;
        }
    }

    Timer {
        id: swap
        interval: 900
        onTriggered: {
            root.source = Wallpaper.image;
            root.swapping = false;
        }
    }

    FrameAnimation {
        running: root.visible && MusicFx.shake
        onTriggered: root.time += frameTime
    }

    Item {
        id: stage

        anchors.fill: parent
        clip: true
        opacity: root.active ? 1 : 0
        Behavior on opacity { NumberAnimation { duration: root.swapping ? 0 : Theme.anim * 2 } }

        // Pulse, ripple, bloom, VHS, hue and the glitch over the blurred, moving image
        WallFxStage {
            anchors.fill: parent
            on: !Wallpaper.video

            Image {
                id: image

                anchors.fill: parent
                // After the pause fade, awww is the only layer displaying the wallpaper.
                source: root.source && (Cava.active || stage.opacity > 0) ? "image://qscover/" + encodeURIComponent(root.source) : ""
                // A shared decode size gives Qt one pixmap; each output still crops it independently.
                sourceSize: Qt.size(Math.ceil(Math.max(1, ...Quickshell.screens.map(s => s.width)) * 1.1),
                                    Math.ceil(Math.max(1, ...Quickshell.screens.map(s => s.height)) * 1.1))
                fillMode: Image.PreserveAspectCrop
                asynchronous: true
                smooth: true

                // No padding: the blur clamps at the edges instead of fading them to transparent
                layer.enabled: MusicFx.blur
                layer.effect: MultiEffect {
                    autoPaddingEnabled: false
                    blurEnabled: true
                    blurMax: 48
                    // Kicks, not loudness: a song that stays loud shouldn't keep the wallpaper blurred
                    blur: Math.min(1, Cava.kick * 0.8 * MusicFx.gain("blur"))
                }

                // Overscan just enough to hide the edges while shaking
                scale: 1 + root.zoom + root.shakeAmp * 2 / Math.min(root.width, root.height)
                // Layered sines instead of random(), so the shake is jittery but not flickery
                transform: Translate {
                    x: root.shakeAmp * (Math.sin(root.time * 47) * 0.6 + Math.sin(root.time * 83 + 1.3) * 0.4)
                    y: root.shakeAmp * (Math.sin(root.time * 53 + 2.1) * 0.6 + Math.sin(root.time * 71 + 0.4) * 0.4)
                }
            }
        }

        GlowOverlay {
            anchors.fill: parent
            // Drawn over the grows instead while they run (WallpaperTransition)
            visible: !(Wallpaper.grows.count > 0 && !Wallpaper.video) && MusicFx.glowType !== "halo" && opacity > 0
            strength: MusicFx.glow ? Math.min(1, Cava.bass * 0.9 * MusicFx.gain("glow")) : 0
        }
    }
}
