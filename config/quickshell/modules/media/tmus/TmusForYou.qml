import QtQuick
import QtQuick.Controls as QQC
import Quickshell.Widgets
import qs.config
import qs.components
import qs.services

// New "For You" Root Tab:
// Sub-tab 0: Taste Mix (Personal Mix | Discover Unheard + Artists For You)
// Sub-tab 1: Home (Quick Picks + Horizontal Shelves from `tmus home`)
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

    property int subTab: 0 // 0 = Taste Mix, 1 = Home, 2 = Vault · Gems
    property bool discoverMode: false // parent-controlled: false = personal_mix, true = discover_unheard
    property string focusZone: "tracks" // "artists" | "tracks" (used on Taste Mix)
    property int artistCursor: 0
    property int cursor: 0
    property bool compact: false
    property bool reducedMotion: false
    property string playingTrackId: ""
    property bool isPlayingAudio: false
    property int ratingsVersion: 0
    property real listHeight: 330
    property string activeSource: ""
    property bool keyboardLocked: false

    signal subTabSelected(int tab)
    signal discoverModeSelected(bool discover)
    signal refreshRecommendRequested()
    signal refreshHomeRequested()
    signal loadMoreHomeRequested()
    signal artistActivated(var artist, int index)
    signal artistCursorHovered(Item item, real x, real y, int idx)
    signal rowSelected(int index)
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

    // Extract Quick Picks tracks (first shelf with tracks) & remaining shelves from Home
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

    // Rendered Quick Picks slice — shared across ListView, header count, activeTrackList & activeTrackCount
    readonly property var renderedQuickTracks: homeQuickTracks.slice(0, compact ? 4 : 5)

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

    readonly property string homeTabLabel: compact
        ? "Home"
        : (activeSource === "soundcloud" ? "SC Home" : (activeSource === "ytmusic" ? "YTM Home" : "Home"))

    readonly property string summaryLine: {
        if (!summary) return "";
        const parts = [];
        if (summary.cached_count > 0) parts.push(summary.cached_count + " cached");
        if (summary.liked_count > 0) parts.push(summary.liked_count + " liked");
        if (summary.top_artists && summary.top_artists.length > 0)
            parts.push("Top: " + summary.top_artists.slice(0, 3).join(", "));
        return parts.join(" · ");
    }

    readonly property string insightFallbackText: {
        if (recommendLoading) {
            if (activeSource === "soundcloud") return "Building your SoundCloud taste profile…";
            if (activeSource === "ytmusic") return "Building your YouTube Music taste profile…";
            return "Building your hybrid YTM + SC taste profile…";
        }
        return "Play or like tracks to shape your mix";
    }

    // Dismissible error banner state
    property string _dismissedRecErr: ""
    property string _dismissedHomeErr: ""
    onRecommendErrorChanged: {
        if (!recommendError || recommendError !== _dismissedRecErr)
            _dismissedRecErr = "";
    }
    onHomeErrorChanged: {
        if (!homeError || homeError !== _dismissedHomeErr)
            _dismissedHomeErr = "";
    }

    readonly property bool showTasteErrBanner: recommendError.length > 0 && recommendError !== _dismissedRecErr && tasteItems.length > 0
    readonly property bool showHomeErrBanner: homeError.length > 0 && homeError !== _dismissedHomeErr && homeShelves.length > 0
    readonly property bool showVaultErrBanner: recommendError.length > 0 && recommendError !== _dismissedRecErr && vaultItems.length > 0

    // Per-subtab / mode scroll persistence & in-place refresh preservation
    property var _scrollCache: ({ mix: 0, discover: 0, home: 0, vault: 0, artistsX: 0 })
    property var _pendingScrolls: ({ mix: -1, discover: -1, home: -1, vault: -1, artistsX: -1 })
    property bool _restoringScroll: false

    Timer { id: tasteUserScrollTimer; interval: 380 }
    Timer { id: homeUserScrollTimer; interval: 380 }
    Timer { id: vaultUserScrollTimer; interval: 380 }

    function _tasteUserScrolling() {
        return tasteList.moving || tasteList.dragging || tasteList.flicking || tasteBar.pressed || tasteUserScrollTimer.running;
    }

    function _homeUserScrolling() {
        return homeFlick.moving || homeFlick.dragging || homeFlick.flicking || homeVbar.pressed || homeUserScrollTimer.running;
    }

    function _vaultUserScrolling() {
        return vaultList.moving || vaultList.dragging || vaultList.flicking || vaultBar.pressed || vaultUserScrollTimer.running;
    }

    function _noteTasteUserScroll() {
        if (_restoringScroll)
            return;
        const tk = _tasteKey();
        if (_pendingScrolls[tk] >= 0)
            _setPending(tk, -1);
        tasteUserScrollTimer.restart();
    }

    function _noteHomeUserScroll() {
        if (_restoringScroll)
            return;
        if (_pendingScrolls.home >= 0)
            _setPending("home", -1);
        homeUserScrollTimer.restart();
    }

    function _noteVaultUserScroll() {
        if (_restoringScroll)
            return;
        if (_pendingScrolls.vault >= 0)
            _setPending("vault", -1);
        vaultUserScrollTimer.restart();
    }

    function _tasteKey() {
        return discoverMode ? "discover" : "mix";
    }

    function _setPending(key, value) {
        const next = Object.assign({}, _pendingScrolls);
        next[key] = value;
        _pendingScrolls = next;
    }

    function _setCached(key, value) {
        const next = Object.assign({}, _scrollCache);
        next[key] = Math.max(0, value);
        _scrollCache = next;
    }

    function currentScrollOffsets() {
        const out = Object.assign({}, _scrollCache);
        const tk = _tasteKey();
        if (subTab === 0 && _pendingScrolls[tk] < 0 && tasteList.visible && tasteList.count > 0 && tasteList.contentHeight > 0)
            out[tk] = Math.max(0, tasteList.contentY - tasteList.originY);
        if (subTab === 0 && fyArtistStrip.visible) {
            const ax = fyArtistStrip.currentScrollX();
            if (ax >= 0) out.artistsX = ax;
        }
        if (subTab === 1 && _pendingScrolls.home < 0 && homeFlick.visible && homeFlick.contentHeight > 0)
            out.home = Math.max(0, homeFlick.contentY - homeFlick.originY);
        if (subTab === 2 && _pendingScrolls.vault < 0 && vaultList.visible && vaultList.count > 0 && vaultList.contentHeight > 0)
            out.vault = Math.max(0, vaultList.contentY - vaultList.originY);
        return out;
    }

    function applyPendingScrolls() {
        if (_restoringScroll)
            return;
        _restoringScroll = true;
        try {
            const rowStep = (root.compact ? 46 : 52) + 2;
            const tk = _tasteKey();
            const pendingT = _pendingScrolls[tk];
            if (subTab === 0 && pendingT >= 0) {
                if (!recommendLoading && tasteItems.length === 0) {
                    _setPending(tk, -1);
                } else if (tasteList.visible && tasteList.count > 0 && tasteList.height > 0 && tasteList.contentHeight > 0) {
                    const estT = Math.max(0, tasteList.count * rowStep - 2);
                    const neededT = Math.max(0, Math.min(estT, pendingT + tasteList.height) - 4);
                    if (pendingT === 0 || tasteList.contentHeight >= neededT) {
                        const maxOff = Math.max(0, tasteList.contentHeight - tasteList.height);
                        const clamped = Math.max(0, Math.min(pendingT, maxOff));
                        tasteList.contentY = tasteList.originY + clamped;
                        _setCached(tk, clamped);
                        _setPending(tk, -1);
                    }
                }
            }
            const pendingH = _pendingScrolls.home;
            if (subTab === 1 && pendingH >= 0) {
                if (!homeLoading && homeShelves.length === 0) {
                    _setPending("home", -1);
                } else if (homeFlick.visible && homeFlick.height > 0 && homeFlick.contentHeight > 0) {
                    const hasHomeContent = renderedQuickTracks.length > 0 || homeCardShelves.length > 0;
                    const estH = 22
                        + (renderedQuickTracks.length > 0 ? (10 + renderedQuickTracks.length * rowStep) : 0)
                        + homeCardShelves.length * 94;
                    const neededH = Math.max(0, Math.min(estH, pendingH + homeFlick.height) - 8);
                    if (!hasHomeContent || pendingH === 0 || homeFlick.contentHeight >= neededH) {
                        const maxH = Math.max(0, homeFlick.contentHeight - homeFlick.height);
                        const clampedH = Math.max(0, Math.min(pendingH, maxH));
                        homeFlick.contentY = homeFlick.originY + clampedH;
                        _setCached("home", clampedH);
                        _setPending("home", -1);
                    }
                }
            }
            const pendingV = _pendingScrolls.vault;
            if (subTab === 2 && pendingV >= 0) {
                if (!recommendLoading && vaultItems.length === 0) {
                    _setPending("vault", -1);
                } else if (vaultList.visible && vaultList.count > 0 && vaultList.height > 0 && vaultList.contentHeight > 0) {
                    const estV = Math.max(0, vaultList.count * rowStep - 2);
                    const neededV = Math.max(0, Math.min(estV, pendingV + vaultList.height) - 4);
                    if (pendingV === 0 || vaultList.contentHeight >= neededV) {
                        const maxV = Math.max(0, vaultList.contentHeight - vaultList.height);
                        const clampedV = Math.max(0, Math.min(pendingV, maxV));
                        vaultList.contentY = vaultList.originY + clampedV;
                        _setCached("vault", clampedV);
                        _setPending("vault", -1);
                    }
                }
            }
        } finally {
            _restoringScroll = false;
        }
    }

    function restoreScrollOffsets(offsets) {
        if (!offsets || typeof offsets !== "object")
            return;
        const nextCache = Object.assign({}, _scrollCache);
        const nextPending = Object.assign({}, _pendingScrolls);
        const keys = ["mix", "discover", "home", "vault"];
        for (let i = 0; i < keys.length; ++i) {
            const k = keys[i];
            if (typeof offsets[k] === "number" && !isNaN(offsets[k])) {
                const v = Math.max(0, offsets[k]);
                nextCache[k] = v;
                nextPending[k] = v;
            }
        }
        if (typeof offsets.artistsX === "number" && !isNaN(offsets.artistsX)) {
            nextCache.artistsX = Math.max(0, offsets.artistsX);
            nextPending.artistsX = -1;
        }
        _scrollCache = nextCache;
        _pendingScrolls = nextPending;
        if (typeof offsets.artistsX === "number" && !isNaN(offsets.artistsX))
            fyArtistStrip.restoreScrollX(offsets.artistsX);
        applyPendingScrolls();
        Qt.callLater(applyPendingScrolls);
    }

    onDiscoverModeChanged: {
        const k = _tasteKey();
        if (_pendingScrolls[k] < 0)
            _setPending(k, _scrollCache[k] ?? 0);
        Qt.callLater(applyPendingScrolls);
    }

    onSubTabChanged: {
        if (subTab === 0) {
            const k = _tasteKey();
            if (_pendingScrolls[k] < 0 && (_scrollCache[k] ?? 0) > 0)
                _setPending(k, _scrollCache[k]);
        } else if (subTab === 1) {
            if (_pendingScrolls.home < 0 && (_scrollCache.home ?? 0) > 0)
                _setPending("home", _scrollCache.home);
        } else if (subTab === 2) {
            if (_pendingScrolls.vault < 0 && (_scrollCache.vault ?? 0) > 0)
                _setPending("vault", _scrollCache.vault);
        }
        Qt.callLater(applyPendingScrolls);
    }

    onVisibleChanged: {
        if (visible)
            Qt.callLater(applyPendingScrolls);
    }

    onRecommendLoadingChanged: {
        if (!recommendLoading)
            Qt.callLater(applyPendingScrolls);
    }

    onHomeLoadingChanged: {
        if (!homeLoading)
            Qt.callLater(applyPendingScrolls);
    }

    onFeedChanged: {
        // Preserve scroll offset across in-place Refresh instead of snapping to top
        const tk = _tasteKey();
        if (_pendingScrolls[tk] < 0 && (_scrollCache[tk] ?? 0) > 0)
            _setPending(tk, _scrollCache[tk]);
        if (_pendingScrolls.vault < 0 && (_scrollCache.vault ?? 0) > 0)
            _setPending("vault", _scrollCache.vault);
        Qt.callLater(applyPendingScrolls);
    }

    function activeTrackList() {
        if (subTab === 0) return tasteItems.map(x => x.track || x);
        if (subTab === 1) return renderedQuickTracks;
        if (subTab === 2) return vaultItems.map(x => x.track || x);
        return [];
    }

    function activeTrackCount() {
        if (subTab === 0) return tasteItems.length;
        if (subTab === 1) return renderedQuickTracks.length;
        if (subTab === 2) return vaultItems.length;
        return 0;
    }

    function currentTrackAt(idx) {
        const list = activeTrackList();
        return list[idx] ?? null;
    }

    function cursorVisualY() {
        if (subTab === 0 && focusZone === "artists" && fyArtistStrip.visible)
            return fyArtistStrip.mapToItem(root, 0, fyArtistStrip.height).y;
        const view = subTab === 0 ? tasteList : subTab === 2 ? vaultList : homeQuickList;
        const it = view ? view.itemAtIndex(cursor) : null;
        return it ? it.mapToItem(root, 0, it.height).y : 160;
    }

    function positionAtCursor() {
        if (subTab === 0 && focusZone === "tracks" && cursor >= 0 && cursor < tasteList.count) {
            const tk = _tasteKey();
            if (_pendingScrolls[tk] >= 0)
                _setPending(tk, -1);
            tasteList.positionViewAtIndex(cursor, ListView.Contain);
            if (tasteList.contentHeight > 0)
                _setCached(tk, tasteList.contentY - tasteList.originY);
        } else if (subTab === 1 && cursor >= 0 && cursor < homeQuickList.count) {
            if (_pendingScrolls.home >= 0)
                _setPending("home", -1);
            homeQuickList.positionViewAtIndex(cursor, ListView.Contain);
            const it = homeQuickList.itemAtIndex(cursor);
            if (it && homeFlick.height > 0) {
                const topY = it.mapToItem(homeCol, 0, 0).y;
                const botY = topY + it.height;
                const maxOff = Math.max(0, homeFlick.contentHeight - homeFlick.height);
                const curOff = homeFlick.contentY - homeFlick.originY;
                if (topY < curOff)
                    homeFlick.contentY = homeFlick.originY + Math.max(0, Math.min(topY, maxOff));
                else if (botY > curOff + homeFlick.height)
                    homeFlick.contentY = homeFlick.originY + Math.max(0, Math.min(botY - homeFlick.height, maxOff));
                if (homeFlick.contentHeight > 0)
                    _setCached("home", homeFlick.contentY - homeFlick.originY);
            }
        } else if (subTab === 2 && cursor >= 0 && cursor < vaultList.count) {
            if (_pendingScrolls.vault >= 0)
                _setPending("vault", -1);
            vaultList.positionViewAtIndex(cursor, ListView.Contain);
            if (vaultList.contentHeight > 0)
                _setCached("vault", vaultList.contentY - vaultList.originY);
        }
    }

    implicitHeight: col.implicitHeight

    Column {
        id: col

        width: parent.width
        spacing: root.compact ? 6 : 8

        // Segmented Sub-Tabs: Taste Mix | Home | Vault · Gems
        Rectangle {
            id: fyTabs

            readonly property var tabs: [
                { label: root.compact ? "Taste" : "Taste Mix", icon: "auto_awesome" },
                { label: root.homeTabLabel, icon: "explore" },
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
                    text: root.summaryLine.length > 0 ? root.summaryLine : root.insightFallbackText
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
                                            root.discoverModeSelected(modelData.disc);
                                        }
                                    }
                                }
                            }
                        }
                    }

                    // Refresh taste feed (with busy spin & double-click guard)
                    Rectangle {
                        width: 22
                        height: 22
                        radius: 6
                        anchors.verticalCenter: parent.verticalCenter
                        color: Qt.alpha(Theme.text, !root.recommendLoading && refMouse.containsMouse ? 0.14 : 0.05)
                        opacity: root.recommendLoading ? 0.85 : 1

                        Icon {
                            id: tasteRefIcon
                            anchors.centerIn: parent
                            text: "refresh"
                            font.pixelSize: 14
                            color: root.recommendLoading || refMouse.containsMouse ? Theme.accent : Theme.subtext

                            RotationAnimation on rotation {
                                from: 0
                                to: 360
                                duration: 900
                                loops: Animation.Infinite
                                running: root.recommendLoading && !root.reducedMotion
                                onRunningChanged: if (!running) tasteRefIcon.rotation = 0
                            }
                        }

                        MouseArea {
                            id: refMouse
                            anchors.fill: parent
                            enabled: !root.recommendLoading
                            hoverEnabled: true
                            cursorShape: enabled ? Qt.PointingHandCursor : Qt.BusyCursor
                            onClicked: {
                                Sfx.tap("click");
                                root.refreshRecommendRequested();
                            }
                        }
                    }
                }
            }

            // Dismissible inline error banner when refresh fails with cached tracks still displayed
            Rectangle {
                id: tasteErrBanner

                visible: root.showTasteErrBanner
                width: parent.width
                height: 28
                radius: 8
                color: Qt.alpha(Theme.urgent, 0.12)
                border.width: 1
                border.color: Qt.alpha(Theme.urgent, 0.34)

                Icon {
                    id: tErrIco
                    x: 8
                    anchors.verticalCenter: parent.verticalCenter
                    text: "error_outline"
                    font.pixelSize: 14
                    color: Theme.urgent
                }

                Label {
                    anchors.left: tErrIco.right
                    anchors.leftMargin: 6
                    anchors.right: tErrActions.left
                    anchors.rightMargin: 6
                    anchors.verticalCenter: parent.verticalCenter
                    text: root.recommendError
                    font.pixelSize: 11
                    color: Theme.urgent
                    elide: Text.ElideRight
                }

                Row {
                    id: tErrActions
                    anchors.right: parent.right
                    anchors.rightMargin: 4
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 4

                    Rectangle {
                        height: 20
                        width: tRetryLbl.implicitWidth + 12
                        radius: 6
                        color: Qt.alpha(Theme.urgent, tRetryMouse.containsMouse ? 0.26 : 0.16)

                        Label {
                            id: tRetryLbl
                            anchors.centerIn: parent
                            text: "Retry"
                            font.pixelSize: 10
                            font.weight: Font.DemiBold
                            color: Theme.urgent
                        }

                        MouseArea {
                            id: tRetryMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                Sfx.tap("click");
                                root.refreshRecommendRequested();
                            }
                        }
                    }

                    Rectangle {
                        width: 20
                        height: 20
                        radius: 6
                        color: tDismissMouse.containsMouse ? Qt.alpha(Theme.urgent, 0.20) : "transparent"

                        Icon {
                            anchors.centerIn: parent
                            text: "close"
                            font.pixelSize: 12
                            color: Theme.urgent
                        }

                        MouseArea {
                            id: tDismissMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: root._dismissedRecErr = root.recommendError
                        }
                    }
                }
            }

            // Full "foryou" skeleton while cold-loading (exact height match prevents ~88px pop-in)
            Item {
                visible: root.recommendLoading && root.tasteItems.length === 0 && root.artistsForYou.length === 0
                width: parent.width
                height: Math.max(80, root.listHeight - 38 - (tasteErrBanner.visible ? tasteErrBanner.height + 8 : 0))
                clip: true

                TmusSkeleton {
                    width: parent.width
                    mode: "foryou"
                    rowCount: 4
                    compact: root.compact
                    reducedMotion: root.reducedMotion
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
                keyboardLocked: root.keyboardLocked

                onCursorHovered: (item, x, y, idx) => root.artistCursorHovered(item, x, y, idx)
                onArtistActivated: (art, idx) => root.artistActivated(art, idx)
            }

            // Taste Tracks List
            Item {
                visible: !(root.recommendLoading && root.tasteItems.length === 0 && root.artistsForYou.length === 0)
                width: parent.width
                height: Math.max(
                    80,
                    root.listHeight
                        - (fyArtistStrip.visible ? fyArtistStrip.implicitHeight + 46 : 38)
                        - (tasteErrBanner.visible ? tasteErrBanner.height + 8 : 0)
                )

                TmusSkeleton {
                    visible: root.recommendLoading && root.tasteItems.length === 0 && root.artistsForYou.length > 0
                    width: parent.width
                    mode: "tracks"
                    rowCount: 4
                    compact: root.compact
                    reducedMotion: root.reducedMotion
                }

                Column {
                    anchors.centerIn: parent
                    width: Math.min(parent.width - 32, 420)
                    visible: !root.recommendLoading && root.tasteItems.length === 0
                    spacing: 8

                    Label {
                        width: parent.width
                        horizontalAlignment: Text.AlignHCenter
                        wrapMode: Text.WordWrap
                        text: root.recommendError.length > 0
                            ? root.recommendError
                            : (root.discoverMode
                                ? "No unheard discoveries yet — refresh or play a few more tracks"
                                : "Play or like a few tracks to build your Taste Mix")
                        font.pixelSize: 13
                        color: root.recommendError.length > 0 ? Theme.urgent : Theme.subtext
                    }

                    Rectangle {
                        visible: root.recommendError.length > 0
                        anchors.horizontalCenter: parent.horizontalCenter
                        width: tasteEmptyRetryLbl.implicitWidth + 20
                        height: 28
                        radius: 14
                        color: Qt.alpha(Theme.accent, tasteEmptyRetryMouse.containsMouse ? 0.24 : 0.16)
                        border.width: 1
                        border.color: Qt.alpha(Theme.accent, 0.35)

                        Label {
                            id: tasteEmptyRetryLbl
                            anchors.centerIn: parent
                            text: "Retry"
                            font.pixelSize: 11
                            font.weight: Font.DemiBold
                            color: Theme.accent
                        }

                        MouseArea {
                            id: tasteEmptyRetryMouse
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

                // Subtle top & bottom scroll edge hairlines
                Rectangle {
                    anchors.top: parent.top
                    width: parent.width
                    height: 1
                    z: 3
                    color: Qt.alpha(Theme.text, 0.10)
                    opacity: tasteList.visible && tasteList.count > 0 && !tasteList.atYBeginning ? 1 : 0
                    Behavior on opacity {
                        enabled: !root.reducedMotion
                        NumberAnimation { duration: 140 }
                    }
                }
                Rectangle {
                    anchors.bottom: parent.bottom
                    width: parent.width
                    height: 1
                    z: 3
                    color: Qt.alpha(Theme.text, 0.10)
                    opacity: tasteList.visible && tasteList.count > 0 && !tasteList.atYEnd ? 1 : 0
                    Behavior on opacity {
                        enabled: !root.reducedMotion
                        NumberAnimation { duration: 140 }
                    }
                }

                ListView {
                    id: tasteList

                    anchors.fill: parent
                    anchors.rightMargin: tasteBar.policy === QQC.ScrollBar.AlwaysOn ? 8 : 0
                    visible: root.tasteItems.length > 0
                    clip: true
                    spacing: 2
                    cacheBuffer: 400
                    boundsBehavior: Flickable.StopAtBounds
                    model: root.tasteItems.length

                    onVisibleChanged: if (visible) root.applyPendingScrolls()
                    onHeightChanged: root.applyPendingScrolls()
                    onContentHeightChanged: root.applyPendingScrolls()
                    onCountChanged: root.applyPendingScrolls()
                    onMovementStarted: root._noteTasteUserScroll()
                    onContentYChanged: {
                        if (!root._restoringScroll && root._tasteUserScrolling() && visible && count > 0 && height > 0 && contentHeight > 0)
                            root._setCached(root._tasteKey(), contentY - originY);
                    }

                    WheelHandler {
                        target: null
                        onWheel: event => {
                            root._noteTasteUserScroll();
                            event.accepted = false;
                        }
                    }

                    QQC.ScrollBar.vertical: QQC.ScrollBar {
                        id: tasteBar
                        parent: tasteList.parent
                        z: 2
                        x: tasteList.parent.width - width
                        y: 4
                        height: tasteList.height - 8
                        width: 6
                        policy: tasteList.contentHeight > tasteList.height ? QQC.ScrollBar.AlwaysOn : QQC.ScrollBar.AlwaysOff
                        opacity: hovered || pressed || root._tasteUserScrolling() ? 0.72 : 0
                        Behavior on opacity {
                            enabled: !root.reducedMotion
                            NumberAnimation { duration: 150 }
                        }
                        onPressedChanged: if (pressed) root._noteTasteUserScroll()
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
                        showProviderBadge: root.activeSource === ""
                        showArtistAction: true
                        reasonTag: rec.reason ?? ""
                        rating: { void root.ratingsVersion; return Tmus.ratingOf(tr?.id); }

                        onHovered: (item, x, y) => root.rowHovered(item, x, y, index)
                        onRowSelected: root.rowSelected(index)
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

        // SUB-TAB 1: Home (Quick Picks + Horizontal Shelves)
        Item {
            visible: root.subTab === 1
            width: parent.width
            height: root.listHeight

            TmusSkeleton {
                visible: root.homeLoading && root.homeShelves.length === 0
                width: parent.width
                mode: "home"
                compact: root.compact
                reducedMotion: root.reducedMotion
            }

            Column {
                anchors.centerIn: parent
                width: Math.min(parent.width - 32, 420)
                visible: !root.homeLoading && root.homeShelves.length === 0
                spacing: 8

                Label {
                    width: parent.width
                    horizontalAlignment: Text.AlignHCenter
                    wrapMode: Text.WordWrap
                    text: root.homeError.length > 0 ? root.homeError : "No Home shelves available"
                    font.pixelSize: 13
                    color: root.homeError.length > 0 ? Theme.urgent : Theme.subtext
                }

                Rectangle {
                    anchors.horizontalCenter: parent.horizontalCenter
                    width: hrLbl.implicitWidth + 20
                    height: 28
                    radius: 14
                    color: Qt.alpha(Theme.accent, hrMouse.containsMouse ? 0.24 : 0.16)
                    border.width: 1
                    border.color: Qt.alpha(Theme.accent, 0.35)

                    Label {
                        id: hrLbl
                        anchors.centerIn: parent
                        text: root.homeError.length > 0 ? "Retry" : "Refresh"
                        font.pixelSize: 11
                        font.weight: Font.DemiBold
                        color: Theme.accent
                    }

                    MouseArea {
                        id: hrMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            Sfx.tap("click");
                            root.refreshHomeRequested();
                        }
                    }
                }
            }

            // Top & bottom scroll edge hairlines for Home
            Rectangle {
                anchors.top: parent.top
                width: parent.width
                height: 1
                z: 3
                color: Qt.alpha(Theme.text, 0.10)
                opacity: homeFlick.visible && !homeFlick.atYBeginning ? 1 : 0
                Behavior on opacity {
                    enabled: !root.reducedMotion
                    NumberAnimation { duration: 140 }
                }
            }
            Rectangle {
                anchors.bottom: parent.bottom
                width: parent.width
                height: 1
                z: 3
                color: Qt.alpha(Theme.text, 0.10)
                opacity: homeFlick.visible && !homeFlick.atYEnd ? 1 : 0
                Behavior on opacity {
                    enabled: !root.reducedMotion
                    NumberAnimation { duration: 140 }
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

                onVisibleChanged: if (visible) root.applyPendingScrolls()
                onHeightChanged: root.applyPendingScrolls()
                onContentHeightChanged: root.applyPendingScrolls()
                onMovementStarted: root._noteHomeUserScroll()
                onContentYChanged: {
                    if (!root._restoringScroll && root._homeUserScrolling() && visible && height > 0 && contentHeight > 0)
                        root._setCached("home", contentY - originY);
                }

                WheelHandler {
                    target: null
                    onWheel: event => {
                        root._noteHomeUserScroll();
                        event.accepted = false;
                    }
                }
                onAtYEndChanged: {
                    if (atYEnd && root.visible && root.subTab === 1 && root.homeHasMore && !root.homeLoading && !root.homeMoreLoading) {
                        Qt.callLater(() => {
                            if (homeFlick.atYEnd && root.visible && root.subTab === 1 && root.homeHasMore && !root.homeLoading && !root.homeMoreLoading)
                                root.loadMoreHomeRequested();
                        });
                    }
                }

                QQC.ScrollBar.vertical: QQC.ScrollBar {
                    id: homeVbar
                    parent: homeFlick.parent
                    z: 2
                    x: homeFlick.parent.width - width
                    y: 4
                    height: homeFlick.height - 8
                    width: 6
                    policy: homeFlick.contentHeight > homeFlick.height ? QQC.ScrollBar.AlwaysOn : QQC.ScrollBar.AlwaysOff
                    opacity: hovered || pressed || root._homeUserScrolling() ? 0.72 : 0
                    Behavior on opacity {
                        enabled: !root.reducedMotion
                        NumberAnimation { duration: 150 }
                    }
                    onPressedChanged: if (pressed) root._noteHomeUserScroll()
                    background: null
                    contentItem: Rectangle {
                        implicitWidth: 4
                        radius: 2
                        color: homeVbar.pressed ? Theme.accent : Qt.alpha(Theme.subtext, homeVbar.hovered ? 0.75 : 0.48)
                    }
                }

                Column {
                    id: homeCol
                    width: homeFlick.width - (homeVbar.policy === QQC.ScrollBar.AlwaysOn ? 8 : 0)
                    spacing: 10

                    // Dismissible inline error banner for Refresh / loadMoreHome errors
                    Rectangle {
                        visible: root.showHomeErrBanner
                        width: parent.width
                        height: 28
                        radius: 8
                        color: Qt.alpha(Theme.urgent, 0.12)
                        border.width: 1
                        border.color: Qt.alpha(Theme.urgent, 0.34)

                        Icon {
                            id: hErrIco
                            x: 8
                            anchors.verticalCenter: parent.verticalCenter
                            text: "error_outline"
                            font.pixelSize: 14
                            color: Theme.urgent
                        }

                        Label {
                            anchors.left: hErrIco.right
                            anchors.leftMargin: 6
                            anchors.right: hErrActions.left
                            anchors.rightMargin: 6
                            anchors.verticalCenter: parent.verticalCenter
                            text: root.homeError
                            font.pixelSize: 11
                            color: Theme.urgent
                            elide: Text.ElideRight
                        }

                        Row {
                            id: hErrActions
                            anchors.right: parent.right
                            anchors.rightMargin: 4
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: 4

                            Rectangle {
                                height: 20
                                width: hRetryLbl.implicitWidth + 12
                                radius: 6
                                color: Qt.alpha(Theme.urgent, hRetryMouse.containsMouse ? 0.26 : 0.16)

                                Label {
                                    id: hRetryLbl
                                    anchors.centerIn: parent
                                    text: "Retry"
                                    font.pixelSize: 10
                                    font.weight: Font.DemiBold
                                    color: Theme.urgent
                                }

                                MouseArea {
                                    id: hRetryMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        Sfx.tap("click");
                                        root.refreshHomeRequested();
                                    }
                                }
                            }

                            Rectangle {
                                width: 20
                                height: 20
                                radius: 6
                                color: hDismissMouse.containsMouse ? Qt.alpha(Theme.urgent, 0.20) : "transparent"

                                Icon {
                                    anchors.centerIn: parent
                                    text: "close"
                                    font.pixelSize: 12
                                    color: Theme.urgent
                                }

                                MouseArea {
                                    id: hDismissMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root._dismissedHomeErr = root.homeError
                                }
                            }
                        }
                    }

                    // Top bar (Quick Picks label + Refresh button with busy spinner)
                    Item {
                        width: parent.width
                        height: 22

                        Label {
                            anchors.left: parent.left
                            anchors.verticalCenter: parent.verticalCenter
                            text: root.renderedQuickTracks.length > 0
                                ? ("QUICK PICKS · " + root.renderedQuickTracks.length)
                                : "HOME SHELVES"
                            font.pixelSize: 10
                            font.weight: Font.DemiBold
                            font.letterSpacing: 0.9
                            color: Theme.accent
                        }

                        Rectangle {
                            anchors.right: parent.right
                            anchors.verticalCenter: parent.verticalCenter
                            width: 22
                            height: 22
                            radius: 6
                            color: Qt.alpha(Theme.text, !root.homeLoading && homeRefMouse.containsMouse ? 0.14 : 0.05)
                            opacity: root.homeLoading ? 0.85 : 1

                            Icon {
                                id: homeRefIcon
                                anchors.centerIn: parent
                                text: "refresh"
                                font.pixelSize: 14
                                color: root.homeLoading || homeRefMouse.containsMouse ? Theme.accent : Theme.subtext

                                RotationAnimation on rotation {
                                    from: 0
                                    to: 360
                                    duration: 900
                                    loops: Animation.Infinite
                                    running: root.homeLoading && !root.reducedMotion
                                    onRunningChanged: if (!running) homeRefIcon.rotation = 0
                                }
                            }

                            MouseArea {
                                id: homeRefMouse
                                anchors.fill: parent
                                enabled: !root.homeLoading
                                hoverEnabled: true
                                cursorShape: enabled ? Qt.PointingHandCursor : Qt.BusyCursor
                                onClicked: {
                                    Sfx.tap("click");
                                    root.refreshHomeRequested();
                                }
                            }
                        }
                    }

                    // Quick Picks track shelf
                    ListView {
                        id: homeQuickList

                        visible: root.renderedQuickTracks.length > 0
                        width: parent.width
                        height: root.renderedQuickTracks.length * (root.compact ? 48 : 54)
                        interactive: false
                        spacing: 2
                        model: root.renderedQuickTracks.length

                        delegate: TmusTrackRow {
                            required property int index
                            readonly property var tr: root.renderedQuickTracks[index] ?? ({})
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
                            showProviderBadge: root.activeSource === ""
                            showArtistAction: true
                            rating: { void root.ratingsVersion; return Tmus.ratingOf(tr?.id); }

                            onHovered: (item, x, y) => root.rowHovered(item, x, y, index)
                            onRowSelected: root.rowSelected(index)
                            onActivated: root.trackActivated(root.renderedQuickTracks, index)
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

                    // Horizontal card shelves (all loaded shelves, no .slice(0, 6) cap)
                    Repeater {
                        model: root.homeCardShelves

                        Column {
                            id: shelfCol

                            required property var modelData
                            readonly property bool shelfOverflow: shelfList.contentWidth > shelfList.width + 2
                            property real _shelfTargetX: 0

                            function scrollShelfBy(deltaPx) {
                                if (!shelfOverflow)
                                    return;
                                const maxX = Math.max(0, shelfList.contentWidth - shelfList.width);
                                const base = shelfAnim.running ? _shelfTargetX : shelfList.contentX;
                                const clamped = Math.max(shelfList.originX, Math.min(shelfList.originX + maxX, base + deltaPx));
                                _shelfTargetX = clamped;
                                if (root.reducedMotion || Math.abs(clamped - shelfList.contentX) < 1) {
                                    shelfAnim.stop();
                                    shelfList.contentX = clamped;
                                    return;
                                }
                                shelfAnim.stop();
                                shelfAnim.to = clamped;
                                shelfAnim.start();
                            }

                            width: homeCol.width
                            spacing: 6

                            NumberAnimation {
                                id: shelfAnim
                                target: shelfList
                                property: "contentX"
                                duration: 170
                                easing.type: Easing.OutCubic
                            }

                            Item {
                                width: parent.width
                                height: 18

                                Label {
                                    anchors.left: parent.left
                                    anchors.right: shNavBtns.visible ? shNavBtns.left : parent.right
                                    anchors.rightMargin: shNavBtns.visible ? 8 : 0
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: String(modelData.title || "Shelves").toUpperCase()
                                    font.pixelSize: 10
                                    font.weight: Font.DemiBold
                                    font.letterSpacing: 0.8
                                    color: Qt.alpha(Theme.subtext, 0.88)
                                    elide: Text.ElideRight
                                }

                                Row {
                                    id: shNavBtns
                                    visible: shelfCol.shelfOverflow
                                    anchors.right: parent.right
                                    anchors.verticalCenter: parent.verticalCenter
                                    spacing: 4

                                    Rectangle {
                                        readonly property bool canScroll: !shelfList.atXBeginning
                                        width: 18
                                        height: 16
                                        radius: 4
                                        color: Qt.alpha(Theme.text, canScroll && shPrevMouse.containsMouse ? 0.14 : 0.05)
                                        opacity: canScroll ? 1 : 0.35

                                        Icon {
                                            anchors.centerIn: parent
                                            text: "chevron_left"
                                            font.pixelSize: 13
                                            color: shPrevMouse.containsMouse && parent.canScroll ? Theme.text : Theme.subtext
                                        }

                                        MouseArea {
                                            id: shPrevMouse
                                            anchors.fill: parent
                                            enabled: parent.canScroll
                                            hoverEnabled: true
                                            cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                                            onClicked: {
                                                Sfx.tap("click");
                                                shelfCol.scrollShelfBy(-Math.max(212, Math.floor(shelfList.width * 0.65)));
                                            }
                                        }
                                    }

                                    Rectangle {
                                        readonly property bool canScroll: !shelfList.atXEnd
                                        width: 18
                                        height: 16
                                        radius: 4
                                        color: Qt.alpha(Theme.text, canScroll && shNextMouse.containsMouse ? 0.14 : 0.05)
                                        opacity: canScroll ? 1 : 0.35

                                        Icon {
                                            anchors.centerIn: parent
                                            text: "chevron_right"
                                            font.pixelSize: 13
                                            color: shNextMouse.containsMouse && parent.canScroll ? Theme.text : Theme.subtext
                                        }

                                        MouseArea {
                                            id: shNextMouse
                                            anchors.fill: parent
                                            enabled: parent.canScroll
                                            hoverEnabled: true
                                            cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                                            onClicked: {
                                                Sfx.tap("click");
                                                shelfCol.scrollShelfBy(Math.max(212, Math.floor(shelfList.width * 0.65)));
                                            }
                                        }
                                    }
                                }
                            }

                            Item {
                                width: parent.width
                                height: 60

                                WheelHandler {
                                    target: null
                                    acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
                                    onWheel: event => {
                                        if (!shelfCol.shelfOverflow) {
                                            event.accepted = false;
                                            return;
                                        }
                                        const dx = event.angleDelta.x;
                                        const dy = event.angleDelta.y;
                                        const explicitHoriz = (Math.abs(dx) > Math.abs(dy)) || !!(event.modifiers & Qt.ShiftModifier);
                                        if (!explicitHoriz) {
                                            event.accepted = false;
                                            return;
                                        }
                                        const primary = Math.abs(dx) > Math.abs(dy) ? -dx : -dy;
                                        if (primary === 0) {
                                            event.accepted = false;
                                            return;
                                        }
                                        shelfCol.scrollShelfBy(primary * 0.85);
                                        event.accepted = true;
                                    }
                                }

                                ListView {
                                    id: shelfList

                                    anchors.fill: parent
                                    orientation: ListView.Horizontal
                                    spacing: 8
                                    clip: true
                                    cacheBuffer: 420
                                    boundsBehavior: Flickable.StopAtBounds
                                    model: (modelData.items ?? []).length
                                    onMovementStarted: shelfAnim.stop()

                                    delegate: Rectangle {
                                        id: shCard

                                        required property int index
                                        readonly property var shItem: (modelData.items ?? [])[index] ?? ({})
                                        readonly property string imgUrl: shItem.art_url ?? shItem.avatar_url ?? shItem.track?.art_url ?? shItem.track?.art ?? ""
                                        readonly property string titleStr: shItem.title ?? shItem.name ?? shItem.track?.title ?? ""
                                        readonly property string subStr: shItem.subtitle ?? (Array.isArray(shItem.artists) ? shItem.artists.join(", ") : "") ?? ""
                                        readonly property bool isArtistCard: shItem.kind === "artist"

                                        width: root.compact ? 168 : 204
                                        height: 60
                                        radius: 10
                                        color: Qt.alpha(Theme.surface, shMouse.containsMouse ? 0.94 : 0.78)
                                        border.width: 1
                                        border.color: Qt.alpha(Theme.text, shMouse.containsMouse ? 0.16 : 0.08)
                                        scale: shMouse.pressed && !root.reducedMotion ? 0.985 : 1
                                        Behavior on scale {
                                            enabled: !root.reducedMotion
                                            NumberAnimation { duration: 90 }
                                        }

                                        Component.onCompleted: if (imgUrl) Art.fetch(imgUrl)
                                        onImgUrlChanged: if (imgUrl) Art.fetch(imgUrl)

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
                                                Behavior on opacity {
                                                    enabled: !root.reducedMotion
                                                    NumberAnimation { duration: 160 }
                                                }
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

                                // Left & right edge fades on horizontal Home shelf
                                Rectangle {
                                    z: 2
                                    anchors.left: parent.left
                                    anchors.top: parent.top
                                    anchors.bottom: parent.bottom
                                    width: 26
                                    visible: shelfCol.shelfOverflow
                                    opacity: shelfList.atXBeginning ? 0 : 1
                                    Behavior on opacity {
                                        enabled: !root.reducedMotion
                                        NumberAnimation { duration: 140 }
                                    }
                                    gradient: Gradient {
                                        orientation: Gradient.Horizontal
                                        GradientStop { position: 0.0; color: Qt.alpha(Theme.bg, 0.88) }
                                        GradientStop { position: 1.0; color: Qt.alpha(Theme.bg, 0.0) }
                                    }
                                }
                                Rectangle {
                                    z: 2
                                    anchors.right: parent.right
                                    anchors.top: parent.top
                                    anchors.bottom: parent.bottom
                                    width: 34
                                    visible: shelfCol.shelfOverflow
                                    opacity: shelfList.atXEnd ? 0 : 1
                                    Behavior on opacity {
                                        enabled: !root.reducedMotion
                                        NumberAnimation { duration: 140 }
                                    }
                                    gradient: Gradient {
                                        orientation: Gradient.Horizontal
                                        GradientStop { position: 0.0; color: Qt.alpha(Theme.bg, 0.0) }
                                        GradientStop { position: 1.0; color: Qt.alpha(Theme.bg, 0.90) }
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
                    anchors.right: vaultActions.left
                    anchors.rightMargin: 8
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 6
                    clip: true

                    Icon {
                        anchors.verticalCenter: parent.verticalCenter
                        text: "offline_pin"
                        font.pixelSize: 16
                        color: Theme.accent
                    }

                    Label {
                        anchors.verticalCenter: parent.verticalCenter
                        width: Math.max(0, parent.width - 22)
                        text: "Forgotten Gems · Ready offline (" + root.vaultItems.length + ")"
                        font.pixelSize: 12
                        font.weight: Font.Medium
                        color: Theme.text
                        elide: Text.ElideRight
                    }
                }

                Row {
                    id: vaultActions

                    anchors.right: parent.right
                    anchors.rightMargin: 6
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 6

                    Rectangle {
                        visible: root.vaultItems.length > 0
                        height: 24
                        width: vpRow.implicitWidth + 16
                        radius: 12
                        color: vaultPlayMouse.pressed
                            ? Qt.darker(Theme.accent, 1.15)
                            : (vaultPlayMouse.containsMouse ? Qt.lighter(Theme.accent, 1.08) : Theme.accent)
                        scale: vaultPlayMouse.pressed && !root.reducedMotion ? 0.96 : 1
                        Behavior on scale { enabled: !root.reducedMotion; NumberAnimation { duration: 90 } }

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
                            id: vaultPlayMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                Sfx.tap("click");
                                root.vaultPlayAll(false);
                            }
                        }
                    }

                    Rectangle {
                        visible: root.vaultItems.length > 0
                        width: 24
                        height: 24
                        radius: 12
                        color: Qt.alpha(Theme.text, vaultShufMouse.containsMouse ? 0.16 : 0.09)
                        border.width: 1
                        border.color: Qt.alpha(Theme.text, 0.10)

                        Icon {
                            anchors.centerIn: parent
                            text: "shuffle"
                            font.pixelSize: 14
                            color: Theme.text
                        }

                        MouseArea {
                            id: vaultShufMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                Sfx.tap("click");
                                root.vaultPlayAll(true);
                            }
                        }
                    }

                    // Refresh vault gems (with busy spin & double-click guard)
                    Rectangle {
                        width: 24
                        height: 24
                        radius: 12
                        color: Qt.alpha(Theme.text, !root.recommendLoading && vaultRefMouse.containsMouse ? 0.16 : 0.07)
                        border.width: 1
                        border.color: Qt.alpha(Theme.text, 0.09)
                        opacity: root.recommendLoading ? 0.85 : 1

                        Icon {
                            id: vaultRefIcon
                            anchors.centerIn: parent
                            text: "refresh"
                            font.pixelSize: 14
                            color: root.recommendLoading || vaultRefMouse.containsMouse ? Theme.accent : Theme.subtext

                            RotationAnimation on rotation {
                                from: 0
                                to: 360
                                duration: 900
                                loops: Animation.Infinite
                                running: root.recommendLoading && !root.reducedMotion
                                onRunningChanged: if (!running) vaultRefIcon.rotation = 0
                            }
                        }

                        MouseArea {
                            id: vaultRefMouse
                            anchors.fill: parent
                            enabled: !root.recommendLoading
                            hoverEnabled: true
                            cursorShape: enabled ? Qt.PointingHandCursor : Qt.BusyCursor
                            onClicked: {
                                Sfx.tap("click");
                                root.refreshRecommendRequested();
                            }
                        }
                    }
                }
            }

            // Dismissible inline error banner for Vault when refresh fails
            Rectangle {
                id: vaultErrBanner

                visible: root.showVaultErrBanner
                width: parent.width
                height: 28
                radius: 8
                color: Qt.alpha(Theme.urgent, 0.12)
                border.width: 1
                border.color: Qt.alpha(Theme.urgent, 0.34)

                Icon {
                    id: vErrIco
                    x: 8
                    anchors.verticalCenter: parent.verticalCenter
                    text: "error_outline"
                    font.pixelSize: 14
                    color: Theme.urgent
                }

                Label {
                    anchors.left: vErrIco.right
                    anchors.leftMargin: 6
                    anchors.right: vErrActions.left
                    anchors.rightMargin: 6
                    anchors.verticalCenter: parent.verticalCenter
                    text: root.recommendError
                    font.pixelSize: 11
                    color: Theme.urgent
                    elide: Text.ElideRight
                }

                Row {
                    id: vErrActions
                    anchors.right: parent.right
                    anchors.rightMargin: 4
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 4

                    Rectangle {
                        height: 20
                        width: vRetryLbl.implicitWidth + 12
                        radius: 6
                        color: Qt.alpha(Theme.urgent, vRetryMouse.containsMouse ? 0.26 : 0.16)

                        Label {
                            id: vRetryLbl
                            anchors.centerIn: parent
                            text: "Retry"
                            font.pixelSize: 10
                            font.weight: Font.DemiBold
                            color: Theme.urgent
                        }

                        MouseArea {
                            id: vRetryMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                Sfx.tap("click");
                                root.refreshRecommendRequested();
                            }
                        }
                    }

                    Rectangle {
                        width: 20
                        height: 20
                        radius: 6
                        color: vDismissMouse.containsMouse ? Qt.alpha(Theme.urgent, 0.20) : "transparent"

                        Icon {
                            anchors.centerIn: parent
                            text: "close"
                            font.pixelSize: 12
                            color: Theme.urgent
                        }

                        MouseArea {
                            id: vDismissMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: root._dismissedRecErr = root.recommendError
                        }
                    }
                }
            }

            Item {
                width: parent.width
                height: Math.max(
                    80,
                    root.listHeight - 44 - (vaultErrBanner.visible ? vaultErrBanner.height + 8 : 0)
                )

                TmusSkeleton {
                    visible: root.recommendLoading && root.vaultItems.length === 0
                    width: parent.width
                    mode: "tracks"
                    rowCount: 4
                    compact: root.compact
                    reducedMotion: root.reducedMotion
                }

                Column {
                    anchors.centerIn: parent
                    width: Math.min(parent.width - 32, 420)
                    visible: !root.recommendLoading && root.vaultItems.length === 0
                    spacing: 8

                    Label {
                        width: parent.width
                        horizontalAlignment: Text.AlignHCenter
                        wrapMode: Text.WordWrap
                        text: root.recommendError.length > 0
                            ? root.recommendError
                            : "No cached forgotten gems yet"
                        font.pixelSize: 13
                        color: root.recommendError.length > 0 ? Theme.urgent : Theme.subtext
                    }

                    Rectangle {
                        visible: root.recommendError.length > 0
                        anchors.horizontalCenter: parent.horizontalCenter
                        width: vaultEmptyRetryLbl.implicitWidth + 20
                        height: 28
                        radius: 14
                        color: Qt.alpha(Theme.accent, vaultEmptyRetryMouse.containsMouse ? 0.24 : 0.16)
                        border.width: 1
                        border.color: Qt.alpha(Theme.accent, 0.35)

                        Label {
                            id: vaultEmptyRetryLbl
                            anchors.centerIn: parent
                            text: "Retry"
                            font.pixelSize: 11
                            font.weight: Font.DemiBold
                            color: Theme.accent
                        }

                        MouseArea {
                            id: vaultEmptyRetryMouse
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

                // Subtle top & bottom scroll edge hairlines
                Rectangle {
                    anchors.top: parent.top
                    width: parent.width
                    height: 1
                    z: 3
                    color: Qt.alpha(Theme.text, 0.10)
                    opacity: vaultList.visible && vaultList.count > 0 && !vaultList.atYBeginning ? 1 : 0
                    Behavior on opacity {
                        enabled: !root.reducedMotion
                        NumberAnimation { duration: 140 }
                    }
                }
                Rectangle {
                    anchors.bottom: parent.bottom
                    width: parent.width
                    height: 1
                    z: 3
                    color: Qt.alpha(Theme.text, 0.10)
                    opacity: vaultList.visible && vaultList.count > 0 && !vaultList.atYEnd ? 1 : 0
                    Behavior on opacity {
                        enabled: !root.reducedMotion
                        NumberAnimation { duration: 140 }
                    }
                }

                ListView {
                    id: vaultList

                    anchors.fill: parent
                    anchors.rightMargin: vaultBar.policy === QQC.ScrollBar.AlwaysOn ? 8 : 0
                    visible: root.vaultItems.length > 0
                    clip: true
                    spacing: 2
                    cacheBuffer: 400
                    boundsBehavior: Flickable.StopAtBounds
                    model: root.vaultItems.length

                    onVisibleChanged: if (visible) root.applyPendingScrolls()
                    onHeightChanged: root.applyPendingScrolls()
                    onContentHeightChanged: root.applyPendingScrolls()
                    onCountChanged: root.applyPendingScrolls()
                    onMovementStarted: root._noteVaultUserScroll()
                    onContentYChanged: {
                        if (!root._restoringScroll && root._vaultUserScrolling() && visible && count > 0 && height > 0 && contentHeight > 0)
                            root._setCached("vault", contentY - originY);
                    }

                    WheelHandler {
                        target: null
                        onWheel: event => {
                            root._noteVaultUserScroll();
                            event.accepted = false;
                        }
                    }

                    QQC.ScrollBar.vertical: QQC.ScrollBar {
                        id: vaultBar
                        parent: vaultList.parent
                        z: 2
                        x: vaultList.parent.width - width
                        y: 4
                        height: vaultList.height - 8
                        width: 6
                        policy: vaultList.contentHeight > vaultList.height ? QQC.ScrollBar.AlwaysOn : QQC.ScrollBar.AlwaysOff
                        opacity: hovered || pressed || root._vaultUserScrolling() ? 0.72 : 0
                        Behavior on opacity {
                            enabled: !root.reducedMotion
                            NumberAnimation { duration: 150 }
                        }
                        onPressedChanged: if (pressed) root._noteVaultUserScroll()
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
                        showProviderBadge: root.activeSource === ""
                        showArtistAction: true
                        reasonTag: (rec.reason && String(rec.reason).length > 0) ? String(rec.reason) : "Cached offline"
                        rating: { void root.ratingsVersion; return Tmus.ratingOf(tr?.id); }

                        onHovered: (item, x, y) => root.rowHovered(item, x, y, index)
                        onRowSelected: root.rowSelected(index)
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
