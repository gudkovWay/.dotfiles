import QtQuick
import Quickshell
import Quickshell.Services.SystemTray
import qs.config
import qs.services

// System tray. Folded it shows the first app only; hover over the tray pill and the row unfolds to
// the right just far enough for every app in the tray, then folds back once the pointer leaves.
// Click activates, middle click is the secondary action, right click opens the app's menu, wheel scrolls.
Item {
    id: root

    readonly property int count: SystemTray.items.values.length
    // Fed by the bar, whose tray pill is wider than the folded row itself
    property bool hovered: false
    // An open app menu keeps the row unfolded, so its anchor does not shift under the menu
    property int menus: 0
    readonly property bool unfolded: hovered || menus > 0

    // Apps that only send pixmaps, mapped to their panel icon
    readonly property var panelNames: ({ TelegramDesktop: "telegram-panel" })
    // Apps shown with their icon from the main theme instead of Papirus
    readonly property var themeNames: ({ "spotify-client": "spotify-launcher" })

    // Papirus ships monochrome icons drawn for trays; anything it lacks falls back to the app's own icon
    function panelIcon(item) {
        if (themeNames[item.id])
            return Quickshell.iconPath(themeNames[item.id]);
        const themed = item.icon.startsWith("image://icon/") ? item.icon.slice(13).split("?")[0] : "";
        const name = panelNames[item.id] ?? themed;
        return name && !name.startsWith("/") ? `file:///usr/share/icons/Papirus/22x22/panel/${name}.svg` : "";
    }

    // Entry under x in window coordinates; a folded row only answers for the part it shows
    function entryAt(x) {
        const left = mapToItem(null, 0, 0).x;
        if (x < left - 4 || x > left + width + 8)
            return null;
        for (let i = 0; i < entries.count; ++i) {
            const item = entries.itemAt(i);
            const l = item.mapToItem(null, 0, 0).x - 4;
            if (x >= l && x <= l + item.width + 12)
                return item;
        }
        return null;
    }

    readonly property int slot: 22

    implicitHeight: slot
    width: unfolded ? row.implicitWidth : slot
    clip: true
    anchors.verticalCenter: parent.verticalCenter

    Behavior on width {
        NumberAnimation {
            duration: 300
            easing.type: Easing.BezierSpline
            easing.bezierCurve: Theme.emphasizedDecel
        }
    }

    Row {
        id: row

        spacing: 12

        Repeater {
            id: entries
            model: SystemTray.items

            Item {
                id: entry

                required property SystemTrayItem modelData

                property bool fallback: false

                implicitWidth: root.slot
                implicitHeight: root.slot

                // The layer sits on the full cell, so whatever its rounding to whole pixels clips is empty margin
                Item {
                    id: icon
                    anchors.fill: parent
                    scale: mouse.pressed ? 0.88 : 1
                    Behavior on scale { NumberAnimation { duration: 200; easing.type: Easing.BezierSpline; easing.bezierCurve: Theme.emphasizedDecel } }

                    layer.enabled: true
                    layer.effect: ShaderEffect {
                        property color color: Theme.barAccent
                        Behavior on color { ColorAnimation { duration: Theme.anim } }
                        fragmentShader: Qt.resolvedUrl("../../shaders/tint.frag.qsb")
                    }

                    Image {
                        anchors.fill: parent
                        // Theme icons fill their canvas, Papirus panel ones leave a margin
                        anchors.margins: root.themeNames[entry.modelData.id] && !entry.fallback ? 2 : 0
                        source: entry.fallback ? entry.modelData.icon : root.panelIcon(entry.modelData) || entry.modelData.icon
                        onStatusChanged: if (status === Image.Error && !entry.fallback) entry.fallback = true
                        sourceSize: Qt.size(width * Screen.devicePixelRatio, height * Screen.devicePixelRatio)
                        fillMode: Image.PreserveAspectFit
                        smooth: true
                        mipmap: true
                    }
                }

                QsMenuAnchor {
                    id: menu
                    menu: entry.modelData.menu
                    anchor.item: entry
                    anchor.edges: Edges.Bottom
                    anchor.gravity: Edges.Bottom
                    // Shifted down so the menu opens from the bar's bottom edge
                    anchor.rect.y: (Theme.barHeight - entry.height) / 2
                    anchor.rect.width: entry.width
                    anchor.rect.height: entry.height
                    onOpened: ++root.menus
                    onClosed: --root.menus
                }

                MouseArea {
                    onReleased: if (containsMouse) Sfx.tap("click")
                    id: mouse
                    anchors.fill: parent
                    anchors.margins: -6
                    // Entries the folded row does not show stay out of reach, clipped or not
                    enabled: entry.x + entry.width <= root.width
                    acceptedButtons: Qt.LeftButton | Qt.MiddleButton | Qt.RightButton
                    cursorShape: Qt.PointingHandCursor
                    onClicked: event => {
                        const item = entry.modelData;
                        if (event.button === Qt.RightButton || item.onlyMenu && event.button === Qt.LeftButton) {
                            if (item.hasMenu)
                                menu.open();
                        } else if (event.button === Qt.MiddleButton) {
                            item.secondaryActivate();
                        } else {
                            item.activate();
                        }
                    }
                    onWheel: wheel => {
                        const horizontal = wheel.angleDelta.x !== 0;
                        entry.modelData.scroll(horizontal ? wheel.angleDelta.x : wheel.angleDelta.y, horizontal);
                    }
                }
            }
        }
    }
}
