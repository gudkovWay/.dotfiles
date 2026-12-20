import QtQuick
import QtQuick.Shapes
import Quickshell
import qs.config
import qs.services

Text {
    id: root

    // nf-linux-archlinux
    text: "\uf303"
    font.family: Theme.nerdFont
    font.pixelSize: 24
    color: Theme.tintAccent
    anchors.verticalCenter: parent.verticalCenter
    scale: mouse.pressed ? 0.9 : mouse.containsMouse ? 1.12 : 1
    Behavior on scale { NumberAnimation { duration: 200; easing.type: Easing.BezierSpline; easing.bezierCurve: Theme.emphasizedDecel } }

    Shape {
        z: -1
        width: 40
        height: 40
        anchors.centerIn: parent
        opacity: mouse.containsMouse ? 1 : 0
        Behavior on opacity { NumberAnimation { duration: 200 } }

        ShapePath {
            strokeWidth: -1
            fillGradient: RadialGradient {
                centerX: 20; centerY: 20; centerRadius: 20
                focalX: 20; focalY: 20
                GradientStop { position: 0; color: Qt.alpha(Theme.tintAccent, 0.42) }
                GradientStop { position: 0.35; color: Qt.alpha(Theme.tintAccent, 0.20) }
                GradientStop { position: 0.7; color: Qt.alpha(Theme.tintAccent, 0.05) }
                GradientStop { position: 1; color: "transparent" }
            }
            PathRectangle { x: 0; y: 0; width: 40; height: 40 }
        }
    }

    MouseArea {
        id: mouse
        anchors.fill: parent
        anchors.margins: -6
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onEntered: Sfx.play("hover")
        // "open", not "toggle": a click outside an open launcher already closes it
        onClicked: Quickshell.execDetached(["qs", "ipc", "call", "launcher", "open"])
    }
}
