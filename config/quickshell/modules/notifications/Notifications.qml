import QtQuick
import Quickshell
import Quickshell.Wayland
import qs.config
import qs.services

PanelWindow {
    id: root

    readonly property int gap: 10
    readonly property int cardWidth: 380
    readonly property int maxShown: 5
    readonly property bool hasPopups: Notifs.popups.length > 0
    // One-frame latch after mapping so the first toast still plays its slide-in transition
    property bool ready: false

    // One screen only: the Xiaomi (DP-2), which Quickshell lists first
    screen: Quickshell.screens[0]

    visible: hasPopups || hideHold.running
    onHasPopupsChanged: {
        if (!hasPopups)
            hideHold.restart();
        else
            hideHold.stop();
    }
    onVisibleChanged: {
        if (visible)
            Qt.callLater(() => { if (root.visible) root.ready = true; });
        else
            ready = false;
    }

    Timer {
        id: hideHold
        interval: 340
    }

    WlrLayershell.namespace: "notifications"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
    exclusionMode: ExclusionMode.Normal

    // Bottom of that screen. With nothing anchored horizontally layer-shell
    // centers the surface on the free axis
    anchors.bottom: true
    margins.bottom: root.gap

    // Tall enough for a full stack; only the cards take input
    implicitWidth: root.cardWidth
    implicitHeight: screen ? screen.height * 0.8 : 900
    color: "transparent"
    mask: Region { item: list.contentItem }

    ListView {
        id: list

        width: parent.width
        // Hangs off the bottom edge and grows upward
        height: Math.min(contentHeight, parent.height)
        y: parent.height - height
        interactive: false
        spacing: root.gap

        // Oldest first, newest last: the list is laid out top to bottom, so the
        // last card lands on the bottom edge and the rest rise a slot above it
        model: ScriptModel {
            values: root.ready ? Notifs.popups.slice(0, root.maxShown).reverse() : []
        }

        delegate: Toast {}

        // One card taller: the whole stack rises and the newcomer comes up
        // from below the edge with it
        Behavior on y {
            NumberAnimation { duration: Theme.animPanel; easing.type: Easing.BezierSpline; easing.bezierCurve: Theme.emphasized }
        }

        add: Transition {
            NumberAnimation { property: "x"; from: root.cardWidth + root.gap; to: 0; duration: Theme.animSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: Theme.spatial }
        }

        remove: Transition {
            NumberAnimation { property: "x"; to: root.cardWidth + root.gap; duration: 300; easing.type: Easing.BezierSpline; easing.bezierCurve: Theme.emphasizedAccel }
        }
    }
}
