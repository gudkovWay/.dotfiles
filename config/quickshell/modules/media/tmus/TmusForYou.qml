import QtQuick
import QtQuick.Controls as QQC
import Quickshell.Widgets
import qs.config
import qs.components
import qs.services

// New "For You" Root Tab:
// Sub-tab 0: Taste Mix (Personal Mix | Discover Unheard + Artists For You)
// Sub-tab 1: YTM Home (Quick Picks + Horizontal Shelves from `tmus home`)
// Sub-tab 2: Vault · Gems (Already-cached offline tracks ready for 0ms play)
Item {
    id: root

    property var feed: null // RecommendFeed from Tmus.recommendFeed
    property bool recommendLoading: false
    property string recommendError: ""
    property var homeShelves: [] // CatalogShelf[] from Tmus.homeShelves
    property bool homeLoading: false
    property bool homeMoreLoading: false
    property bool homeHasMore: false
    property string homeError: ""

    property int subTab: 0 // 0 = Taste Mix, 1 = YTM Home, 2 = Vault · Gems
    property bool discoverMode: false // false = personal_mix, true = discover_unheard
    property string focusZone: "tracks" // "artists" | "tracks" (used on Taste Mix)
    property int artistCursor: 0
    property int cursor: 0
    property bool compact: false
    property bool reducedMotion: false
    property string playingTrackId: ""
    property bool isPlayingAudio: false
    property int ratingsVersion: 0
    property real listHeight: 330

    signal subTabSelected(int tab)
    signal refreshRecommendRequested()
    signal refreshHomeRequested()
    signal loadMoreHomeRequested()
    signal artistActivated(var artist)
    signal artistCursorHovered(int idx)
    signal trackActivated(var listTracks, int index)
    signal trackArtist(var track)
    signal trackArtistRef(var track, var refObj)
    signal trackQueueNext(var track)
    signal trackRadio(var track)
    signal trackLike(var track)
    signal trackContextMenu(var track, int index, real gx, real gy)
    signal shelfItemActivated(var item)
    signal vaultPlayAll(bool shuffle)
    signal rowHovered(Item item, real x, real y, int index)

    readonly property var summary: feed?.summary ?? null
    readonly property var artistsForYou: feed?.artists_for_you ?? []
    readonly property var tasteItems: discoverMode ? (feed?.discover_unheard ?? []) : (feed?.personal_mix ?? [])
    readonly property var vaultItems: feed?.forgotten_gems ?? []

    // Extract Quick Picks tracks (first shelf with tracks) & remaining shelves from YTM Home
    readonly property var homeQuickTracks: {
        const shelves = homeShelves ?? [];
        for (let i = 0; i < shelves.length; ++i) {
            const items = shelves[i]?.items ?? [];
            const tracks = items.filter(it => it && (it.kind === "track" || it.track));
            if (tracks.length > 0)
                return tracks;
        }
        return [];
    }

    readonly property var homeCardShelves: {
        const shelves = homeShelves ?? [];
        let skippedTrackShelf = false;
        const out = [];
        for (let i = 0; i < shelves.length; ++i) {
            const items = shelves[i]?.items ?? [];
            if (!items.length) continue;
            const hasTracks = items.some(it => it && (it.kind === "track" || it.track));
            if (hasTracks && !skippedTrackShelf) {
                skippedTrackShelf = true;
                continue;
            }
            out.push(shelves[i]);
        }
        return out;
    }

    readonly property string summaryLine: {
        if (!summary) return "";
        const parts = [];
        if (summary.cached_count > 0) parts.push(summary.cached_count + " cached");
        if (summary.liked_count > 0) parts.push(summary.liked_count + " liked");
        if (summary.top_artists && summary.top_artists.length > 0)
            parts.push("Top: " + summary.top_artists.slice(0, 3).join(", "));
        return parts.join(" · ");
    }

    function activeTrackList() {
        if (subTab === 0) return tasteItems.map(x => x.track || x);
        if (subTab === 1) return homeQuickTracks;
        if (subTab === 2) return vaultItems.map(x => x.track || x);
        return [];
    }

    function activeTrackCount() {
        if (subTab === 0) return tasteItems.length;
        if (subTab === 1) return homeQuickTracks.length;
        if (subTab === 2) return vaultItems.length;
        return 0;
    }

    function currentTrackAt(idx) {
        const list = activeTrackList();
        return list[idx] ?? null;
    }

    function cursorVisualY() {
        const view = subTab === 0 ? tasteList : subTab === 2 ? vaultList : homeQuickList;
        const it = view ? view.itemAtIndex(cursor) : null;
        return it ? it.mapToItem(root, 0, it.height).y : 160;
    }

    function positionAtCursor() {
        if (subTab === 0 && focusZone === "tracks" && cursor >= 0 && cursor < tasteList.count)
            tasteList.positionViewAtIndex(cursor, ListView.Contain);
        else if (subTab === 1 && cursor >= 0 && cursor < homeQuickList.count)
            homeQuickList.positionViewAtIndex(cursor, ListView.Contain);
        else if (subTab === 2 && cursor >= 0 && cursor < vaultList.count)
            vaultList.positionViewAtIndex(cursor, ListView.Contain);
    }

    implicitHeight: col.implicitHeight

    Column {
        id: col

        width: parent.width
        spacing: root.compact ? 6 : 8

        // Segmented Sub-Tabs: Taste Mix | YTM Home | Vault · Gems
        Rectangle {
            id: fyTabs

            readonly property var tabs: [
                { label: root.compact ? "Taste" : "Taste Mix", icon: "auto_awesome" },
                { label: root.compact ? "Home" : "YTM Home", icon: "explore" },
                { label: root.compact ? "Vault" : "Vault · Gems", icon: "inventory_2" }
            ]

            width: parent.width
            height: 32
            radius: 10
            color: Qt.alpha(Theme.text, 0.05)
            border.width: 1
            border.color: Qt.alpha(Theme.text, 0.07)

            Rectangle {
                readonly property real segW: (fyTabs.width - 6) / 3
                x: 3 + root.subTab * segW
                y: 3
                width: segW
                height: fyTabs.height - 6
                radius: 7
                color: Qt.alpha(Theme.surface, 0.96)
                border.width: 1
                border.color: Qt.alpha(Theme.accent, 0.34)
                Behavior on x {
                    enabled: !root.reducedMotion
                    NumberAnimation {
                        duration: 180
                        easing.type: Easing.BezierSpline
                        easing.bezierCurve: Theme.standard
                    }
                }
            }

            Row {
                anchors.fill: parent
                anchors.margins: 3

                Repeater {
                    model: fyTabs.tabs

                    Item {
                        required property var modelData
                        required property int index
                        readonly property bool active: index === root.subTab

                        width: (fyTabs.width - 6) / 3
                        height: parent.height

                        Row {
                            anchors.centerIn: parent
                            spacing: 5

                            Icon {
                                anchors.verticalCenter: parent.verticalCenter
                                text: modelData.icon
                                font.pixelSize: 14
                                fill: active ? 1 : 0
                                color: active ? Theme.accent : Theme.subtext
                            }

                            Label {
                                anchors.verticalCenter: parent.verticalCenter
                                text: modelData.label
                                font.pixelSize: root.compact ? 11 : 12
                                font.weight: active ? Font.DemiBold : Font.Medium
                                color: active ? Theme.text : (fyTabMouse.containsMouse ? Theme.text : Theme.subtext)
                            }
                        }

                        MouseArea {
                            id: fyTabMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                Sfx.tap("click");
                                root.subTabSelected(index);
                            }
                        }
                    }
                }
            }
        }

        // SUB-TAB 0: Taste Mix (Insight bar + Artists For You strip + Personal Mix / Discover list)
        Column {
            visible: root.subTab === 0
            width: parent.width
            spacing: 8

            // Insight + Mix/Discover + Refresh bar
            Rectangle {
                width: parent.width
                height: 30
                radius: 8
                color: Qt.alpha(Theme.surface, 0.72)
                border.width: 1
                border.color: Qt.alpha(Theme.text, 0.07)

                Label {
                    anchors.left: parent.left
                    anchors.leftMargin: 10
                    anchors.right: mixRight.left
                    anchors.rightMargin: 8
                    anchors.verticalCenter: parent.verticalCenter
                    text: root.summaryLine.length > 0 ? root.summaryLine : "Building your hybrid YTM + SC taste profile…"
                    font.pixelSize: 11
                    font.weight: Font.Normal
                    color: Theme.subtext
                    elide: Text.ElideRight
                }

                Row {
                    id: mixRight
                    anchors.right: parent.right
                    anchors.rightMargin: 4
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 4

                    // Personal Mix | Discover toggle
                    Rectangle {
                        height: 22
                        width: mixToggleRow.implicitWidth + 4
                        radius: 6
                        color: Qt.alpha(Theme.bg, 0.65)
                        anchors.verticalCenter: parent.verticalCenter

                        Row {
                            id: mixToggleRow
                            x: 2
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: 2

                            Repeater {
                                model: [
                                    { disc: false, label: "Mix" },
                                    { disc: true, label: "Discover" }
                                ]

                                Rectangle {
                                    required property var modelData
                                    readonly property bool active: root.discoverMode === modelData.disc

                                    height: 18
                                    width: mdLbl.implicitWidth + 10
                                    radius: 5
                                    color: active ? Qt.alpha(Theme.accent, 0.22) : "transparent"

                                    Label {
                                        id: mdLbl
                                        anchors.centerIn: parent
                                        text: modelData.label
                                        font.pixelSize: 10
                                        font.weight: active ? Font.DemiBold : Font.Medium
                                        color: active ? Theme.accent : Theme.subtext
                                    }

                                    MouseArea {
                                        anchors.fill: parent
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: {
                                            Sfx.tap("click");
                                            root.discoverMode = modelData.disc;
                                        }
                                    }
                                }
                            }
                        }
                    }

                    // Refresh taste feed
                    Rectangle {
                        width: 22
                        height: 22
                        radius: 6
                        anchors.verticalCenter: parent.verticalCenter
                        color: Qt.alpha(Theme.text, refMouse.containsMouse ? 0.14 : 0.05)

                        Icon {
                            anchors.centerIn: parent
                            text: "refresh"
                            font.pixelSize: 14
                            color: refMouse.containsMouse ? Theme.accent : Theme.subtext
                        }

                        MouseArea {
                            id: refMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                Sfx.tap("click");
                                root.refreshRecommendRequested();
                            }
                        }
                    }
                }
            }

            // Artists For You horizontal strip
            TmusArtistStrip {
                id: fyArtistStrip
                visible: root.artistsForYou.length > 0
                width: parent.width
                headerTitle: "ARTISTS FOR YOU"
                artists: root.artistsForYou
                focusedZone: root.subTab === 0 && root.focusZone === "artists"
                cursor: root.artistCursor
                compact: root.compact
                reducedMotion: root.reducedMotion

                onCursorHovered: idx => root.artistCursorHovered(idx)
                onArtistActivated: art => root.artistActivated(art)
            }

            // Taste Tracks List
            Item {
                width: parent.width
                height: Math.max(150, root.listHeight - (fyArtistStrip.visible ? fyArtistStrip.implicitHeight + 48 : 40))

                TmusSkeleton {
                    visible: root.recommendLoading && root.tasteItems.length === 0
                    width: parent.width
                    mode: "tracks"
                    rowCount: 4
                    compact: root.compact
                    reducedMotion: root.reducedMotion
                }

                Label {
                    anchors.centerIn: parent
                    visible: !root.recommendLoading && root.tasteItems.length === 0
                    text: root.recommendError.length > 0 ? root.recommendError : "Play or like a few tracks to build your Taste Mix"
                    font.pixelSize: 13
                    color: root.recommendError.length > 0 ? Theme.urgent : Theme.subtext
                }

                ListView {
                    id: tasteList

                    anchors.fill: parent
                    anchors.rightMargin: 8
                    visible: root.tasteItems.length > 0
                    clip: true
                    spacing: 2
                    boundsBehavior: Flickable.StopAtBounds
                    model: root.tasteItems.length

                    QQC.ScrollBar.vertical: QQC.ScrollBar {
                        id: tasteBar
                        parent: tasteList.parent
                        z: 2
                        x: tasteList.parent.width - width
                        y: 4
                        height: tasteList.height - 8
                        width: 6
                        policy: tasteList.contentHeight > tasteList.height ? QQC.ScrollBar.AlwaysOn : QQC.ScrollBar.AlwaysOff
                        opacity: hovered || pressed || tasteList.moving ? 0.72 : 0
                        Behavior on opacity { NumberAnimation { duration: 150 } }
                        background: null
                        contentItem: Rectangle {
                            implicitWidth: 4
                            radius: 2
                            color: tasteBar.pressed ? Theme.accent : Qt.alpha(Theme.subtext, tasteBar.hovered ? 0.75 : 0.48)
                        }
                    }

                    delegate: TmusTrackRow {
                        required property int index
                        readonly property var rec: root.tasteItems[index] ?? ({})
                        readonly property var tr: rec.track ? rec.track : rec
                        readonly property string tKey: Tmus.keyOf(tr?.id)

                        width: tasteList.width
                        rowHeight: root.compact ? 46 : 52
                        numberWidth: 26
                        entry: tr
                        rowIndex: index
                        selected: root.subTab === 0 && root.focusZone === "tracks" && index === root.cursor
                        playing: root.playingTrackId.length > 0 && tKey === root.playingTrackId
                        isPlayingAudio: root.isPlayingAudio
                        compact: root.compact
                        reducedMotion: root.reducedMotion
                        rateable: true
                        showProviderBadge: true
                        showArtistAction: true
                        reasonTag: rec.reason ?? ""
                        rating: { void root.ratingsVersion; return Tmus.ratingOf(tr?.id); }

                        onHovered: (item, x, y) => root.rowHovered(item, x, y, index)
                        onActivated: root.trackActivated(root.activeTrackList(), index)
                        onArtistClicked: root.trackArtist(tr)
                        onArtistRefClicked: refObj => root.trackArtistRef(tr, refObj)
                        onQueueNextClicked: root.trackQueueNext(tr)
                        onRadioClicked: root.trackRadio(tr)
                        onLikeClicked: root.trackLike(tr)
                        onContextMenuRequested: (lx, ly) => {
                            const p = mapToItem(root, lx, ly);
                            root.trackContextMenu(tr, index, p.x, p.y);
                        }
                    }
                }
            }
        }

        // SUB-TAB 1: YTM Home (Quick Picks + Horizontal Shelves)
        Item {
            visible: root.subTab === 1
            width: parent.width
            height: root.listHeight

            TmusSkeleton {
                visible: root.homeLoading && root.homeShelves.length === 0
                width: parent.width
                mode: "tracks"
                compact: root.compact
                reducedMotion: root.reducedMotion
            }

            Column {
                anchors.centerIn: parent
                visible: !root.homeLoading && root.homeShelves.length === 0
                spacing: 8

                Label {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: root.homeError.length > 0 ? root.homeError : "No Home shelves available"
                    font.pixelSize: 13
                    color: root.homeError.length > 0 ? Theme.urgent : Theme.subtext
                }

                Rectangle {
                    anchors.horizontalCenter: parent.horizontalCenter
                    width: hrLbl.implicitWidth + 20
                    height: 28
                    radius: 14
                    color: Qt.alpha(Theme.accent, 0.16)
                    border.width: 1
                    border.color: Qt.alpha(Theme.accent, 0.35)

                    Label {
                        id: hrLbl
                        anchors.centerIn: parent
                        text: "Refresh"
                        font.pixelSize: 11
                        font.weight: Font.DemiBold
                        color: Theme.accent
                    }

                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.refreshHomeRequested()
                    }
                }
            }

            Flickable {
                id: homeFlick

                anchors.fill: parent
                visible: root.homeShelves.length > 0
                clip: true
                contentWidth: width
                contentHeight: homeCol.implicitHeight
                boundsBehavior: Flickable.StopAtBounds
                onAtYEndChanged: {
                    if (atYEnd && root.visible && root.homeHasMore && !root.homeLoading && !root.homeMoreLoading) {
                        Qt.callLater(() => {
                            if (homeFlick.atYEnd && root.visible && root.homeHasMore && !root.homeLoading && !root.homeMoreLoading)
                                root.loadMoreHomeRequested();
                        });
                    }
                }

                Column {
                    id: homeCol
                    width: homeFlick.width - 8
                    spacing: 10

                    // Quick Picks track shelf
                    Column {
                        visible: root.homeQuickTracks.length > 0
                        width: parent.width
                        spacing: 4

                        Label {
                            text: "QUICK PICKS · " + root.homeQuickTracks.length
                            font.pixelSize: 10
                            font.weight: Font.DemiBold
                            font.letterSpacing: 0.9
                            color: Theme.accent
                        }

                        ListView {
                            id: homeQuickList
                            width: parent.width
                            height: Math.min(root.homeQuickTracks.length, root.compact ? 4 : 5) * (root.compact ? 48 : 54)
                            interactive: false
                            spacing: 2
                            model: Math.min(root.homeQuickTracks.length, root.compact ? 4 : 5)

                            delegate: TmusTrackRow {
                                required property int index
                                readonly property var tr: root.homeQuickTracks[index] ?? ({})
                                readonly property string tKey: Tmus.keyOf(tr?.id)

                                width: homeQuickList.width
                                rowHeight: root.compact ? 46 : 52
                                numberWidth: 24
                                entry: tr
                                rowIndex: index
                                selected: root.subTab === 1 && index === root.cursor
                                playing: root.playingTrackId.length > 0 && tKey === root.playingTrackId
                                isPlayingAudio: root.isPlayingAudio
                                compact: root.compact
                                reducedMotion: root.reducedMotion
                                rateable: true
                                showProviderBadge: true
                                showArtistAction: true
                                rating: { void root.ratingsVersion; return Tmus.ratingOf(tr?.id); }

                                onHovered: (item, x, y) => root.rowHovered(item, x, y, index)
                                onActivated: root.trackActivated(root.homeQuickTracks, index)
                                onArtistClicked: root.trackArtist(tr)
                                onArtistRefClicked: refObj => root.trackArtistRef(tr, refObj)
                                onQueueNextClicked: root.trackQueueNext(tr)
                                onRadioClicked: root.trackRadio(tr)
                                onLikeClicked: root.trackLike(tr)
                                onContextMenuRequested: (lx, ly) => {
                                    const p = mapToItem(root, lx, ly);
                                    root.trackContextMenu(tr, index, p.x, p.y);
                                }
                            }
                        }
                    }

                    // Horizontal card shelves (Albums / Mixes / Playlists / Artists)
                    Repeater {
                        model: root.homeCardShelves.slice(0, 6)

                        Column {
                            required property var modelData
                            width: homeCol.width
                            spacing: 6

                            Label {
                                text: String(modelData.title || "Shelves").toUpperCase()
                                font.pixelSize: 10
                                font.weight: Font.DemiBold
                                font.letterSpacing: 0.8
                                color: Qt.alpha(Theme.subtext, 0.88)
                            }

                            ListView {
                                width: parent.width
                                height: 60
                                orientation: ListView.Horizontal
                                spacing: 8
                                clip: true
                                boundsBehavior: Flickable.StopAtBounds
                                model: (modelData.items ?? []).length

                                delegate: Rectangle {
                                    id: shCard

                                    required property int index
                                    readonly property var shItem: (modelData.items ?? [])[index] ?? ({})
                                    readonly property string imgUrl: shItem.art_url ?? shItem.track?.art_url ?? ""
                                    readonly property string titleStr: shItem.title ?? shItem.name ?? shItem.track?.title ?? ""
                                    readonly property string subStr: shItem.subtitle ?? (Array.isArray(shItem.artists) ? shItem.artists.join(", ") : "") ?? ""
                                    readonly property bool isArtistCard: shItem.kind === "artist"

                                    width: root.compact ? 168 : 204
                                    height: 60
                                    radius: 10
                                    color: Qt.alpha(Theme.surface, shMouse.containsMouse ? 0.94 : 0.78)
                                    border.width: 1
                                    border.color: Qt.alpha(Theme.text, shMouse.containsMouse ? 0.16 : 0.08)

                                    Component.onCompleted: if (imgUrl) Art.fetch(imgUrl)

                                    ClippingRectangle {
                                        id: shArt
                                        x: 8
                                        anchors.verticalCenter: parent.verticalCenter
                                        width: 42
                                        height: 42
                                        radius: shCard.isArtistCard ? 21 : 6
                                        color: Qt.alpha(Theme.text, 0.07)

                                        Icon {
                                            anchors.centerIn: parent
                                            visible: shImg.status !== Image.Ready
                                            text: shCard.isArtistCard ? "person" : "album"
                                            font.pixelSize: 18
                                            color: Qt.alpha(Theme.subtext, 0.55)
                                        }

                                        Image {
                                            id: shImg
                                            anchors.fill: parent
                                            source: Art.local(shCard.imgUrl)
                                            sourceSize.width: 96
                                            sourceSize.height: 96
                                            fillMode: Image.PreserveAspectCrop
                                            opacity: status === Image.Ready ? 1 : 0
                                        }

                                        Rectangle {
                                            anchors.fill: parent
                                            radius: shArt.radius
                                            color: "transparent"
                                            border.width: 1
                                            border.color: Qt.alpha(Theme.text, 0.12)
                                        }
                                    }

                                    Column {
                                        anchors.left: shArt.right
                                        anchors.leftMargin: 9
                                        anchors.right: parent.right
                                        anchors.rightMargin: 9
                                        anchors.verticalCenter: parent.verticalCenter
                                        spacing: 2

                                        Label {
                                            width: parent.width
                                            text: shCard.titleStr
                                            font.pixelSize: 12
                                            font.weight: Font.DemiBold
                                            color: Theme.text
                                            elide: Text.ElideRight
                                        }

                                        Label {
                                            visible: text.length > 0
                                            width: parent.width
                                            text: shCard.subStr
                                            font.pixelSize: 11
                                            font.weight: Font.Normal
                                            color: Theme.subtext
                                            elide: Text.ElideRight
                                        }
                                    }

                                    MouseArea {
                                        id: shMouse
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: {
                                            Sfx.tap("click");
                                            root.shelfItemActivated(shItem);
                                        }
                                    }
                                }
                            }
                        }
                    }

                    Label {
                        visible: root.homeMoreLoading
                        anchors.horizontalCenter: parent.horizontalCenter
                        text: "Loading more shelves…"
                        font.pixelSize: 11
                        color: Theme.subtext
                    }
                }
            }
        }

        // SUB-TAB 2: Vault · Gems (Cached local tracks ready for 0ms offline play)
        Column {
            visible: root.subTab === 2
            width: parent.width
            spacing: 8

            Rectangle {
                width: parent.width
                height: 36
                radius: 9
                color: Qt.alpha(Theme.surface, 0.78)
                border.width: 1
                border.color: Qt.alpha(Theme.text, 0.08)

                Row {
                    anchors.left: parent.left
                    anchors.leftMargin: 10
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 6

                    Icon {
                        anchors.verticalCenter: parent.verticalCenter
                        text: "offline_pin"
                        font.pixelSize: 16
                        color: Theme.accent
                    }

                    Label {
                        anchors.verticalCenter: parent.verticalCenter
                        text: "Forgotten Gems · Ready offline (" + root.vaultItems.length + ")"
                        font.pixelSize: 12
                        font.weight: Font.Medium
                        color: Theme.text
                    }
                }

                Row {
                    anchors.right: parent.right
                    anchors.rightMargin: 6
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 6
                    visible: root.vaultItems.length > 0

                    Rectangle {
                        height: 24
                        width: vpRow.implicitWidth + 16
                        radius: 12
                        color: Theme.accent

                        Row {
                            id: vpRow
                            anchors.centerIn: parent
                            spacing: 4

                            Icon {
                                anchors.verticalCenter: parent.verticalCenter
                                text: "play_arrow"
                                font.pixelSize: 14
                                color: Theme.bg
                            }

                            Label {
                                anchors.verticalCenter: parent.verticalCenter
                                text: "Play All"
                                font.pixelSize: 10
                                font.weight: Font.DemiBold
                                color: Theme.bg
                            }
                        }

                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                Sfx.tap("click");
                                root.vaultPlayAll(false);
                            }
                        }
                    }

                    Rectangle {
                        width: 24
                        height: 24
                        radius: 12
                        color: Qt.alpha(Theme.text, 0.09)
                        border.width: 1
                        border.color: Qt.alpha(Theme.text, 0.10)

                        Icon {
                            anchors.centerIn: parent
                            text: "shuffle"
                            font.pixelSize: 14
                            color: Theme.text
                        }

                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                Sfx.tap("click");
                                root.vaultPlayAll(true);
                            }
                        }
                    }
                }
            }

            Item {
                width: parent.width
                height: Math.max(150, root.listHeight - 44)

                TmusSkeleton {
                    visible: root.recommendLoading && root.vaultItems.length === 0
                    width: parent.width
                    mode: "tracks"
                    rowCount: 4
                    compact: root.compact
                    reducedMotion: root.reducedMotion
                }

                Label {
                    anchors.centerIn: parent
                    visible: !root.recommendLoading && root.vaultItems.length === 0
                    text: "No cached forgotten gems yet"
                    font.pixelSize: 13
                    color: Theme.subtext
                }

                ListView {
                    id: vaultList

                    anchors.fill: parent
                    anchors.rightMargin: 8
                    visible: root.vaultItems.length > 0
                    clip: true
                    spacing: 2
                    boundsBehavior: Flickable.StopAtBounds
                    model: root.vaultItems.length

                    QQC.ScrollBar.vertical: QQC.ScrollBar {
                        id: vaultBar
                        parent: vaultList.parent
                        z: 2
                        x: vaultList.parent.width - width
                        y: 4
                        height: vaultList.height - 8
                        width: 6
                        policy: vaultList.contentHeight > vaultList.height ? QQC.ScrollBar.AlwaysOn : QQC.ScrollBar.AlwaysOff
                        opacity: hovered || pressed || vaultList.moving ? 0.72 : 0
                        Behavior on opacity { NumberAnimation { duration: 150 } }
                        background: null
                        contentItem: Rectangle {
                            implicitWidth: 4
                            radius: 2
                            color: vaultBar.pressed ? Theme.accent : Qt.alpha(Theme.subtext, vaultBar.hovered ? 0.75 : 0.48)
                        }
                    }

                    delegate: TmusTrackRow {
                        required property int index
                        readonly property var rec: root.vaultItems[index] ?? ({})
                        readonly property var tr: rec.track ? rec.track : rec
                        readonly property string tKey: Tmus.keyOf(tr?.id)

                        width: vaultList.width
                        rowHeight: root.compact ? 46 : 52
                        numberWidth: 26
                        entry: tr
                        rowIndex: index
                        selected: root.subTab === 2 && index === root.cursor
                        playing: root.playingTrackId.length > 0 && tKey === root.playingTrackId
                        isPlayingAudio: root.isPlayingAudio
                        compact: root.compact
                        reducedMotion: root.reducedMotion
                        rateable: true
                        showProviderBadge: true
                        showArtistAction: true
                        reasonTag: rec.reason ?? "Cached offline"
                        rating: { void root.ratingsVersion; return Tmus.ratingOf(tr?.id); }

                        onHovered: (item, x, y) => root.rowHovered(item, x, y, index)
                        onActivated: root.trackActivated(root.activeTrackList(), index)
                        onArtistClicked: root.trackArtist(tr)
                        onArtistRefClicked: refObj => root.trackArtistRef(tr, refObj)
                        onQueueNextClicked: root.trackQueueNext(tr)
                        onRadioClicked: root.trackRadio(tr)
                        onLikeClicked: root.trackLike(tr)
                        onContextMenuRequested: (lx, ly) => {
                            const p = mapToItem(root, lx, ly);
                            root.trackContextMenu(tr, index, p.x, p.y);
                        }
                    }
                }
            }
        }
    }
}
