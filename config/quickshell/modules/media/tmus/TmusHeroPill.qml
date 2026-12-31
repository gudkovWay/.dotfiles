import QtQuick
import QtQuick.Controls as QQC
import qs.config
import qs.components
import qs.services

// Standalone hero action pill button (avoids Qt6/Quickshell hot-reload inline-component bug)
Rectangle {
    id: root

    property string icon: ""
    property string label: ""
    property bool active: false
    property bool primary: false
    property bool spinning: false
    property bool compact: false
    property bool reducedMotion: false
    property string tooltip: ""

    signal clicked

    activeFocusOnTab: false
    height: compact ? 26 : 32
    width: label.length > 0 ? (row.implicitWidth + (primary ? 24 : 20)) : height
    radius: height / 2
    opacity: (enabled || spinning) ? 1.0 : 0.42
    color: root.primary
        ? (root.compact
            ? (mouse.pressed && root.enabled ? Qt.darker(Theme.accent, 1.15) : (mouse.containsMouse && root.enabled ? Qt.lighter(Theme.accent, 1.08) : Theme.accent))
            : Qt.alpha(Theme.accent, mouse.pressed && root.enabled ? 0.34 : (mouse.containsMouse && root.enabled ? 0.28 : 0.20)))
        : (root.active
            ? Qt.alpha(Theme.accent, mouse.pressed && root.enabled ? 0.28 : (mouse.containsMouse && root.enabled ? 0.25 : 0.20))
            : Qt.alpha(Theme.text, mouse.pressed && root.enabled ? 0.18 : (mouse.containsMouse && root.enabled ? 0.14 : 0.08)))
    border.width: root.activeFocus ? 1.5 : ((root.primary && root.compact) ? 0 : 1)
    border.color: root.activeFocus
        ? Theme.accent
        : (root.primary && !root.compact
            ? Qt.alpha(Theme.accent, 0.56)
            : (root.active ? Qt.alpha(Theme.accent, 0.45) : Qt.alpha(Theme.text, 0.11)))
    scale: mouse.pressed && root.enabled && !root.reducedMotion ? 0.97 : 1

    Behavior on opacity {
        enabled: !root.reducedMotion
        NumberAnimation { duration: 120 }
    }
    Behavior on color {
        enabled: !root.reducedMotion
        ColorAnimation { duration: 120 }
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

    Row {
        id: row
        anchors.centerIn: parent
        spacing: root.primary ? 6 : 5

        Icon {
            id: pillIcon
            anchors.verticalCenter: parent.verticalCenter
            text: root.icon
            font.pixelSize: root.primary ? 16 : 15
            color: (root.primary && root.compact) ? Theme.bg : (root.primary ? Theme.accent : (root.active ? Theme.accent : Theme.text))

            RotationAnimation on rotation {
                from: 0
                to: 360
                duration: 900
                loops: Animation.Infinite
                running: root.spinning && !root.reducedMotion
                onRunningChanged: if (!running) pillIcon.rotation = 0
            }
        }

        Label {
            visible: root.label.length > 0
            anchors.verticalCenter: parent.verticalCenter
            text: root.label
            font.pixelSize: root.compact ? 11 : 12
            font.weight: root.primary ? Font.DemiBold : Font.Medium
            color: (root.primary && root.compact) ? Theme.bg : (root.active ? Theme.accent : Theme.text)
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
