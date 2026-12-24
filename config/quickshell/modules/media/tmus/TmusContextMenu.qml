import QtQuick
import QtQuick.Controls as QQC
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
    property real maxHeight: 360
    property int menuWidth: 224
    property point lastPointer: Qt.point(-1, -1)

    signal triggered(string action, var payload)
    signal closed()

    function expectedHeight() {
        const headerH = headerText.length > 0 ? 24 : 0;
        const rowsH = (items ? items.length : 0) * 34;
        return Math.min(headerH + rowsH + 12, Math.max(80, maxHeight));
    }

    function ensureCurrentVisible() {
        if (current < 0 || !items || current >= items.length)
            return;
        if (menuFlick.height <= 0 || menuFlick.contentHeight <= menuFlick.height)
            return;
        const headerH = headerText.length > 0 ? 24 : 0;
        const rowTop = headerH + current * 34;
        const rowBottom = rowTop + 34;
        if (rowTop < menuFlick.contentY)
            menuFlick.contentY = rowTop;
        else if (rowBottom > menuFlick.contentY + menuFlick.height)
            menuFlick.contentY = Math.max(0, rowBottom - menuFlick.height);
    }

    function handleKey(event) {
        if (!open)
            return false;

        const ctrl = !!(event.modifiers & Qt.ControlModifier);
        const shift = !!(event.modifiers & Qt.ShiftModifier);
        const alt = !!(event.modifiers & Qt.AltModifier);
        const meta = !!(event.modifiers & Qt.MetaModifier);
        const bare = !ctrl && !alt && !meta && !shift;
        const scan = event.nativeScanCode;
        const ch = (event.text || "").toLowerCase();

        // Allowlist: Ctrl+Up / Ctrl+Down bubbles to MediaShade volume control
        if (ctrl && !alt && !meta && (event.key === Qt.Key_Up || event.key === Qt.Key_Down)) {
            event.accepted = false;
            return false;
        }

        // Escape or Ctrl+H: close popover (checked BEFORE empty-items guard!)
        if (event.key === Qt.Key_Escape || (ctrl && !alt && !meta && !shift && (event.key === Qt.Key_H || scan === 43 || ch === "р"))) {
            if (!event.isAutoRepeat)
                closed();
            event.accepted = true;
            return true;
        }

        const n = items ? items.length : 0;
        if (!n) {
            event.accepted = true;
            return true;
        }

        // Down: Down / Tab / j / Ctrl+j / Ctrl+n
        if ((event.key === Qt.Key_Down && !ctrl && !alt && !meta && !shift) ||
            (event.key === Qt.Key_Tab && !ctrl && !alt && !meta && !shift) ||
            (bare && (event.key === Qt.Key_J || scan === 44 || ch === "о")) ||
            (ctrl && !alt && !meta && !shift && (event.key === Qt.Key_J || scan === 44 || ch === "о" || event.key === Qt.Key_N || scan === 57 || ch === "т"))) {
            current = (current + 1) % n;
            event.accepted = true;
            return true;
        }

        // Up: Up / Backtab / Shift+Tab / k / Ctrl+k / Ctrl+p
        if ((event.key === Qt.Key_Up && !ctrl && !alt && !meta && !shift) ||
            event.key === Qt.Key_Backtab ||
            (event.key === Qt.Key_Tab && shift && !ctrl && !alt && !meta) ||
            (bare && (event.key === Qt.Key_K || scan === 45 || ch === "л")) ||
            (ctrl && !alt && !meta && !shift && (event.key === Qt.Key_K || scan === 45 || ch === "л" || event.key === Qt.Key_P || scan === 33 || ch === "з"))) {
            current = (Math.max(current, 0) - 1 + n) % n;
            event.accepted = true;
            return true;
        }

        // Confirm: Enter / Return / Ctrl+L
        if (((event.key === Qt.Key_Return || event.key === Qt.Key_Enter) && !alt && !meta) ||
            (ctrl && !alt && !meta && !shift && (event.key === Qt.Key_L || scan === 46 || ch === "д"))) {
            if (!event.isAutoRepeat && current >= 0 && current < n) {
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

    onOpenChanged: {
        if (open) {
            lastPointer = Qt.point(-1, -1);
            menuFlick.contentY = 0;
        }
    }
    onCurrentChanged: ensureCurrentVisible()

    width: menuWidth
    height: Math.min(column.implicitHeight + 12, Math.max(80, maxHeight))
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
        enabled: root.open
        acceptedButtons: Qt.AllButtons
    }

    Flickable {
        id: menuFlick

        anchors.fill: parent
        anchors.margins: 6
        clip: true
        contentWidth: width
        contentHeight: column.implicitHeight
        interactive: contentHeight > height
        boundsBehavior: Flickable.StopAtBounds

        QQC.ScrollBar.vertical: QQC.ScrollBar {
            id: menuVbar
            policy: menuFlick.contentHeight > menuFlick.height ? QQC.ScrollBar.AlwaysOn : QQC.ScrollBar.AlwaysOff
            width: 5
            opacity: hovered || pressed || menuFlick.moving ? 0.72 : 0.35
            Behavior on opacity { NumberAnimation { duration: 140 } }
            background: null
            contentItem: Rectangle {
                implicitWidth: 3
                radius: 2
                color: menuVbar.pressed ? Theme.accent : Qt.alpha(Theme.subtext, 0.55)
            }
        }

        Column {
            id: column
            width: menuFlick.width - (menuVbar.policy === QQC.ScrollBar.AlwaysOn ? 6 : 0)

            Item {
                visible: root.headerText.length > 0
                width: parent.width
                height: visible ? 24 : 0

                Label {
                    anchors.left: parent.left
                    anchors.leftMargin: 10
                    anchors.right: parent.right
                    anchors.rightMargin: 10
                    anchors.verticalCenter: parent.verticalCenter
                    text: root.headerText
                    font.pixelSize: 10
                    font.weight: Font.DemiBold
                    font.letterSpacing: 0.7
                    color: Theme.subtext
                    elide: Text.ElideRight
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
                    enabled: root.open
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
}
