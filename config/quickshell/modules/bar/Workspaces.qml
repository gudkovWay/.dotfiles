import QtQuick
import QtQuick.Shapes
import Quickshell
import Quickshell.Hyprland
import qs.config
import qs.services

Item {
    id: root

    required property ShellScreen screen
    property int count: 5
    readonly property int dotSize: 15
    readonly property int gap: 7

    readonly property HyprlandMonitor monitor: Hyprland.monitorFor(screen)
    readonly property int activeId: monitor?.activeWorkspace?.id ?? -1
    readonly property int lastId: Math.max(count * 2, ...Hyprland.workspaces.values.map(w => w.id))
    property int first: 1

    onActiveIdChanged: {
        if (activeId > 0)
            Sfx.play("workspace", 80);
        if (activeId < 1)
            return;
        // Exactly one dot to the right of the active one, rest on the left
        first = Math.max(1, activeId - count + 2);
    }

    function go(id) {
        Hyprland.dispatch(`hl.dsp.focus({ workspace = ${id} })`);
    }

    implicitWidth: count * dotSize + (count - 1) * gap + 2
    implicitHeight: 24
    anchors.verticalCenter: parent.verticalCenter
    clip: true

    Row {
        id: strip

        x: 1 - (root.first - 1) * (root.dotSize + root.gap)
        anchors.verticalCenter: parent.verticalCenter
        spacing: root.gap
        // Moved as a texture while shifting so subpixel offsets don't snap
        layer.enabled: shift.running
        layer.smooth: true

        Behavior on x { NumberAnimation { id: shift; duration: Theme.anim * 1.4; easing.type: Easing.OutCubic } }

        Repeater {
            model: root.lastId

            Item {
                id: slot

                required property int index
                readonly property int wsId: index + 1
                readonly property HyprlandWorkspace ws: Hyprland.workspaces.values.find(w => w.id === wsId) ?? null
                readonly property bool active: root.activeId === wsId
                readonly property bool occupied: (ws?.toplevels.values.length ?? 0) > 0

                width: root.dotSize
                height: 24

                Shape {
                    anchors.centerIn: parent
                    width: 24
                    height: 24
                    opacity: mouse.containsMouse ? 1 : 0
                    Behavior on opacity { NumberAnimation { duration: 200 } }

                    ShapePath {
                        strokeWidth: -1
                        fillGradient: RadialGradient {
                            centerX: 12; centerY: 12; centerRadius: 12
                            focalX: 12; focalY: 12
                            GradientStop { position: 0; color: Qt.rgba(0.75, 0.75, 0.75, 0.20) }
                            GradientStop { position: 0.35; color: Qt.rgba(0.75, 0.75, 0.75, 0.09) }
                            GradientStop { position: 0.7; color: Qt.rgba(0.75, 0.75, 0.75, 0.025) }
                            GradientStop { position: 1; color: "transparent" }
                        }
                        PathRectangle { x: 0; y: 0; width: 24; height: 24 }
                    }
                }

                Rectangle {
                    anchors.centerIn: parent
                    width: root.dotSize
                    height: root.dotSize
                    radius: root.dotSize / 2
                    scale: slot.active ? 1 : 10 / 15
                    color: slot.active ? Theme.tintAccent
                         : mouse.containsMouse ? "#929092"
                         : slot.occupied ? Theme.tintSubtext
                         : Theme.tintMuted

                    Behavior on scale { NumberAnimation { duration: Theme.anim; easing.type: Easing.OutCubic } }
                    Behavior on color { ColorAnimation { duration: Theme.anim } }
                }

                MouseArea {
                    id: mouse
                    anchors.fill: parent
                    anchors.margins: -3
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onEntered: Sfx.play("hover")
                    onClicked: root.go(slot.wsId)
                }
            }
        }
    }

    WheelHandler {
        acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
        onWheel: event => {
            const step = event.angleDelta.y < 0 ? 1 : -1;
            const next = Math.max(1, Math.min(root.lastId, root.activeId + step));
            if (next !== root.activeId)
                root.go(next);
        }
    }
}
