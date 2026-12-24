import QtQuick
import qs.config
import qs.components
import qs.services

// Standalone icon button (avoids Qt6/Quickshell hot-reload inline-component bug)
Rectangle {
    id: root

    property string icon: ""
    property int size: 28
    property int cornerRadius: 8
    property int iconSize: 15
    property bool filled: false
    property bool active: false
    property bool accented: false
    property bool subtleBg: true

    signal clicked

    width: size
    height: size
    radius: cornerRadius
    anchors.verticalCenter: parent ? parent.verticalCenter : undefined
    color: root.active
        ? Qt.alpha(Theme.accent, mouse.containsMouse ? 0.24 : 0.16)
        : Qt.alpha(Theme.text, mouse.pressed ? 0.18 : mouse.containsMouse ? 0.12 : (root.subtleBg ? 0.05 : 0))
    border.width: root.subtleBg || root.active ? 1 : 0
    border.color: root.active
        ? Qt.alpha(Theme.accent, 0.40)
        : Qt.alpha(Theme.text, mouse.containsMouse ? 0.12 : 0.06)
    Behavior on color { ColorAnimation { duration: 140 } }

    Icon {
        anchors.centerIn: parent
        text: root.icon
        font.pixelSize: root.iconSize
        fill: root.filled ? 1 : 0
        color: (root.active || root.accented) ? Theme.accent : (mouse.containsMouse ? Theme.text : Theme.subtext)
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
