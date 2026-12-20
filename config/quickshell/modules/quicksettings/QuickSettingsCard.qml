import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Wayland
import qs.config
import qs.components
import qs.services
import qs.modules.bar.popouts

// Quick settings card in the middle of the focused screen. Full pages
// (Wi-Fi, Bluetooth, ...) are the bar's popouts, opened inside the same card,
// which morphs to fit them
Scope {
    id: root

    readonly property bool sfxOpen: QuickSettings.open
    onSfxOpenChanged: Sfx.play(sfxOpen ? "open" : "close")

    property ShellScreen screen: Quickshell.screens[0]
    property string page: "quick"
    // Kept while the back row fades out
    property string title: ""

    readonly property var titles: ({ network: "Wi-Fi", bluetooth: "Bluetooth", vpn: "VPN", media: "Music effects", power: "Power" })

    property bool winVisible: false
    property bool keepLoaded: false

    Timer {
        id: qsCool
        interval: 15000
        onTriggered: if (!QuickSettings.open && !root.winVisible) root.keepLoaded = false
    }

    Connections {
        target: QuickSettings
        function onOpenChanged() {
            if (!QuickSettings.open) {
                qsCool.restart();
                return;
            }
            qsCool.stop();
            root.keepLoaded = true;
            root.screen = Quickshell.screens.find(s => s.name === Hyprland.focusedMonitor?.name) ?? Quickshell.screens[0];
            host.show("quick");
        }
    }

    // Stands in for the bar's Popouts, which the borrowed pages talk to
    Item {
        id: host

        // MediaPopout caps its effects list by the panel height
        height: root.screen?.height ?? 0
        property bool pinned: true
        property bool busy: false
        property bool fx: false
        readonly property Item hitbox: winLoader.item?.pageArea ?? null
        readonly property int corner: winLoader.item?.cardRadius ?? (Theme.radius + 6)
        signal detailRequested(string name)

        onDetailRequested: name => show(name)

        function show(name) {
            // Before the page switch, so a page that grabs focus keeps it
            Qt.callLater(() => winLoader.item?.focusKeys());
            pinned = true;
            fx = name === "media";
            root.page = name;
            if (name !== "quick")
                root.title = root.titles[name] ?? "";
        }

        function back() {
            show("quick");
        }

        function close() {
            QuickSettings.open = false;
        }
    }

    LazyLoader {
        id: winLoader
        active: QuickSettings.open || root.winVisible || root.keepLoaded

        PanelWindow {
            id: win

            readonly property alias pageArea: pageArea
            readonly property real cardRadius: card.radius
            function focusKeys() { keys.forceActiveFocus(); }

            screen: root.screen
            visible: QuickSettings.open || card.opacity > 0

            WlrLayershell.namespace: "quicksettings"
            WlrLayershell.layer: WlrLayer.Overlay
            WlrLayershell.keyboardFocus: QuickSettings.open ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None
            exclusionMode: ExclusionMode.Ignore
            anchors {
                top: true
                bottom: true
                left: true
                right: true
            }
            color: "transparent"

            // Next time it opens on the main page without morphing from the last one
            onVisibleChanged: {
                if (visible) {
                    qsCool.stop();
                    root.keepLoaded = true;
                } else {
                    root.page = "quick";
                    qsCool.restart();
                }
                root.winVisible = visible;
            }
            Component.onCompleted: root.winVisible = visible
            Component.onDestruction: root.winVisible = false

        Rectangle {
            anchors.fill: parent
            color: "black"
            opacity: QuickSettings.open ? 0.3 : 0
            Behavior on opacity { NumberAnimation { duration: Theme.anim } }
        }

        MouseArea {
            onReleased: if (containsMouse) Sfx.tap("click")
            anchors.fill: parent
            onClicked: host.close()
        }

        Rectangle {
            id: card

            readonly property bool detail: root.page !== "quick"

            x: Math.round((parent.width - width) / 2)
            y: Math.round((parent.height - height) / 2)
            // One target per page switch, so the morph never restarts midway
            width: pageArea.current.implicitWidth
            height: (detail ? header.height : 0) + pageArea.current.implicitHeight
            radius: Theme.radius + 6
            color: Qt.alpha(Theme.bg, 0.85)
            border.width: 1
            border.color: Qt.alpha(Theme.accent, 0.25)
            clip: true

            opacity: QuickSettings.open ? 1 : 0
            scale: QuickSettings.open ? 1 : 0.94
            Behavior on opacity { NumberAnimation { duration: Theme.anim; easing.type: Easing.OutCubic } }
            Behavior on scale { NumberAnimation { duration: Theme.anim; easing.type: QuickSettings.open ? Easing.OutBack : Easing.InCubic } }
            Behavior on width {
                enabled: win.visible
                NumberAnimation { duration: Theme.animPanel; easing.type: Easing.BezierSpline; easing.bezierCurve: Theme.emphasized }
            }
            Behavior on height {
                enabled: win.visible
                NumberAnimation { duration: Theme.animPanel; easing.type: Easing.BezierSpline; easing.bezierCurve: Theme.emphasized }
            }

            // Swallows clicks so they don't reach the close-on-outside-click area
            MouseArea {
                anchors.fill: parent
                acceptedButtons: Qt.LeftButton | Qt.BackButton
                onClicked: mouse => {
                    if (mouse.button === Qt.BackButton && card.detail)
                        host.back();
                }
            }

            Item {
                id: keys
                focus: true
                Keys.onEscapePressed: card.detail ? host.back() : host.close()
            }

            // Back row, only above a full page
            Item {
                id: header

                width: parent.width
                height: 48
                opacity: card.detail ? 1 : 0
                visible: opacity > 0
                Behavior on opacity { NumberAnimation { duration: Theme.anim } }

                Rectangle {
                    id: backButton

                    x: Theme.pad - 6
                    y: 12
                    width: 32
                    height: 32
                    radius: height / 2
                    color: backMouse.containsMouse ? Qt.tint(Theme.surface, Qt.alpha(Theme.accent, 0.16)) : "transparent"
                    Behavior on color { ColorAnimation { duration: Theme.anim } }

                    Icon {
                        anchors.centerIn: parent
                        text: "arrow_back"
                        font.pixelSize: 20
                        color: backMouse.containsMouse ? Theme.accent : Theme.text
                        Behavior on color { ColorAnimation { duration: Theme.anim } }
                    }

                    MouseArea {
                        id: backMouse
                        onContainsMouseChanged: if (containsMouse) Sfx.play("hover")
                        onReleased: if (containsMouse) Sfx.tap("click")
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: host.back()
                    }
                }

                Label {
                    anchors.left: backButton.right
                    anchors.leftMargin: 8
                    anchors.verticalCenter: backButton.verticalCenter
                    text: root.title
                    font.pixelSize: 15
                    font.weight: Font.DemiBold
                }
            }

            Item {
                id: pageArea

                readonly property Item current: ({ quick: quickPage, network: networkPage, bluetooth: bluetoothPage, vpn: vpnPage, media: mediaPage, power: powerPage })[root.page] ?? quickPage

                // Moves in step with the card, which reads its target height
                y: card.detail ? header.height : 0
                // Follows the card as it morphs, so the pages stay centered
                width: card.width
                height: current.implicitHeight
                Behavior on y {
                    enabled: win.visible
                    NumberAnimation { duration: Theme.animPanel; easing.type: Easing.BezierSpline; easing.bezierCurve: Theme.emphasized }
                }

                Page { id: quickPage; name: "quick"; sourceComponent: QuickSettingsPage { popouts: host; here: quickPage.here } }
                Page { id: networkPage; name: "network"; sourceComponent: NetworkPopout { popouts: host; here: networkPage.here } }
                Page { id: bluetoothPage; name: "bluetooth"; sourceComponent: BluetoothPopout { popouts: host; here: bluetoothPage.here } }
                Page { id: vpnPage; name: "vpn"; sourceComponent: VpnPopout { popouts: host; here: vpnPage.here } }
                Page { id: mediaPage; name: "media"; sourceComponent: MediaPopout { popouts: host; here: mediaPage.here } }
                Page { id: powerPage; name: "power"; sourceComponent: PowerPopout { popouts: host; here: powerPage.here } }
            }
        }
        }
    }

    component Page: Item {
        id: pg
        required property string name
        property alias sourceComponent: pgLoader.sourceComponent
        readonly property bool shown: root.page === name
        readonly property bool here: QuickSettings.open && shown

        implicitWidth: pgLoader.item?.implicitWidth ?? 0
        implicitHeight: pgLoader.item?.implicitHeight ?? 0
        width: implicitWidth
        height: implicitHeight
        anchors.top: parent.top
        anchors.horizontalCenter: parent.horizontalCenter
        opacity: shown ? 1 : 0
        visible: opacity > 0
        enabled: here

        transform: Translate {
            y: shown ? 0 : -12
            Behavior on y { NumberAnimation { duration: Theme.animPanel; easing.type: Easing.BezierSpline; easing.bezierCurve: Theme.emphasizedDecel } }
        }
        Behavior on opacity { NumberAnimation { duration: 300; easing.type: Easing.OutCubic } }

        Loader {
            id: pgLoader
            active: pg.shown || pg.opacity > 0
        }
    }
}
