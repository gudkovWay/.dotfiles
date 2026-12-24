import QtQuick
import qs.config
import qs.components
import qs.services

// Standalone hero action pill button (avoids Qt6/Quickshell hot-reload inline-component bug)
Rectangle {
    id: root

    property string icon: ""
    property string label: ""
    property bool active: false
    property bool compact: false
    property bool reducedMotion: false

    signal clicked

    height: compact ? 26 : 29
    width: label.length > 0 ? (row.implicitWidth + 18) : height
    radius: height / 2
    color: root.active
        ? Qt.alpha(Theme.accent, 0.20)
        : Qt.alpha(Theme.text, mouse.pressed ? 0.18 : mouse.containsMouse ? 0.14 : 0.08)
    border.width: 1
    border.color: root.active ? Qt.alpha(Theme.accent, 0.45) : Qt.alpha(Theme.text, 0.10)
    scale: mouse.pressed && !root.reducedMotion ? 0.97 : 1
    Behavior on scale { NumberAnimation { duration: 90 } }

    Row {
        id: row
        anchors.centerIn: parent
        spacing: 5

        Icon {
            anchors.verticalCenter: parent.verticalCenter
            text: root.icon
            font.pixelSize: 15
            color: root.active ? Theme.accent : Theme.text
        }

        Label {
            visible: root.label.length > 0
            anchors.verticalCenter: parent.verticalCenter
            text: root.label
            font.pixelSize: 11
            font.weight: Font.Medium
            color: root.active ? Theme.accent : Theme.text
        }
    }

    MouseArea {
        id: mouse
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: {
            Sfx.tap("click");
            root.clicked();
        }
    }
}
