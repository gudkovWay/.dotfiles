import QtQuick
import QtQuick.Shapes
import qs.config
import qs.services

// One panel that slides out from behind the bar and morphs between pages:
// it glides to the hovered item, resizes to the page and cross-fades content
Item {
    id: root

    property string current: ""
    // Keeps the panel open while the pointer is away, e.g. typing a password
    property bool pinned: false
    // A slider is held, so leaving the panel must not close it mid-drag
    property bool busy: false
    readonly property bool open: current !== ""
    readonly property Item hitbox: panel
    readonly property int flare: 14
    readonly property int corner: Theme.radius + 6
    readonly property int overlap: 6

    property string shownName: ""
    // Page, place and size jump instead of animating
    property bool instant: false
    // Media page shows its music effects section
    property bool fx: false
    property real center: 0
    property real drawnCenter: center
    readonly property Item page: ({ keyboard: keyboardPage, network: networkPage, vpn: vpnPage, bluetooth: bluetoothPage, volume: volumePage, power: powerPage, calendar: calendarPage, battery: batteryPage, media: mediaPage })[shownName] ?? null

    // Item on the other half of the screen than the open panel: the panel must not glide across
    function far(name, item) {
        if (!open || pinned || name === current)
            return false;
        return (item.mapToItem(null, item.width / 2, 0).x < root.width / 2) !== (center < root.width / 2);
    }

    // Opening requested while the panel is still closing on the far side, waits for it to tuck away
    property var queued: null

    function show(name, item) {
        const x = item.mapToItem(null, item.width / 2, 0).x;
        if (!open && reveal > 0 && Math.abs(x - drawnCenter) > 40) {
            queued = { name: name, item: item };
            return;
        }
        queued = null;
        closeTimer.stop();
        if (pinned && name !== current)
            return;
        // Opening anew (or over a closing panel) starts on the new page, with no fade from the old one
        instant = !open;
        center = x;
        shownName = name;
        current = name;
        instant = false;
    }

    function leave() {
        queued = null;
        if (open && !pinned && !busy && !closeTimer.running)
            closeTimer.start();
    }

    function stay() {
        closeTimer.stop();
    }

    function close() {
        queued = null;
        closeTimer.stop();
        pinned = false;
        current = "";
    }

    // Only a move from one open panel to another; opening and closing have their own sounds
    property string shownBefore: ""
    onCurrentChanged: {
        if (current !== "media")
            fx = false;
        if (current !== "" && shownBefore !== "" && !instant)
            Sfx.play("popSwitch", 80);
        shownBefore = current;
    }

    Timer {
        id: closeTimer
        interval: root.current === "media" ? 700 : 280
        onTriggered: root.current = ""
    }

    Behavior on drawnCenter {
        enabled: root.reveal > 0 && !root.instant
        NumberAnimation { duration: Theme.animPanel; easing.type: Easing.BezierSpline; easing.bezierCurve: Theme.emphasized }
    }

    // 0 = tucked behind the bar, 1 = fully out. The panel keeps its real height,
    // so its corners stay round the whole way
    property real reveal: 0
    onRevealChanged: {
        Sfx.popMoving = reveal > 0 && reveal < 1;
        if (reveal === 0 && queued) {
            const q = queued;
            queued = null;
            show(q.name, q.item);
        }
    }

    // Started by hand: a Behavior would start before its easing binding sees the new open,
    // running the opening with the closing curve and back.
    // On fresh open from reveal===0, defer 1 tick so popoutsWin maps before frame 1 of the slide.
    function startReveal(opening) {
        revealAnim.stop();
        revealAnim.to = opening ? 1 : 0;
        revealAnim.duration = (opening ? 240 + 0.45 * panel.height : 230 + 0.4 * panel.height) * Theme.speed;
        revealAnim.easing.bezierCurve = opening ? Theme.emphasizedDecel : Theme.emphasizedAccel;
        revealAnim.start();
    }

    onOpenChanged: {
        Sfx.play(open ? "popOpen" : "popClose");
        if (open && reveal === 0)
            Qt.callLater(() => { if (root.open) root.startReveal(true); });
        else
            startReveal(open);
    }

    NumberAnimation {
        id: revealAnim
        target: root
        property: "reveal"
        easing.type: Easing.BezierSpline
    }

    // Everything drawn; the in-place styles fade and scale it from under the hovered item
    Item {
        id: stage

        anchors.fill: parent
        visible: root.reveal > 0
        opacity: Theme.revealOpacity(root.reveal)
        transform: Scale {
            origin.x: panel.x + panel.width / 2
            origin.y: 0
            xScale: Theme.revealScale(root.reveal)
            yScale: xScale
        }

        Shape {
            anchors.fill: parent
            preferredRendererType: Shape.CurveRenderer

            // Panel body at its real position; popoutsWin starts at Theme.barHeight so y<0 clips cleanly at the bar edge
            ShapePath {
                fillColor: Theme.bg
                strokeWidth: -1

                PathRectangle {
                    x: panel.x
                    y: Math.min(panel.y, 0) - root.overlap
                    width: panel.width
                    height: panel.y + panel.height - y
                    bottomLeftRadius: root.corner
                    bottomRightRadius: root.corner
                }
            }

            // Concave flares where the panel meets the bar edge. They only grow along
            // the straight part of the side that is already out, so they never kink
            ShapePath {
                id: flares

                readonly property real top: 0
                readonly property real x0: panel.x
                readonly property real x1: panel.x + panel.width
                readonly property real r: Math.max(0, Math.min(root.flare, panel.y + panel.height - root.corner - top))

                fillColor: Theme.bg
                strokeWidth: -1

                startX: flares.x0 - flares.r
                startY: flares.top - root.overlap
                PathLine { x: flares.x0 - flares.r; y: flares.top }
                PathArc { x: flares.x0; y: flares.top + flares.r; radiusX: flares.r; radiusY: flares.r; direction: PathArc.Clockwise }
                PathLine { x: flares.x0; y: flares.top - root.overlap }
                PathMove { x: flares.x1; y: flares.top - root.overlap }
                PathLine { x: flares.x1; y: flares.top + flares.r }
                PathArc { x: flares.x1 + flares.r; y: flares.top; radiusX: flares.r; radiusY: flares.r; direction: PathArc.Clockwise }
                PathLine { x: flares.x1 + flares.r; y: flares.top - root.overlap }
            }
        }

        Item {
            id: panel

            y: -(1 - (Theme.motionStyle === "slide" ? root.reveal : 1)) * height
            width: root.page?.implicitWidth ?? 0
            height: root.page?.implicitHeight ?? 0
            x: Math.round(Math.max(root.flare + 6, Math.min(root.width - width - root.flare - 6, root.drawnCenter - width / 2)))
            clip: true

            // A click inside a hover-opened panel pins it, which hands it the keyboard.
            // Passive, so the controls under the pointer still get the press
            PointHandler {
                acceptedButtons: Qt.AllButtons
                onActiveChanged: if (active && root.open) root.pinned = true
            }

            Behavior on width {
                enabled: root.reveal > 0 && !root.instant
                NumberAnimation { duration: Theme.animPanel; easing.type: Easing.BezierSpline; easing.bezierCurve: Theme.emphasized }
            }
            Behavior on height {
                enabled: root.reveal > 0 && !root.instant
                NumberAnimation { duration: Theme.animPanel; easing.type: Easing.BezierSpline; easing.bezierCurve: Theme.emphasized }
            }

            Item {
                id: pages
                anchors.fill: parent

                // Loaded by URL on demand so none of the 9 heavy popout QML units (nor QtQuick.Controls)
                // are compiled or kept in RAM until first hover.
                Page { id: keyboardPage; name: "keyboard"; url: "KeyboardPopout.qml" }
                Page { id: networkPage; name: "network"; url: "NetworkPopout.qml" }
                Page { id: vpnPage; name: "vpn"; url: "VpnPopout.qml" }
                Page { id: bluetoothPage; name: "bluetooth"; url: "BluetoothPopout.qml" }
                Page { id: volumePage; name: "volume"; url: "VolumePopout.qml" }
                Page { id: batteryPage; name: "battery"; url: "BatteryPopout.qml" }
                Page { id: calendarPage; name: "calendar"; url: "CalendarPopout.qml" }
                Page { id: powerPage; name: "power"; url: "PowerPopout.qml" }
                Page { id: mediaPage; name: "media"; url: "MediaPopout.qml" }
            }
        }

    }

    component Page: Item {
        id: pg
        required property string name
        required property string url
        readonly property bool here: root.open && root.shownName === name
        readonly property bool live: (root.open || root.reveal > 0) && (root.shownName === name || pg.opacity > 0) || cool.running

        onHereChanged: {
            if (!here && pageLoader.active)
                cool.restart();
            else if (here)
                cool.stop();
        }

        Timer {
            id: cool
            interval: 20000
        }

        implicitWidth: pageLoader.item?.implicitWidth ?? 0
        implicitHeight: pageLoader.item?.implicitHeight ?? 0
        width: implicitWidth
        height: implicitHeight
        // Pinned to the top, so it rides along with the panel
        anchors.top: parent.top
        anchors.horizontalCenter: parent.horizontalCenter
        opacity: root.shownName === name ? 1 : 0
        visible: opacity > 0
        enabled: here

        transform: Translate {
            y: here ? 0 : -12
            Behavior on y { enabled: !root.instant; NumberAnimation { duration: Theme.animPanel; easing.type: Easing.BezierSpline; easing.bezierCurve: Theme.emphasizedDecel } }
        }
        Behavior on opacity { enabled: !root.instant; NumberAnimation { duration: 300 * Theme.speed; easing.type: Easing.OutCubic } }

        Loader {
            id: pageLoader
            onLoaded: {
                if (!item) return;
                item.here = Qt.binding(() => pg.here);
            }
        }
        onLiveChanged: {
            if (live) {
                if (pageLoader.status === Loader.Null)
                    pageLoader.setSource(Qt.resolvedUrl(pg.url), { popouts: root });
            } else {
                pageLoader.setSource("");
            }
        }
        Component.onCompleted: {
            if (live)
                pageLoader.setSource(Qt.resolvedUrl(pg.url), { popouts: root });
        }
    }
}
