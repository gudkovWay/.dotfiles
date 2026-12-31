import QtQuick
import QtQuick.Controls as QQC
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
    property bool spinning: false
    property bool subtleBg: true
    property string tooltip: ""
    property bool reducedMotion: false

    signal clicked

    activeFocusOnTab: false
    width: size
    height: size
    radius: cornerRadius
    opacity: (enabled || spinning) ? 1.0 : 0.38
    color: root.active
        ? Qt.alpha(Theme.accent, mouse.pressed && root.enabled ? 0.28 : (mouse.containsMouse && root.enabled ? 0.24 : 0.16))
        : Qt.alpha(Theme.text, mouse.pressed && root.enabled ? 0.18 : (mouse.containsMouse && root.enabled ? 0.12 : (root.subtleBg ? 0.05 : 0)))
    border.width: root.activeFocus ? 1.5 : (root.subtleBg || root.active ? 1 : 0)
    border.color: root.activeFocus
        ? Theme.accent
        : (root.active
            ? Qt.alpha(Theme.accent, 0.40)
            : Qt.alpha(Theme.text, mouse.containsMouse && root.enabled ? 0.12 : 0.06))
    scale: mouse.pressed && root.enabled && !root.reducedMotion ? 0.94 : 1

    Behavior on opacity {
        enabled: !root.reducedMotion
        NumberAnimation { duration: 120 }
    }
    Behavior on color {
        enabled: !root.reducedMotion
        ColorAnimation { duration: 140 }
    }
    Behavior on scale {
        enabled: !root.reducedMotion
        NumberAnimation { duration: 90 }
    }

    Keys.onPressed: event => {
        if (!root.enabled || event.isAutoRepeat)
            return;
        if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Space) {
            event.accepted = true;
            Sfx.tap("click");
            root.clicked();
        }
    }

    Icon {
        id: btnIcon
        anchors.centerIn: parent
        text: root.icon
        font.pixelSize: root.iconSize
        fill: root.filled ? 1 : 0
        color: (root.active || root.accented) ? Theme.accent : (mouse.containsMouse && root.enabled ? Theme.text : Theme.subtext)

        RotationAnimation on rotation {
            from: 0
            to: 360
            duration: 900
            loops: Animation.Infinite
            running: root.spinning && !root.reducedMotion
            onRunningChanged: if (!running) btnIcon.rotation = 0
        }
    }

    MouseArea {
        id: mouse
        anchors.fill: parent
        enabled: root.enabled || root.spinning
        hoverEnabled: true
        cursorShape: root.spinning ? Qt.BusyCursor : (root.enabled ? Qt.PointingHandCursor : Qt.ArrowCursor)
        onClicked: {
            if (!root.enabled)
                return;
            Sfx.tap("click");
            root.clicked();
        }
    }

    QQC.ToolTip {
        id: tip
        visible: root.tooltip.length > 0 && (root.enabled || root.spinning) && mouse.containsMouse && !mouse.pressed
        delay: 450
        timeout: 3500
        text: root.tooltip
        leftPadding: 8
        rightPadding: 8
        topPadding: 4
        bottomPadding: 4

        contentItem: Label {
            text: tip.text
            font.pixelSize: 11
            font.weight: Font.Medium
            color: Theme.text
        }
        background: Rectangle {
            radius: 6
            color: Theme.bg
            border.width: 1
            border.color: Qt.alpha(Theme.text, 0.16)
        }
    }
}
