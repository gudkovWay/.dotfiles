import QtQuick
import qs.config
import qs.components
import qs.services

// Native Quickshell track action & multi-artist collaborator popover
// Supports j/k, Ctrl+j/k/n/p, Ctrl+l (confirm), Ctrl+h/Esc (close), and 1-9 direct digit select
Rectangle {
    id: root

    property var items: [] // [{ action, icon, text, hint, payload? }]
    property string headerText: ""
    property int current: -1
    property bool open: false
    property bool flipped: false
    property bool reducedMotion: false
    property point lastPointer: Qt.point(-1, -1)

    signal triggered(string action, var payload)
    signal closed()

    function expectedHeight() {
        const headerH = headerText.length > 0 ? 24 : 0;
        const rowsH = (items ? items.length : 0) * 34;
        return headerH + rowsH + 12;
    }

    function handleKey(event) {
        if (!open)
            return false;
        const n = items ? items.length : 0;
        if (!n)
            return false;

        const ctrl = !!(event.modifiers & Qt.ControlModifier);
        const alt = !!(event.modifiers & Qt.AltModifier);
        const meta = !!(event.modifiers & Qt.MetaModifier);
        const bare = !ctrl && !alt && !meta;
        const scan = event.nativeScanCode;
        const ch = (event.text || "").toLowerCase();

        // Escape or Ctrl+H: close popover
        if (event.key === Qt.Key_Escape || (ctrl && (event.key === Qt.Key_H || scan === 43 || ch === "р"))) {
            if (!event.isAutoRepeat)
                closed();
            event.accepted = true;
            return true;
        }

        // Down: Down / Tab / j / Ctrl+j / Ctrl+n
        if (event.key === Qt.Key_Down || event.key === Qt.Key_Tab ||
            (bare && (event.key === Qt.Key_J || scan === 44 || ch === "о")) ||
            (ctrl && (event.key === Qt.Key_J || scan === 44 || ch === "о" || event.key === Qt.Key_N || scan === 57))) {
            current = (current + 1) % n;
            event.accepted = true;
            return true;
        }

        // Up: Up / Backtab / k / Ctrl+k / Ctrl+p
        if (event.key === Qt.Key_Up || event.key === Qt.Key_Backtab ||
            (bare && (event.key === Qt.Key_K || scan === 45 || ch === "л")) ||
            (ctrl && (event.key === Qt.Key_K || scan === 45 || ch === "л" || event.key === Qt.Key_P || scan === 33))) {
            current = (Math.max(current, 0) - 1 + n) % n;
            event.accepted = true;
            return true;
        }

        // Confirm: Enter / Return / Ctrl+L
        if ((event.key === Qt.Key_Return || event.key === Qt.Key_Enter ||
            (ctrl && (event.key === Qt.Key_L || scan === 46 || ch === "д"))) && current >= 0 && current < n) {
            if (!event.isAutoRepeat) {
                const it = items[current];
                triggered(it.action, it.payload ?? null);
            }
            event.accepted = true;
            return true;
        }

        // Direct 1-9 digit quick-select (ideal for Multi-Artist Collab Picker!)
        if (bare && !event.isAutoRepeat) {
            let digit = -1;
            if (event.key >= Qt.Key_1 && event.key <= Qt.Key_9)
                digit = event.key - Qt.Key_1;
            else if (scan >= 10 && scan <= 18)
                digit = scan - 10;
            if (digit >= 0 && digit < n) {
                const picked = items[digit];
                triggered(picked.action, picked.payload ?? null);
                event.accepted = true;
                return true;
            }
        }

        event.accepted = true;
        return true;
    }

    onOpenChanged: if (open) lastPointer = Qt.point(-1, -1)

    width: 224
    height: column.implicitHeight + 12
    radius: Theme.radius
    color: Qt.alpha(Theme.surface, 0.98)
    border.width: 1
    border.color: Qt.alpha(Theme.accent, 0.30)

    visible: opacity > 0
    opacity: open ? 1 : 0
    scale: open || reducedMotion ? 1 : 0.94
    transformOrigin: flipped ? Item.BottomLeft : Item.TopLeft

    Behavior on opacity {
        NumberAnimation { duration: root.reducedMotion ? 80 : (root.open ? 150 : 100); easing.type: Easing.OutCubic }
    }
    Behavior on scale {
        enabled: !root.reducedMotion
        NumberAnimation { duration: root.open ? 150 : 100; easing.type: Easing.OutCubic }
    }

    MouseArea {
        anchors.fill: parent
    }

    Column {
        id: column
        x: 6
        y: 6
        width: parent.width - 12

        Item {
            visible: root.headerText.length > 0
            width: parent.width
            height: visible ? 24 : 0

            Label {
                x: 10
                anchors.verticalCenter: parent.verticalCenter
                text: root.headerText
                font.pixelSize: 10
                font.weight: Font.DemiBold
                font.letterSpacing: 0.7
                color: Theme.subtext
            }
        }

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
                    root.triggered(modelData.action, modelData.payload ?? null);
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
