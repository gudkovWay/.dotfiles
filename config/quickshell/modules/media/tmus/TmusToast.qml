import QtQuick
import qs.config
import qs.components

// Non-interactive micro-toast pill anchored above the key footer
Rectangle {
    id: root

    property string message: ""
    property string iconName: ""
    property bool showing: false
    property bool reducedMotion: false

    function show(text, icon) {
        if (!text || !text.length)
            return;
        message = text;
        iconName = icon || "check_circle";
        showing = true;
        dismissTimer.restart();
    }

    function hide() {
        dismissTimer.stop();
        showing = false;
    }

    implicitWidth: row.implicitWidth + 22
    implicitHeight: 28
    radius: 14
    color: Qt.alpha(Theme.surface, 0.96)
    border.width: 1
    border.color: Qt.alpha(Theme.accent, 0.42)

    visible: opacity > 0.01
    opacity: showing ? 1 : 0
    transform: Translate {
        y: root.showing || root.reducedMotion ? 0 : 8
        Behavior on y {
            enabled: !root.reducedMotion
            NumberAnimation { duration: 150; easing.type: Easing.OutCubic }
        }
    }
    Behavior on opacity {
        NumberAnimation { duration: root.reducedMotion ? 70 : 150; easing.type: Easing.OutCubic }
    }

    Row {
        id: row
        anchors.centerIn: parent
        spacing: 6

        Icon {
            visible: root.iconName.length > 0
            anchors.verticalCenter: parent.verticalCenter
            text: root.iconName
            font.pixelSize: 15
            color: Theme.accent
        }

        Label {
            anchors.verticalCenter: parent.verticalCenter
            text: root.message
            font.pixelSize: 11
            font.weight: Font.Medium
            color: Theme.text
            elide: Text.ElideRight
            width: Math.min(implicitWidth, 420)
        }
    }

    Timer {
        id: dismissTimer
        interval: 1700
        onTriggered: root.showing = false
    }
}
