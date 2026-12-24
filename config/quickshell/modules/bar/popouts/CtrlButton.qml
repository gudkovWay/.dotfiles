import QtQuick
import QtQuick.Controls as QQC
import qs.config
import qs.components
import qs.services

// Round icon button of the media popout: a Material icon or a Nerd Font glyph
Item {
    id: btn

    property string icon
    property int iconSize: 22
    property int diameter: 38
    property bool active: false
    property real fill: 1
    // Nerd Font glyph drawn instead of the Material icon
    property string nerd
    // Prev/next are always drawn in the text colour
    property bool plain: false
    property string tooltip: ""
    signal clicked
    signal rightClicked

    width: diameter
    height: diameter
    opacity: enabled ? 1 : 0.35

    Rectangle {
        anchors.fill: parent
        radius: width / 2
        color: btn.active && !btn.plain
            ? Qt.alpha(Theme.accent, btnMouse.pressed ? 0.24 : (btnMouse.containsMouse ? 0.20 : 0.12))
            : Qt.alpha(Theme.text, btnMouse.pressed ? 0.14 : 0.08)
        border.width: btn.active && !btn.plain ? 1 : 0
        border.color: Qt.alpha(Theme.accent, 0.35)
        opacity: (btnMouse.containsMouse || (btn.active && !btn.plain)) ? 1 : 0
        Behavior on opacity { NumberAnimation { duration: Theme.anim } }
        Behavior on color { ColorAnimation { duration: Theme.anim } }
    }

    Icon {
        anchors.centerIn: parent
        visible: !btn.nerd
        text: btn.icon
        font.pixelSize: btn.iconSize
        fill: btn.fill
        color: btn.plain ? Theme.text : btn.active ? Theme.accent : Theme.subtext
        Behavior on color { ColorAnimation { duration: Theme.anim } }
        Behavior on fill { NumberAnimation { duration: Theme.anim } }
    }

    NerdIcon {
        anchors.centerIn: parent
        visible: !!btn.nerd
        text: btn.nerd
        font.pixelSize: btn.iconSize
        color: btn.plain ? Theme.text : btn.active ? Theme.accent : Theme.subtext
        Behavior on color { ColorAnimation { duration: Theme.anim } }
    }

    MouseArea {
        id: btnMouse
        onContainsMouseChanged: if (containsMouse) Sfx.play("hoverPop")
        onReleased: if (containsMouse) Sfx.tap("clickPop")
        anchors.fill: parent
        hoverEnabled: true
        acceptedButtons: Qt.LeftButton | Qt.RightButton
        cursorShape: Qt.PointingHandCursor
        onClicked: mouse => {
            if (mouse.button === Qt.RightButton)
                btn.rightClicked();
            else
                btn.clicked();
        }
    }

    QQC.ToolTip {
        id: btnTip
        visible: btn.tooltip.length > 0 && btn.enabled && btnMouse.containsMouse && !btnMouse.pressed
        delay: 450
        timeout: 3500
        text: btn.tooltip
        leftPadding: 8; rightPadding: 8; topPadding: 4; bottomPadding: 4
        contentItem: Label { text: btnTip.text; font.pixelSize: 11; font.weight: Font.Medium; color: Theme.text }
        background: Rectangle { radius: 6; color: Theme.bg; border.width: 1; border.color: Qt.alpha(Theme.text, 0.16) }
    }
}
