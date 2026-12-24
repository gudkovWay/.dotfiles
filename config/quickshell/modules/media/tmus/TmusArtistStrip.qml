import QtQuick
import Quickshell.Widgets
import qs.config
import qs.components
import qs.services

Item {
    id: root

    property var artists: [] // [{ provider, id, name, art_url, subtitle }] or [{ artist: ArtistSummary, reason }]
    property string headerTitle: "ARTISTS"
    property bool focusedZone: false
    property int cursor: 0
    property bool compact: false
    property bool reducedMotion: false
    property bool keyboardLocked: false

    signal artistActivated(var artist, int index)
    signal cursorHovered(Item item, real x, real y, int index)

    readonly property bool hasArtists: artists && artists.length > 0
    readonly property int cardWidth: compact ? 164 : 206
    readonly property bool railOverflow: rail.contentWidth > rail.width + 2

    property bool _hoverUpdating: false
    property real _pendingScrollX: -1
    property real _scrollTargetX: 0
    property string _lastFirstArtistKey: ""

    function _firstArtistKey(list) {
        if (!list || list.length === 0)
            return "";
        const raw = list[0] ?? ({});
        const a = raw.artist ? raw.artist : raw;
        return Tmus.keyOf(a?.id) || String(a?.id ?? "") || String(a?.name ?? "");
    }

    function resetScroll() {
        railScrollAnim.stop();
        _pendingScrollX = -1;
        rail.contentX = rail.originX;
        _scrollTargetX = rail.originX;
    }

    function cleanSubtitle(raw, provTag) {
        let s = String(raw ?? "").trim();
        // Strip redundant "Artist • " / "Artist · " prefix inside an already-labeled Artists strip
        s = s.replace(/^Artist\s*[•·\-]\s*/i, "").trim();
        if (s.length > 0)
            return s;
        return provTag.length > 0 ? (provTag + " Artist") : "Artist";
    }

    function currentScrollX() {
        if (_pendingScrollX >= 0)
            return _pendingScrollX;
        if (rail.count <= 0 || rail.contentWidth <= 0)
            return -1;
        if (railScrollAnim.running)
            return Math.max(0, _scrollTargetX - rail.originX);
        return Math.max(0, rail.contentX - rail.originX);
    }

    function applyPendingScrollX() {
        if (_pendingScrollX < 0)
            return;
        if (!rail.visible || rail.count <= 0 || rail.width <= 0 || rail.contentWidth <= 0)
            return;
        const estW = Math.max(0, rail.count * (cardWidth + rail.spacing) - rail.spacing);
        const neededW = Math.max(0, Math.min(estW, _pendingScrollX + rail.width) - 4);
        if (_pendingScrollX > 0 && rail.contentWidth < neededW)
            return;
        const maxX = Math.max(0, rail.contentWidth - rail.width);
        railScrollAnim.stop();
        rail.contentX = rail.originX + Math.max(0, Math.min(_pendingScrollX, maxX));
        _scrollTargetX = rail.contentX;
        _pendingScrollX = -1;
    }

    function restoreScrollX(x) {
        if (typeof x !== "number" || isNaN(x))
            return;
        _pendingScrollX = Math.max(0, x);
        applyPendingScrollX();
        Qt.callLater(applyPendingScrollX);
    }

    function scrollRailTo(targetContentX) {
        _pendingScrollX = -1;
        const maxX = Math.max(0, rail.contentWidth - rail.width);
        const clamped = Math.max(rail.originX, Math.min(rail.originX + maxX, targetContentX));
        _scrollTargetX = clamped;
        if (root.reducedMotion || Math.abs(clamped - rail.contentX) < 1) {
            railScrollAnim.stop();
            rail.contentX = clamped;
            return;
        }
        railScrollAnim.stop();
        railScrollAnim.to = clamped;
        railScrollAnim.start();
    }

    function scrollRailBy(deltaPx) {
        if (!railOverflow)
            return;
        _pendingScrollX = -1;
        const base = railScrollAnim.running ? _scrollTargetX : rail.contentX;
        scrollRailTo(base + deltaPx);
    }

    function ensureCardVisible(idx) {
        if (idx < 0 || idx >= rail.count || rail.width <= 0)
            return;
        const step = cardWidth + rail.spacing;
        const itemLeft = rail.originX + idx * step;
        const itemRight = itemLeft + cardWidth;
        const pad = 28;
        const viewLeft = rail.contentX;
        const viewRight = viewLeft + rail.width;
        if (itemLeft < viewLeft + pad)
            scrollRailTo(idx === 0 ? rail.originX : itemLeft - pad);
        else if (itemRight > viewRight - pad)
            scrollRailTo(itemRight - rail.width + (idx === rail.count - 1 ? 0 : pad));
    }

    implicitHeight: hasArtists ? col.implicitHeight : 0
    visible: hasArtists

    onArtistsChanged: {
        const fk = _firstArtistKey(artists);
        if (fk !== _lastFirstArtistKey) {
            const hadPrev = _lastFirstArtistKey.length > 0;
            _lastFirstArtistKey = fk;
            if (hadPrev && _pendingScrollX < 0) {
                railScrollAnim.stop();
                rail.contentX = rail.originX;
                _scrollTargetX = rail.originX;
            }
        }
    }
    onCursorChanged: {
        if (!_hoverUpdating && focusedZone && cursor >= 0 && cursor < rail.count)
            ensureCardVisible(cursor);
    }
    onFocusedZoneChanged: {
        if (!_hoverUpdating && focusedZone && cursor >= 0 && cursor < rail.count)
            ensureCardVisible(cursor);
    }

    NumberAnimation {
        id: railScrollAnim
        target: rail
        property: "contentX"
        duration: 180
        easing.type: Easing.OutCubic
    }

    Column {
        id: col

        width: parent.width
        spacing: 6

        // Quiet uppercase tracked section header + subtle < / > scroll controls
        Item {
            width: parent.width
            height: 18

            Row {
                anchors.left: parent.left
                anchors.right: railNavControls.visible ? railNavControls.left : parent.right
                anchors.rightMargin: railNavControls.visible ? 8 : 0
                anchors.verticalCenter: parent.verticalCenter
                spacing: 8
                clip: true

                Label {
                    anchors.verticalCenter: parent.verticalCenter
                    text: root.headerTitle + " · " + (root.artists ? root.artists.length : 0)
                    font.pixelSize: 10
                    font.weight: Font.DemiBold
                    font.letterSpacing: 0.9
                    color: root.focusedZone ? Theme.accent : Qt.alpha(Theme.subtext, 0.85)
                    Behavior on color {
                        enabled: !root.reducedMotion
                        ColorAnimation { duration: 140 }
                    }
                }

                Label {
                    anchors.verticalCenter: parent.verticalCenter
                    visible: root.focusedZone && !root.compact
                    text: "h/l · ←/→ select · Enter / Ctrl+L profile"
                    font.pixelSize: 10
                    font.weight: Font.Normal
                    color: Qt.alpha(Theme.subtext, 0.72)
                    elide: Text.ElideRight
                }
            }

            Row {
                id: railNavControls

                visible: root.railOverflow
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                spacing: 4

                Rectangle {
                    readonly property bool canScroll: !rail.atXBeginning

                    width: 20
                    height: 18
                    radius: 5
                    color: Qt.alpha(Theme.text, canScroll && prevMouse.containsMouse ? 0.14 : 0.05)
                    border.width: 1
                    border.color: Qt.alpha(Theme.text, canScroll && prevMouse.containsMouse ? 0.16 : 0.07)
                    opacity: canScroll ? 1 : 0.35

                    Icon {
                        anchors.centerIn: parent
                        text: "chevron_left"
                        font.pixelSize: 14
                        color: prevMouse.containsMouse && parent.canScroll ? Theme.text : Theme.subtext
                    }

                    MouseArea {
                        id: prevMouse
                        anchors.fill: parent
                        enabled: parent.canScroll
                        hoverEnabled: true
                        cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                        onClicked: {
                            Sfx.tap("click");
                            root.scrollRailBy(-Math.max(root.cardWidth + 8, Math.floor(rail.width * 0.65)));
                        }
                    }
                }

                Rectangle {
                    readonly property bool canScroll: !rail.atXEnd

                    width: 20
                    height: 18
                    radius: 5
                    color: Qt.alpha(Theme.text, canScroll && nextMouse.containsMouse ? 0.14 : 0.05)
                    border.width: 1
                    border.color: Qt.alpha(Theme.text, canScroll && nextMouse.containsMouse ? 0.16 : 0.07)
                    opacity: canScroll ? 1 : 0.35

                    Icon {
                        anchors.centerIn: parent
                        text: "chevron_right"
                        font.pixelSize: 14
                        color: nextMouse.containsMouse && parent.canScroll ? Theme.text : Theme.subtext
                    }

                    MouseArea {
                        id: nextMouse
                        anchors.fill: parent
                        enabled: parent.canScroll
                        hoverEnabled: true
                        cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                        onClicked: {
                            Sfx.tap("click");
                            root.scrollRailBy(Math.max(root.cardWidth + 8, Math.floor(rail.width * 0.65)));
                        }
                    }
                }
            }
        }

        // Horizontal artist chip rail with smooth wheel scroll + left/right gradient edge fades
        Item {
            id: railWrap

            width: parent.width
            height: root.compact ? 54 : 60

            WheelHandler {
                target: null
                acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
                onWheel: event => {
                    if (!root.railOverflow) {
                        event.accepted = false;
                        return;
                    }
                    const dx = event.angleDelta.x;
                    const dy = event.angleDelta.y;
                    const primary = Math.abs(dx) > Math.abs(dy) ? -dx : -dy;
                    if (primary === 0) {
                        event.accepted = false;
                        return;
                    }
                    root.scrollRailBy(primary * 0.85);
                    event.accepted = true;
                }
            }

            ListView {
                id: rail

                anchors.fill: parent
                orientation: ListView.Horizontal
                spacing: 8
                clip: true
                cacheBuffer: 420
                boundsBehavior: Flickable.StopAtBounds
                model: root.artists ? root.artists.length : 0

                onVisibleChanged: if (visible) root.applyPendingScrollX()
                onWidthChanged: root.applyPendingScrollX()
                onContentWidthChanged: root.applyPendingScrollX()
                onCountChanged: root.applyPendingScrollX()
                onMovementStarted: {
                    railScrollAnim.stop();
                    root._pendingScrollX = -1;
                }

                delegate: Item {
                    id: card

                    required property int index
                    readonly property var rawItem: root.artists[index] ?? ({})
                    readonly property var artist: rawItem.artist ? rawItem.artist : rawItem
                    readonly property string reason: rawItem.reason ?? ""
                    readonly property bool selected: root.focusedZone && index === root.cursor
                    readonly property string artUrl: artist.art_url ?? artist.avatar_url ?? ""
                    readonly property string prov: artist.provider ?? artist.id?.provider ?? ""
                    readonly property string provTag: prov === "ytmusic" ? "YTM" : prov === "soundcloud" ? "SC" : ""
                    readonly property color provColor: prov === "ytmusic"
                        ? (Theme.light ? "#c92a2a" : "#ff5c5c")
                        : prov === "soundcloud"
                            ? (Theme.light ? "#c2410c" : "#ff8533")
                            : Theme.subtext

                    width: root.cardWidth
                    height: rail.height

                    Component.onCompleted: if (artUrl) Art.fetch(artUrl)
                    onArtUrlChanged: if (artUrl) Art.fetch(artUrl)

                    Rectangle {
                        anchors.fill: parent
                        radius: 12
                        color: card.selected
                            ? Qt.alpha(Theme.accent, 0.16)
                            : Qt.alpha(Theme.surface, cardMouse.containsMouse ? 0.95 : 0.82)
                        border.width: card.selected ? 1.5 : 1
                        border.color: card.selected
                            ? Theme.accent
                            : Qt.alpha(Theme.text, cardMouse.containsMouse ? 0.16 : 0.08)
                        scale: cardMouse.pressed && !root.reducedMotion ? 0.98 : 1
                        Behavior on scale {
                            enabled: !root.reducedMotion
                            NumberAnimation { duration: 90; easing.type: Easing.OutCubic }
                        }
                        Behavior on color {
                            enabled: !root.reducedMotion
                            ColorAnimation { duration: 140 }
                        }
                        Behavior on border.color {
                            enabled: !root.reducedMotion
                            ColorAnimation { duration: 140 }
                        }

                        // Circular avatar (distinguishes artists from square tracks/albums)
                        ClippingRectangle {
                            id: avatar

                            readonly property int avSize: root.compact ? 34 : 38

                            x: 10
                            anchors.verticalCenter: parent.verticalCenter
                            width: avSize
                            height: avSize
                            radius: avSize / 2
                            color: Qt.alpha(Theme.text, 0.07)

                            Icon {
                                anchors.centerIn: parent
                                visible: avImg.status !== Image.Ready
                                text: "person"
                                font.pixelSize: 18
                                color: Qt.alpha(Theme.subtext, 0.65)
                            }

                            Image {
                                id: avImg
                                anchors.fill: parent
                                source: Art.local(card.artUrl)
                                sourceSize.width: 96
                                sourceSize.height: 96
                                fillMode: Image.PreserveAspectCrop
                                opacity: status === Image.Ready ? 1 : 0
                                Behavior on opacity {
                                    enabled: !root.reducedMotion
                                    NumberAnimation { duration: 160 }
                                }
                            }

                            Rectangle {
                                anchors.fill: parent
                                radius: avatar.radius
                                color: "transparent"
                                border.width: 1
                                border.color: card.selected ? Qt.alpha(Theme.accent, 0.55) : Qt.alpha(Theme.text, 0.14)
                            }
                        }

                        Column {
                            anchors.left: avatar.right
                            anchors.leftMargin: 9
                            anchors.right: parent.right
                            anchors.rightMargin: 10
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: 2

                            Label {
                                width: parent.width
                                text: card.artist.name ?? ""
                                font.pixelSize: root.compact ? 12 : 13
                                font.weight: Font.DemiBold
                                color: card.selected ? Theme.accent : Theme.text
                                elide: Text.ElideRight
                            }

                            Row {
                                width: parent.width
                                spacing: 5

                                Rectangle {
                                    visible: card.provTag.length > 0
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: 6
                                    height: 6
                                    radius: 3
                                    color: card.provColor
                                }

                                Label {
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: Math.max(0, parent.width - (card.provTag.length > 0 ? 11 : 0))
                                    text: card.reason.length > 0
                                        ? card.reason
                                        : root.cleanSubtitle(card.artist.subtitle, card.provTag)
                                    font.pixelSize: 11
                                    font.weight: Font.Normal
                                    color: Theme.subtext
                                    elide: Text.ElideRight
                                }
                            }
                        }
                    }

                    MouseArea {
                        id: cardMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onPositionChanged: mouse => {
                            if (root.keyboardLocked)
                                return;
                            try {
                                root._hoverUpdating = true;
                                root.cursorHovered(cardMouse, mouse.x, mouse.y, card.index);
                            } finally {
                                root._hoverUpdating = false;
                            }
                        }
                        onClicked: {
                            Sfx.tap("click");
                            root.artistActivated(card.artist, card.index);
                        }
                    }
                }
            }

            // Left edge fade when scrolled right
            Rectangle {
                z: 2
                anchors.left: parent.left
                anchors.top: parent.top
                anchors.bottom: parent.bottom
                width: 30
                visible: root.railOverflow
                opacity: rail.atXBeginning ? 0 : 1
                Behavior on opacity {
                    enabled: !root.reducedMotion
                    NumberAnimation { duration: 140 }
                }
                gradient: Gradient {
                    orientation: Gradient.Horizontal
                    GradientStop { position: 0.0; color: Qt.alpha(Theme.bg, 0.90) }
                    GradientStop { position: 1.0; color: Qt.alpha(Theme.bg, 0.0) }
                }
            }

            // Right edge fade dissolving the peeking card cleanly
            Rectangle {
                z: 2
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.bottom: parent.bottom
                width: 38
                visible: root.railOverflow
                opacity: rail.atXEnd ? 0 : 1
                Behavior on opacity {
                    enabled: !root.reducedMotion
                    NumberAnimation { duration: 140 }
                }
                gradient: Gradient {
                    orientation: Gradient.Horizontal
                    GradientStop { position: 0.0; color: Qt.alpha(Theme.bg, 0.0) }
                    GradientStop { position: 1.0; color: Qt.alpha(Theme.bg, 0.92) }
                }
            }
        }
    }
}
