import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Wayland
import qs.config
import qs.components
import qs.services

// Hot edge on the left side of every screen: touching it slides a tab out.
// ЛКМ — панель лимитов моделей (заменила редактор виджетов), ПКМ — редактор
// рабочего стола, как раньше. On the Top layer, so fullscreen windows cover it
Variants {
    id: root

    // Hot zone along the left edge, as a share of the screen height
    readonly property real edgeSpan: 0.15

    model: Quickshell.screens

    PanelWindow {
        id: edge

        required property var modelData
        property bool peek: false
        readonly property bool out: peek && !Desk.editing

        // Only keep the surface mapped while the pointer is near this screen's left edge
        // (avoids holding an idle NVIDIA EGL context per monitor). Falls back to always mapped
        // if Cursor.tracking is disabled.
        readonly property var monitor: Hyprland.monitorFor(modelData)
        readonly property real ui: Number(Quickshell.env("QT_SCALE_FACTOR") || 1)
        readonly property real cx: (Cursor.x - (monitor?.x ?? 0)) / ui
        readonly property real cy: (Cursor.y - (monitor?.y ?? 0)) / ui
        readonly property real monW: (monitor?.width ?? modelData?.width ?? 1920) / ui
        readonly property real monH: (monitor?.height ?? modelData?.height ?? 1080) / ui
        readonly property bool nearEdge: cx >= 0 && cy >= 0 && cx <= 160 && cy < monH && Math.abs(cy - monH / 2) <= (implicitHeight / 2 + 160)
        property bool warm: false
        onNearEdgeChanged: {
            if (nearEdge) {
                warm = true;
                edgeCool.restart();
            }
        }
        Timer {
            id: edgeCool
            interval: 3000
            onTriggered: if (!edge.nearEdge) edge.warm = false
        }

        screen: modelData
        visible: !Cursor.tracking || nearEdge || warm || peek || tab.reveal > 0
        WlrLayershell.namespace: "qs-edge"
        WlrLayershell.layer: WlrLayer.Top
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
        exclusionMode: ExclusionMode.Normal
        anchors.left: true
        implicitWidth: 64
        implicitHeight: Math.max(tab.height + 24, Math.round(modelData.height * root.edgeSpan))
        color: "transparent"
        mask: Region {
            item: strip
            Region { item: tab }
        }

        HoverHandler {
            id: edgeHover
        }

        Timer {
            running: edgeHover.hovered && !edge.peek && !Desk.editing
            interval: 120
            onTriggered: edge.peek = true
        }

        Timer {
            running: !edgeHover.hovered && edge.peek
            interval: 450
            onTriggered: edge.peek = false
        }

        Item {
            id: strip
            width: 1
            height: parent.height
        }

        // Pokes out of the edge; its left end hides past the screen,
        // so only the right corners show rounded
        Rectangle {
            id: tab

            readonly property bool hot: tabArea.containsMouse
            property int visibleWidth: hot ? 46 : 40
            property real reveal: 0
            Component.onCompleted: reveal = edge.out ? 1 : 0

            // Started by hand, so the curve matches the direction (see Popouts)
            Connections {
                target: edge
                function onOutChanged() {
                    tabAnim.stop();
                    tabAnim.to = edge.out ? 1 : 0;
                    tabAnim.duration = edge.out ? Theme.animSpatial : 260;
                    tabAnim.easing.bezierCurve = edge.out ? Theme.spatial : Theme.emphasizedAccel;
                    tabAnim.start();
                }
            }
            NumberAnimation {
                id: tabAnim
                target: tab
                property: "reveal"
                easing.type: Easing.BezierSpline
            }

            x: visibleWidth * reveal - width
            anchors.verticalCenter: parent.verticalCenter
            width: visibleWidth + radius
            height: 48
            radius: 16
            color: Qt.alpha(Theme.bg, 0.85)
            border.width: 1
            border.color: Qt.alpha(Theme.accent, hot ? 0.45 : 0.25)
            opacity: reveal

            Behavior on visibleWidth { NumberAnimation { duration: Theme.animSpatial; easing.type: Easing.BezierSpline; easing.bezierCurve: Theme.spatial } }
            Behavior on border.color { ColorAnimation { duration: Theme.anim } }

            Icon {
                x: tab.radius + (tab.visibleWidth - width) / 2
                anchors.verticalCenter: parent.verticalCenter
                text: "monitoring"
                font.pixelSize: 21
                color: tab.hot ? Theme.accent : Theme.subtext
            }

            MouseArea {
                id: tabArea
                anchors.fill: parent
                hoverEnabled: true
                onContainsMouseChanged: if (containsMouse) Sfx.play("hover")
                onReleased: if (containsMouse) Sfx.tap("click")
                cursorShape: Qt.PointingHandCursor
                acceptedButtons: Qt.LeftButton | Qt.RightButton
                onClicked: mouse => {
                    edge.peek = false;
                    if (mouse.button === Qt.RightButton)
                        Desk.editing = true;
                    else
                        Limits.toggle();
                }
            }
        }
    }
}
