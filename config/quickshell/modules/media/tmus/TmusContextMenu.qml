import QtQuick
import qs.config
import qs.components
import qs.services

// Native Quickshell track action popover (mirrors Launcher ContextMenu styling)
Rectangle {
    id: root

    property var items: [] // [{ action, icon, text, hint }]
    property int current: -1
    property bool open: false
    property bool flipped: false
    property bool reducedMotion: false
    property point lastPointer: Qt.point(-1, -1)

    signal triggered(string action)
    signal closed()

    function handleKey(event) {
        if (!open)
            return false;
        const n = items ? items.length : 0;
        if (!n)
            return false;
        if (event.key === Qt.Key_Escape) {
            if (!event.isAutoRepeat)
                closed();
            event.accepted = true;
            return true;
        }
        if (event.key === Qt.Key_Down || event.key === Qt.Key_Tab || (!event.modifiers && event.nativeScanCode === 44)) {
            current = (current + 1) % n;
            event.accepted = true;
            return true;
        }
        if (event.key === Qt.Key_Up || event.key === Qt.Key_Backtab || (!event.modifiers && event.nativeScanCode === 45)) {
            current = (Math.max(current, 0) - 1 + n) % n;
            event.accepted = true;
            return true;
        }
        if ((event.key === Qt.Key_Return || event.key === Qt.Key_Enter) && current >= 0 && current < n) {
            if (!event.isAutoRepeat)
                triggered(items[current].action);
            event.accepted = true;
            return true;
        }
        event.accepted = true;
        return true;
    }

    onOpenChanged: if (open) lastPointer = Qt.point(-1, -1)

    width: 212
    height: column.implicitHeight + 12
    radius: Theme.radius
    color: Theme.surface
    border.width: 1
    border.color: Qt.alpha(Theme.accent, 0.28)

    visible: opacity > 0
    opacity: open ? 1 : 0
    scale: open || reducedMotion ? 1 : 0.94
    transformOrigin: flipped ? Item.BottomLeft : Item.TopLeft

    Behavior on opacity {
        NumberAnimation { duration: root.reducedMotion ? 80 : (root.open ? 160 : 110); easing.type: Easing.OutCubic }
    }
    Behavior on scale {
        enabled: !root.reducedMotion
        NumberAnimation { duration: root.open ? 160 : 110; easing.type: Easing.OutCubic }
    }

    MouseArea {
        anchors.fill: parent
    }

    Column {
        id: column
        x: 6
        y: 6
        width: parent.width - 12

        Repeater {
            model: root.items

            MouseArea {
                id: item

                required property var modelData
                required property int index
                readonly property bool isCurrent: root.current === index

                width: column.width
                height: 34
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor

                onPositionChanged: mouse => {
                    const p = mapToGlobal(mouse.x, mouse.y);
                    if (root.lastPointer.x < 0) {
                        root.lastPointer = p;
                        return;
                    }
                    const dx = p.x - root.lastPointer.x;
                    const dy = p.y - root.lastPointer.y;
                    if (dx * dx + dy * dy < 9)
                        return;
                    root.lastPointer = p;
                    if (root.current !== index) {
                        root.current = index;
                        Sfx.play("hover");
                    }
                }
                onClicked: {
                    Sfx.tap("click");
                    root.triggered(modelData.action);
                }

                Rectangle {
                    anchors.fill: parent
                    radius: Theme.radius - 4
                    color: Qt.alpha(Theme.accent, 0.16)
                    opacity: item.isCurrent ? 1 : 0
                    Behavior on opacity { NumberAnimation { duration: 110 } }
                }

                Icon {
                    id: itemIcon
                    x: 10
                    anchors.verticalCenter: parent.verticalCenter
                    text: item.modelData.icon ?? ""
                    font.pixelSize: 17
                    color: item.isCurrent ? Theme.accent : Theme.subtext
                }

                Label {
                    anchors.left: itemIcon.right
                    anchors.leftMargin: 10
                    anchors.right: itemHint.left
                    anchors.rightMargin: 6
                    anchors.verticalCenter: parent.verticalCenter
                    font.pixelSize: 13
                    text: item.modelData.text ?? ""
                    color: item.isCurrent ? Theme.accent : Theme.text
                    elide: Text.ElideRight
                }

                Label {
                    id: itemHint
                    anchors.right: parent.right
                    anchors.rightMargin: 10
                    anchors.verticalCenter: parent.verticalCenter
                    font.pixelSize: 11
                    font.weight: Font.Normal
                    text: item.modelData.hint ?? ""
                    color: Theme.subtext
                }
            }
        }
    }
}
