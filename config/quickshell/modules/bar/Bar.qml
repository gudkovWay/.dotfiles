import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland
import qs.config
import qs.services
import qs.modules.bar.popouts

// 42px bar surface only; popouts live in a separate lazy PanelWindow below the bar
// so the bar swapchain stays 42px tall instead of 642px permanently.
PanelWindow {
    id: root

    anchors {
        top: true
        left: true
        right: true
    }
    implicitHeight: Theme.barHeight
    exclusiveZone: Theme.barHeight
    color: "transparent"

    WlrLayershell.namespace: "qs-bar"
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.None

    mask: Region {
        item: bar
    }

    readonly property var triggers: [
        { name: "keyboard", item: kb },
        { name: "network", item: network },
        { name: "vpn", item: vpn },
        { name: "bluetooth", item: bluetooth },
        { name: "volume", item: volume },
        { name: "battery", item: battery },
        { name: "calendar", item: clock },
        { name: "power", item: power },
        { name: "media", item: visualizer }
    ]

    // Hit zones hug the items: the gaps between them are neutral, so a diagonal
    // move towards the open panel doesn't clip a neighbour
    function within(item, x) {
        const left = item.mapToItem(null, 0, 0).x - 4;
        return item.visible && x >= left && x <= left + item.width + 8;
    }

    function triggerAt(x) {
        return triggers.find(t => within(t.item, x)) ?? null;
    }

    function itemAt(x) {
        for (const item of [...status.children, clock, power])
            if (within(item, x))
                return item;
        return null;
    }

    function trayAt(x) {
        return tray.entryAt(x);
    }

    property var pending: null

    // Trigger under the pointer, for the hover pill
    property Item hovered: null
    // Items that open a popout get its sound instead
    onHoveredChanged: if (hovered && !triggers.some(t => t.item === hovered)) Sfx.play("hover")
    readonly property Item litItem: triggers.find(t => t.name === popouts.current)?.item ?? null
    // While a panel is open the pill marks its item, so it moves together with the panel
    // The clock is a pill of its own and lights up by itself, the visualizer needs none
    readonly property Item pillItem: {
        const item = popouts.open ? litItem : hovered;
        return item === clock || item === visualizer ? null : item;
    }

    function track() {
        if (!hover.hovered) {
            hovered = null;
            pending = null;
            if (!popHover.hovered)
                popouts.leave();
            return;
        }
        const p = hover.point.position;
        const t = triggerAt(p.x);
        hovered = t?.item ?? trayAt(p.x);
        if (!t) {
            const item = itemAt(p.x);
            pending = null;
            // A gap inside the row keeps the panel, anything else closes it
            const r = rightRow.mapToItem(null, 0, 0).x;
            if (!item && popouts.open && p.x >= r && p.x <= r + rightRow.width)
                return popouts.stay();
            return popouts.leave();
        }
        if (!popouts.open || t.name === popouts.current) {
            pending = null;
            return popouts.show(t.name, t.item);
        }
        // From the other half of the bar the panel only closes
        if (popouts.far(t.name, t.item)) {
            pending = null;
            return popouts.leave();
        }
        // Switching to another item waits for the pointer to settle on it
        popouts.stay();
        if (pending !== t) {
            pending = t;
            switchDelay.restart();
        }
    }

    Timer {
        id: switchDelay
        interval: 140
        onTriggered: if (root.pending) {
            popouts.show(root.pending.name, root.pending.item);
            root.pending = null;
        }
    }

    // Called by shell.qml's single IPC dispatcher for the focused monitor
    function togglePower() {
        if (popouts.current === "power") {
            popouts.close();
            return;
        }
        popouts.close();
        popouts.show("power", power);
        popouts.pinned = true;
    }

    function toggleMedia() {
        if (popouts.current === "media")
            popouts.close();
        else
            root.openMedia(false);
    }

    function openMedia(fx) {
        popouts.close();
        popouts.show("media", visualizer);
        popouts.pinned = true;
        popouts.fx = fx;
    }

    HyprlandFocusGrab {
        windows: [root, popoutsWin]
        active: popouts.pinned
        onCleared: popouts.close()
    }

    // Separate surface below the bar: mapped only while a popout is open or animating,
    // keeping Bar itself at 42px (15x smaller idle swapchain).
    PanelWindow {
        id: popoutsWin

        screen: root.screen
        visible: popouts.open || popouts.reveal > 0
        anchors {
            top: true
            left: true
            right: true
        }
        margins.top: Theme.barHeight
        implicitHeight: Math.min(642, (root.screen?.height ?? 1080) - Theme.barHeight)
        exclusionMode: ExclusionMode.Ignore
        color: "transparent"

        WlrLayershell.namespace: "qs-popouts"
        WlrLayershell.layer: WlrLayer.Top
        WlrLayershell.keyboardFocus: popouts.pinned ? WlrKeyboardFocus.OnDemand : WlrKeyboardFocus.None

        mask: Region { item: popouts.hitbox }

        Item {
            anchors.fill: parent

            HoverHandler {
                id: popHover
                onHoveredChanged: {
                    if (hovered) {
                        root.pending = null;
                        popouts.stay();
                    } else if (!hover.hovered) {
                        popouts.leave();
                    }
                }
            }

            Popouts {
                id: popouts
                anchors.fill: parent
            }
        }
    }

    // Caffeine holds an idle inhibitor on the bar's always-visible surface
    IdleInhibitor {
        window: root
        enabled: Caffeine.enabled
    }

    Item {
        anchors.fill: parent

        HoverHandler {
            id: hover
            onPointChanged: root.track()
            onHoveredChanged: root.track()
        }

        Connections {
            target: popouts
            function onBusyChanged() {
                if (!popouts.busy && !hover.hovered && !popHover.hovered)
                    popouts.leave();
                else
                    root.track();
            }
        }

        Rectangle {
            id: bar

            width: parent.width
            height: Theme.barHeight
            color: Theme.bg

            // Match the cursor to the expanded trigger area used by track().
            HoverHandler {
                enabled: root.hovered !== null
                cursorShape: Qt.PointingHandCursor
            }

            Rectangle {
                id: leftPill
                anchors.left: parent.left
                anchors.leftMargin: 8
                anchors.verticalCenter: parent.verticalCenter
                width: leftRow.implicitWidth + 28
                height: 30
                radius: height / 2
                color: Theme.surface

                Row {
                    id: leftRow
                    anchors.centerIn: parent
                    spacing: 16

                    OsLogo {}
                    Workspaces { screen: root.screen }
                    Visualizer {
                        id: visualizer
                        // Right click opens the player with its effects section, or folds it back
                        onFxRequested: {
                            if (popouts.current !== "media")
                                return root.openMedia(true);
                            if (popouts.fx && popouts.pinned)
                                return popouts.close();
                            popouts.fx = true;
                            popouts.pinned = true;
                        }
                    }
                }
            }

            // Tray background, drawn under the hover pill like the status group's.
            // It also unfolds the tray, so the folded row opens from its padding too
            Rectangle {
                id: trayBg

                anchors.left: leftPill.right
                anchors.leftMargin: 8
                anchors.verticalCenter: parent.verticalCenter
                width: tray.width + 28
                height: 30
                radius: height / 2
                color: Theme.surface
                visible: tray.count > 0

                HoverHandler {
                    id: trayHover
                }
            }

            // Background of the status group, drawn under the hover pill
            Rectangle {
                x: rightRow.x + status.x - 14
                width: status.width + 28
                height: 30
                anchors.verticalCenter: parent.verticalCenter
                radius: height / 2
                color: Theme.surface
            }

            // State layer behind the hovered item, gliding between items
            Rectangle {
                id: pill

                // Keeps the last spot while fading out
                readonly property Item target: root.pillItem

                function place() {
                    if (!target)
                        return;
                    x = target.mapToItem(bar, 0, 0).x - 8;
                    width = target.width + 16;
                }

                onTargetChanged: place()

                Connections {
                    target: pill.target
                    function onWidthChanged() { pill.place(); }
                    function onXChanged() { pill.place(); }
                }
                height: 26
                anchors.verticalCenter: parent.verticalCenter
                radius: height / 2
                color: Qt.alpha(Theme.secondary, popouts.open ? 0.16 : 0.12)
                opacity: root.pillItem ? 1 : 0

                Behavior on x { enabled: pill.opacity > 0; NumberAnimation { duration: 300; easing.type: Easing.BezierSpline; easing.bezierCurve: Theme.emphasizedDecel } }
                Behavior on width { enabled: pill.opacity > 0; NumberAnimation { duration: 300; easing.type: Easing.BezierSpline; easing.bezierCurve: Theme.emphasizedDecel } }
                Behavior on opacity { NumberAnimation { duration: Theme.anim; easing.type: Easing.OutCubic } }
            }

            Tray {
                id: tray
                x: leftPill.x + leftPill.width + 8 + 14
                visible: count > 0
                hovered: trayHover.hovered
            }

            Row {
                id: rightRow

                anchors.right: parent.right
                anchors.rightMargin: 16
                anchors.verticalCenter: parent.verticalCenter
                spacing: 24

                Recording {}

                Row {
                    id: status
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 16

                    KbLayout { id: kb; visible: Keyboard.layouts.length > 1; lit: popouts.current === "keyboard" }
                    NetworkIcon { id: network; lit: popouts.current === "network" }
                    VpnIcon { id: vpn; lit: popouts.current === "vpn" }
                    Bluetooth { id: bluetooth; lit: popouts.current === "bluetooth" }
                    Volume { id: volume; lit: popouts.current === "volume" }
                    Battery { id: battery; lit: popouts.current === "battery" }
                }

                Clock { id: clock; lit: popouts.current === "calendar" }
                PowerButton { id: power; lit: popouts.current === "power" }
            }
        }

    }
}
