import QtQuick
import Quickshell
import Quickshell.Wayland
import qs.modules.musicfx
import qs.modules.wallpaper
import qs.services

// Unified WlrLayer.Bottom surface per screen: hosts wallpaper transitions (z: 0), video glow (z: 1),
// empty-desktop click catcher (z: 2), and desktop widgets (z: 10+).
// Consolidates 4 PanelWindows per monitor into 1 while keeping exact stacking order.
PanelWindow {
    id: root

    // Rows: wid, type, json (the widget's settings), gone (fading out), order (stacking).
    function sync() {
        const list = Desk.widgets;
        const rows = [];
        for (let j = 0; j < live.count; j++)
            if (!live.get(j).gone)
                rows.push(j);
        const taken = new Set(), match = {};
        const claim = test => list.forEach((w, i) => {
            if (i in match)
                return;
            const j = rows.find(r => !taken.has(r) && live.get(r).type === w.type && test(live.get(r), w));
            if (j !== undefined) {
                taken.add(j);
                match[i] = j;
            }
        });
        claim((r, w) => r.wid === w.id);
        claim((r, w) => JSON.parse(r.json).style === w.style);
        claim(() => true);
        for (const j of rows)
            if (!taken.has(j))
                live.setProperty(j, "gone", true);
        list.forEach((w, i) => {
            const json = JSON.stringify(w);
            if (i in match) {
                const j = match[i];
                live.setProperty(j, "wid", w.id);
                if (live.get(j).json !== json)
                    live.setProperty(j, "json", json);
                live.setProperty(j, "order", i);
            } else {
                live.append({ wid: w.id, type: w.type, json: json, gone: false, order: i });
            }
        });
        reap.restart();
    }

    readonly property bool deskClickOn: Settings.clickToChange && Settings.transitionFrom === "cursor"
    readonly property bool transitionActive: Wallpaper.grows.count > 0
    readonly property bool videoGlowActive: MusicFx.glow && Cava.active && Wallpaper.video
    readonly property bool widgetsNeeded: Desk.editing && Desk.widgets.length > 0 || Desk.widgetsOn && Desk.widgets.some(w => !w.hidden && (w.type !== "visualizer" || MusicFx.desktop && Cava.active))
    readonly property bool needed: widgetsNeeded || transitionActive || videoGlowActive || deskClickOn

    visible: needed || hold.running || (videoGlowLoader.item?.full ?? false)
    onWidgetsNeededChanged: {
        if (!widgetsNeeded)
            hold.restart();
    }

    // Lets the widgets fade out before the layer goes
    Timer {
        id: hold
        interval: Desk.morphTime
    }

    WlrLayershell.namespace: "desk"
    WlrLayershell.layer: WlrLayer.Bottom
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
    exclusionMode: ExclusionMode.Ignore
    anchors {
        top: true
        bottom: true
        left: true
        right: true
    }
    color: "transparent"
    mask: Region { item: root.deskClickOn ? deskClickCatcher : null }

    // z: 0 — Wallpaper transitions (loaded only while a grow is active)
    Loader {
        anchors.fill: parent
        z: 0
        active: root.transitionActive
        sourceComponent: WallpaperTransition {
            screen: root.screen
        }
    }

    // z: 1 — Video wallpaper accent glow (loaded only while active or fading out)
    Loader {
        id: videoGlowLoader
        anchors.fill: parent
        z: 1
        active: root.videoGlowActive || (item?.full ?? false)
        sourceComponent: VideoGlow {}
    }

    // z: 2 — Empty-desktop click catcher (DeskClick)
    MouseArea {
        id: deskClickCatcher
        anchors.fill: parent
        z: 2
        visible: root.deskClickOn
        acceptedButtons: Qt.LeftButton
        onClicked: Wallpaper.randomRequested()
    }

    ListModel {
        id: live
    }

    Connections {
        target: Desk
        function onWidgetsChanged() {
            Qt.callLater(root.sync);
        }
    }

    Component.onCompleted: sync()

    Timer {
        id: reap
        interval: Desk.morphTime
        onTriggered: {
            for (let i = live.count - 1; i >= 0; i--)
                if (live.get(i).gone)
                    live.remove(i);
        }
    }

    // z: 10+ — Desktop widgets on top of transition/glow/click layers
    Item {
        anchors.fill: parent
        z: 10

        Repeater {
            model: live

            DeskWidget {
                required property int order

                z: order
                sw: root.width
                sh: root.height
            }
        }
    }
}
