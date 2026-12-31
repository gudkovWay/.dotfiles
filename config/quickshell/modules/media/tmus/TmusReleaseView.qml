import QtQuick
import QtQuick.Controls as QQC
import Quickshell.Widgets
import qs.config
import qs.components
import qs.services

// Upgraded Release / Playlist Detail View:
// Ambient hero card matching TmusArtistProfile craft, 2x2 track cover mosaic / Liked Music gradient badge,
// balanced inline action pill row (Play All | Shuffle | Radio | Filter | Copy Link), local filter, reliable scroll restore.
Item {
    id: root

    property var meta: null // ArtistRelease or Playlist object
    property string fallbackArtistName: ""
    property var tracks: []
    property bool loading: false
    property bool refreshing: false
    property bool loadingMore: false
    property bool hasMore: false
    property string errorText: ""
    property int cursor: 0
    property bool compact: false
    property bool reducedMotion: false
    property string playingTrackId: ""
    property bool isPlayingAudio: false
    property int ratingsVersion: 0
    property real listHeight: 320
    property bool localFilterOpen: false
    property string localFilterText: ""
    property bool editablePlaylist: false

    signal playAll(bool shuffle)
    signal startRadio()
    signal copyLinkClicked()
    signal filterToggleClicked()
    signal refreshRequested()
    signal artistClicked()
    signal trackActivated(int origIndex, int displayIndex)
    signal rowSelected(int displayIndex)
    signal trackArtist(var track)
    signal trackArtistRef(var track, var refObj)
    signal trackQueueNext(var track)
    signal trackRadio(var track)
    signal trackLike(var track)
    signal trackContextMenu(var track, int displayIndex, int origIndex, real gx, real gy)
    signal loadMore()
    signal rowHovered(Item item, real x, real y, int index)
    signal retryRequested()

    readonly property string artUrl: meta?.art_url ?? ""
    readonly property string titleText: meta?.title ?? "Release"
    readonly property string rawMetaId: {
        const id = meta?.id;
        if (!id) return "";
        return typeof id === "string" ? id.split(":").pop() : (id.id ?? "");
    }
    readonly property bool isLikedMusic: rawMetaId === "LM"
        || rawMetaId === "liked"
        || /^liked\s+(music|songs|tracks)$/i.test(titleText.trim())
    readonly property bool hasMixedProviders: {
        const list = tracks ?? [];
        let firstProv = "";
        for (let i = 0; i < list.length; ++i) {
            const prov = Tmus.providerOf(list[i]);
            if (!prov)
                continue;
            if (!firstProv)
                firstProv = prov;
            else if (prov !== firstProv)
                return true;
        }
        return false;
    }
    readonly property bool hasPlayableTracks: (!loading || refreshing) && tracks && tracks.length > 0

    readonly property string displayArtistName: {
        if (fallbackArtistName && fallbackArtistName.trim().length > 0)
            return fallbackArtistName.trim();
        if (meta?.artist && String(meta.artist).trim().length > 0)
            return String(meta.artist).trim();
        if (meta?.artists) {
            if (typeof meta.artists === "string" && meta.artists.trim().length > 0)
                return meta.artists.trim();
            if (Array.isArray(meta.artists) && meta.artists.length > 0)
                return String(meta.artists[0] ?? "").trim();
        }
        const first = (tracks && tracks.length > 0) ? (tracks[0]?.track || tracks[0]) : null;
        const fa = first?.artists;
        if (typeof fa === "string" && fa.trim().length > 0)
            return fa.split(",")[0].trim();
        if (Array.isArray(fa) && fa.length > 0)
            return String(fa[0] ?? "").trim();
        return "";
    }

    // Pure binding: collect up to 4 unique track cover URLs for 2x2 mosaic when playlist lacks own artwork
    readonly property var mosaicUrls: {
        if (artUrl.length > 0)
            return [];
        const list = tracks ?? [];
        const seen = {};
        const out = [];
        for (let i = 0; i < list.length && out.length < 4; ++i) {
            const tr = list[i]?.track || list[i];
            const u = tr?.art_url ?? tr?.art ?? "";
            if (u && !seen[u]) {
                seen[u] = true;
                out.push(u);
            }
        }
        return out;
    }

    readonly property string backdropUrl: artUrl.length > 0 ? artUrl : (mosaicUrls.length > 0 ? mosaicUrls[0] : "")

    readonly property string kindText: {
        const k = (meta?.kind ? String(meta.kind) : "playlist").toLowerCase();
        if (k === "ep") return "EP";
        return k.charAt(0).toUpperCase() + k.slice(1);
    }

    readonly property string totalDurationText: {
        const list = tracks ?? [];
        let secs = 0;
        for (let i = 0; i < list.length; ++i) {
            const tr = list[i]?.track || list[i];
            const d = tr?.duration;
            if (typeof d === "number") secs += d;
            else if (d && typeof d === "object" && d.secs) secs += d.secs;
        }
        if (secs <= 0) return "";
        const h = Math.floor(secs / 3600);
        const m = Math.floor((secs % 3600) / 60);
        const base = h > 0 ? (h + "h " + m + "m") : (m + " min");
        return hasMore ? (base + "+") : base;
    }

    readonly property string metaLine: {
        const parts = [];
        if (meta?.year) parts.push(String(meta.year));
        const count = tracks && tracks.length > 0 ? tracks.length : (meta?.track_count ?? 0);
        if (count > 0) parts.push(count + (hasMore ? "+" : "") + " tracks");
        if (totalDurationText.length > 0) parts.push(totalDurationText);
        return parts.join(" · ");
    }

    // Filtered view mapping: [{ track, origIndex }]
    readonly property var displayedRows: {
        const list = tracks ?? [];
        const q = localFilterOpen ? localFilterText.trim().toLowerCase() : "";
        const out = [];
        for (let i = 0; i < list.length; ++i) {
            const tr = list[i]?.track || list[i] || ({});
            if (q.length > 0) {
                const hay = (String(tr.title || "") + " " + String(Array.isArray(tr.artists) ? tr.artists.join(" ") : (tr.artists || ""))).toLowerCase();
                if (!hay.includes(q))
                    continue;
            }
            out.push({ track: tr, origIndex: i });
        }
        return out;
    }

    readonly property int numberWidth: Math.max(22, String(Math.max(1, tracks ? tracks.length : 1)).length * 9 + 4)

    property real pendingScrollOffset: -1
    property bool _restoringScroll: false
    property int _restoreLoadMoreAttempts: 0
    property bool _restoreLoadMoreQueued: false
    readonly property int _maxRestoreLoadMoreAttempts: 8

    Timer {
        id: userScrollTimer
        interval: 380
    }

    function noteUserScroll() {
        if (_restoringScroll)
            return;
        pendingScrollOffset = -1;
        _restoreLoadMoreAttempts = 0;
        _restoreLoadMoreQueued = false;
        userScrollTimer.restart();
    }

    function resetScroll() {
        _restoringScroll = true;
        try {
            pendingScrollOffset = -1;
            _restoreLoadMoreAttempts = 0;
            _restoreLoadMoreQueued = false;
            releaseList.contentY = releaseList.originY;
        } finally {
            _restoringScroll = false;
        }
    }

    function fetchMosaicArt() {
        const urls = mosaicUrls;
        for (let i = 0; i < urls.length; ++i)
            Art.fetch(urls[i]);
    }

    function maybeTriggerShortPageLoadMore() {
        if (!root.visible || !releaseList.visible || releaseList.count <= 0 || releaseList.height <= 0)
            return;
        if (!root.localFilterOpen && root.hasMore && !root.loading && !root.loadingMore
                && (releaseList.atYEnd || releaseList.contentHeight <= releaseList.height)) {
            Qt.callLater(() => {
                if (root.visible && releaseList.visible && releaseList.count > 0 && !root.localFilterOpen
                        && root.hasMore && !root.loading && !root.loadingMore
                        && (releaseList.atYEnd || releaseList.contentHeight <= releaseList.height)) {
                    root.loadMore();
                }
            });
        }
    }

    function visibleCount() {
        return displayedRows.length;
    }

    function trackAtCursor(idx) {
        const row = displayedRows[idx];
        return row ? row.track : null;
    }

    function origIndexAtCursor(idx) {
        const row = displayedRows[idx];
        return row ? row.origIndex : idx;
    }

    function cursorVisualY() {
        const it = releaseList.itemAtIndex(cursor);
        if (!it) return 150;
        const p = it.mapToItem(root, 0, it.height);
        return p.y;
    }

    function positionAtCursor() {
        pendingScrollOffset = -1;
        _restoreLoadMoreAttempts = 0;
        _restoreLoadMoreQueued = false;
        if (cursor >= 0 && cursor < releaseList.count) {
            releaseList.positionViewAtIndex(cursor, ListView.Contain);
            if (hasMore && !localFilterOpen && cursor >= displayedRows.length - 3)
                root.loadMore();
        }
    }

    function currentScrollOffset() {
        if (pendingScrollOffset >= 0)
            return pendingScrollOffset;
        return Math.max(0, releaseList.contentY - releaseList.originY);
    }

    function applyPendingScroll() {
        if (pendingScrollOffset < 0 || !root.visible || _restoringScroll)
            return;
        if (!releaseList.visible) {
            if (!loading && !loadingMore && displayedRows.length === 0) {
                pendingScrollOffset = -1;
                _restoreLoadMoreAttempts = 0;
                _restoreLoadMoreQueued = false;
            }
            return;
        }
        if (releaseList.count <= 0) {
            if (!loading && !loadingMore) {
                pendingScrollOffset = -1;
                _restoreLoadMoreAttempts = 0;
                _restoreLoadMoreQueued = false;
            }
            return;
        }
        if (releaseList.height <= 0 || releaseList.contentHeight <= 0)
            return;
        const rowStep = (root.compact ? 46 : 58) + (root.compact ? 2 : 4);
        const estContentH = Math.max(0, releaseList.count * rowStep - (root.compact ? 2 : 4));
        const targetH = pendingScrollOffset + releaseList.height;
        const neededLoadedH = pendingScrollOffset > 0
            ? Math.min(estContentH, targetH)
            : 0;
        if (pendingScrollOffset > 0 && ((releaseList.contentHeight <= releaseList.height && estContentH > releaseList.height)
                || releaseList.contentHeight + 4 < neededLoadedH))
            return;

        // Deep pagination guard: if saved offset lies past currently loaded pages, wait/fetch next page before clamping
        if (pendingScrollOffset > 0 && releaseList.contentHeight + 4 < targetH) {
            if (root.loading || root.loadingMore)
                return;
            if (root.hasMore && !root.localFilterOpen && root.errorText.length === 0
                    && root._restoreLoadMoreAttempts < root._maxRestoreLoadMoreAttempts) {
                if (!root._restoreLoadMoreQueued) {
                    root._restoreLoadMoreQueued = true;
                    root._restoreLoadMoreAttempts++;
                    Qt.callLater(() => {
                        root._restoreLoadMoreQueued = false;
                        if (root.pendingScrollOffset >= 0 && root.visible && root.hasMore
                                && !root.loading && !root.loadingMore && !root.localFilterOpen) {
                            root.loadMore();
                        }
                    });
                }
                return;
            }
        }

        _restoringScroll = true;
        try {
            const maxOff = Math.max(0, releaseList.contentHeight - releaseList.height);
            releaseList.contentY = releaseList.originY + Math.min(pendingScrollOffset, maxOff);
            pendingScrollOffset = -1;
            _restoreLoadMoreAttempts = 0;
            _restoreLoadMoreQueued = false;
        } finally {
            _restoringScroll = false;
        }
    }

    function restoreScrollOffset(offset) {
        pendingScrollOffset = Math.max(0, offset || 0);
        _restoreLoadMoreAttempts = 0;
        _restoreLoadMoreQueued = false;
        applyPendingScroll();
        Qt.callLater(applyPendingScroll);
    }

    onVisibleChanged: if (visible) Qt.callLater(applyPendingScroll)
    onLoadingChanged: if (!loading && pendingScrollOffset >= 0) Qt.callLater(applyPendingScroll)
    onLoadingMoreChanged: if (!loadingMore && pendingScrollOffset >= 0) Qt.callLater(applyPendingScroll)
    onHasMoreChanged: if (!hasMore && pendingScrollOffset >= 0) Qt.callLater(applyPendingScroll)
    onErrorTextChanged: if (errorText.length > 0 && pendingScrollOffset >= 0) Qt.callLater(applyPendingScroll)
    onArtUrlChanged: if (artUrl) Art.fetch(artUrl)
    onMosaicUrlsChanged: fetchMosaicArt()
    Component.onCompleted: {
        if (artUrl) Art.fetch(artUrl);
        fetchMosaicArt();
    }

    implicitHeight: col.implicitHeight

    Column {
        id: col

        width: parent.width
        spacing: root.compact ? 8 : 10

        // Frameless Release / Playlist Header (!compact) | Ambient Hero Card (compact)
        ClippingRectangle {
            id: relHeroCard

            width: parent.width
            height: root.compact ? 94 : 108
            radius: root.compact ? 12 : 0
            color: root.compact ? Qt.alpha(Theme.surface, 0.92) : "transparent"

            // Subtle cover texture wash (compact only)
            Image {
                anchors.fill: parent
                visible: root.compact && root.backdropUrl.length > 0
                source: Art.local(root.backdropUrl)
                fillMode: Image.PreserveAspectCrop
                opacity: status === Image.Ready ? 0.14 : 0
                Behavior on opacity {
                    enabled: !root.reducedMotion
                    NumberAnimation { duration: 240 }
                }
            }

            // Diagonal ambient gradient wash (compact only)
            Rectangle {
                visible: root.compact
                anchors.fill: parent
                gradient: Gradient {
                    orientation: Gradient.Horizontal
                    GradientStop { position: 0.0; color: Qt.alpha(root.isLikedMusic ? "#ff5c8a" : Theme.accent, 0.22) }
                    GradientStop { position: 0.55; color: Qt.alpha(Theme.accent, 0.07) }
                    GradientStop { position: 1.0; color: Qt.alpha(Theme.bg, 0.05) }
                }
            }

            // Explicit relHeroCard.radius optical hairline (compact only)
            Rectangle {
                visible: root.compact
                anchors.fill: parent
                radius: relHeroCard.radius
                color: "transparent"
                border.width: 1
                border.color: Qt.alpha(Theme.text, 0.10)
            }

            // Smart Cover Tile (Cover | 2x2 Mosaic | Fallback Gradient Icon while loading/failed)
            ClippingRectangle {
                id: relCover

                readonly property int sz: root.compact ? 56 : 78
                readonly property bool mosaicMode: root.artUrl.length === 0 && root.mosaicUrls.length >= 2

                x: root.compact ? 12 : 0
                anchors.verticalCenter: parent.verticalCenter
                width: sz
                height: sz
                radius: root.compact ? 10 : 14
                color: Qt.alpha(Theme.bg, 0.65)

                // Always-ready gradient + icon fallback underneath while art loads or fails
                Rectangle {
                    anchors.fill: parent
                    visible: !relCover.mosaicMode
                        ? singleCoverImg.status !== Image.Ready
                        : true
                    gradient: Gradient {
                        orientation: Gradient.Vertical
                        GradientStop { position: 0.0; color: root.isLikedMusic ? Qt.alpha("#ff5c8a", 0.72) : Qt.alpha(Theme.accent, 0.28) }
                        GradientStop { position: 1.0; color: root.isLikedMusic ? Qt.alpha("#6c5ce7", 0.78) : Qt.alpha(Theme.surface, 0.92) }
                    }

                    Icon {
                        anchors.centerIn: parent
                        visible: !relCover.mosaicMode
                        text: root.isLikedMusic ? "favorite" : (root.kindText === "Album" || root.kindText === "Single" || root.kindText === "EP" ? "album" : "queue_music")
                        font.pixelSize: root.compact ? 26 : 34
                        fill: 1
                        color: root.isLikedMusic ? "#ffffff" : Theme.accent
                    }
                }

                // Single cover image (meta.art_url OR 1-track mosaic)
                Image {
                    id: singleCoverImg
                    anchors.fill: parent
                    visible: root.artUrl.length > 0 || root.mosaicUrls.length === 1
                    source: Art.local(root.artUrl.length > 0 ? root.artUrl : (root.mosaicUrls[0] ?? ""))
                    sourceSize.width: 160
                    sourceSize.height: 160
                    fillMode: Image.PreserveAspectCrop
                    opacity: status === Image.Ready ? 1 : 0
                    Behavior on opacity {
                        enabled: !root.reducedMotion
                        NumberAnimation { duration: 180 }
                    }
                }

                // 2x2 Cover Mosaic from up to 4 unique track covers
                Grid {
                    id: mosaicGrid
                    anchors.fill: parent
                    visible: relCover.mosaicMode
                    columns: 2
                    rows: 2
                    spacing: 1

                    Repeater {
                        model: 4
                        Rectangle {
                            required property int index
                            readonly property string url: root.mosaicUrls[index % Math.max(1, root.mosaicUrls.length)] ?? ""
                            width: (relCover.width - 1) / 2
                            height: (relCover.height - 1) / 2
                            color: "transparent"

                            Image {
                                anchors.fill: parent
                                source: Art.local(parent.url)
                                sourceSize.width: 80
                                sourceSize.height: 80
                                fillMode: Image.PreserveAspectCrop
                                opacity: status === Image.Ready ? 1 : 0
                                Behavior on opacity {
                                    enabled: !root.reducedMotion
                                    NumberAnimation { duration: 180 }
                                }
                            }
                        }
                    }
                }

                // Corner heart badge when Liked Music renders a 2x2 mosaic
                Rectangle {
                    visible: root.isLikedMusic && root.mosaicUrls.length >= 1
                    anchors.right: parent.right
                    anchors.bottom: parent.bottom
                    anchors.margins: 4
                    width: 22
                    height: 22
                    radius: 11
                    color: "#ff4d7e"
                    border.width: 1.5
                    border.color: Qt.alpha(Theme.bg, 0.85)

                    Icon {
                        anchors.centerIn: parent
                        text: "favorite"
                        font.pixelSize: 12
                        fill: 1
                        color: "#ffffff"
                    }
                }

                // Explicit relCover.radius hairline ring
                Rectangle {
                    anchors.fill: parent
                    radius: relCover.radius
                    color: "transparent"
                    border.width: 1
                    border.color: Qt.alpha(Theme.text, 0.16)
                }
            }

            // Identity + Meta + Action Pill Row
            Column {
                anchors.left: relCover.right
                anchors.leftMargin: root.compact ? 12 : 18
                anchors.right: parent.right
                anchors.rightMargin: root.compact ? 12 : 0
                anchors.verticalCenter: parent.verticalCenter
                spacing: root.compact ? 5 : 7

                Row {
                    width: parent.width
                    spacing: 8

                    Label {
                        anchors.verticalCenter: parent.verticalCenter
                        width: Math.max(0, Math.min(implicitWidth, parent.width - kindPill.width - 10))
                        text: root.titleText
                        font.pixelSize: root.compact ? 15 : 26
                        font.weight: Font.DemiBold
                        color: Theme.text
                        elide: Text.ElideRight
                    }

                    Rectangle {
                        id: kindPill
                        anchors.verticalCenter: parent.verticalCenter
                        height: 18
                        width: kindLbl.implicitWidth + 10
                        radius: 5
                        color: Qt.alpha(Theme.bg, 0.72)
                        border.width: 1
                        border.color: Qt.alpha(Theme.text, 0.12)

                        Label {
                            id: kindLbl
                            anchors.centerIn: parent
                            text: root.kindText
                            font.pixelSize: 10
                            font.weight: Font.DemiBold
                            color: Theme.subtext
                        }
                    }
                }

                Row {
                    width: parent.width
                    spacing: 6

                    Item {
                        visible: root.displayArtistName.length > 0
                        width: Math.min(parent.width * 0.48, relArtistLbl.implicitWidth)
                        height: 16
                        anchors.verticalCenter: parent.verticalCenter

                        Label {
                            id: relArtistLbl
                            anchors.verticalCenter: parent.verticalCenter
                            width: parent.width
                            text: root.displayArtistName
                            font.pixelSize: 12
                            font.weight: Font.Medium
                            font.underline: relArtistMouse.containsMouse
                            color: relArtistMouse.containsMouse ? Theme.accent : Theme.text
                            elide: Text.ElideRight
                        }

                        MouseArea {
                            id: relArtistMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                Sfx.tap("click");
                                root.artistClicked();
                            }
                        }
                    }

                    Label {
                        visible: root.displayArtistName.length > 0 && root.metaLine.length > 0
                        anchors.verticalCenter: parent.verticalCenter
                        text: "·"
                        font.pixelSize: 12
                        color: Theme.subtext
                    }

                    Label {
                        anchors.verticalCenter: parent.verticalCenter
                        width: Math.max(0, parent.width - (root.displayArtistName.length > 0 ? Math.min(parent.width * 0.48, relArtistLbl.implicitWidth) + 18 : 0))
                        text: root.metaLine
                        font.pixelSize: 12
                        font.weight: Font.Normal
                        color: Theme.subtext
                        elide: Text.ElideRight
                    }
                }

                // Balanced Action Pill Row directly under metadata
                Row {
                    spacing: 6

                    // Primary CTA: Play All
                    TmusHeroPill {
                        primary: true
                        icon: "play_arrow"
                        label: "Play All"
                        enabled: root.hasPlayableTracks
                        compact: root.compact
                        reducedMotion: root.reducedMotion
                        tooltip: "Play all tracks"
                        onClicked: root.playAll(false)
                    }

                    // Shuffle pill
                    TmusHeroPill {
                        icon: "shuffle"
                        label: root.compact ? "" : "Shuffle"
                        enabled: root.hasPlayableTracks
                        compact: root.compact
                        reducedMotion: root.reducedMotion
                        tooltip: "Shuffle tracks"
                        onClicked: root.playAll(true)
                    }

                    // Radio pill
                    TmusHeroPill {
                        icon: "radio"
                        label: root.compact ? "" : "Radio"
                        enabled: root.hasPlayableTracks
                        compact: root.compact
                        reducedMotion: root.reducedMotion
                        tooltip: "Start radio"
                        onClicked: root.startRadio()
                    }

                    // Local Filter toggle pill
                    TmusHeroPill {
                        icon: "filter_list"
                        label: ""
                        active: root.localFilterOpen
                        compact: root.compact
                        reducedMotion: root.reducedMotion
                        tooltip: "Filter tracks (F)"
                        onClicked: root.filterToggleClicked()
                    }

                    // Force-reload tracks from provider (bypasses daemon TTL cache)
                    TmusHeroPill {
                        icon: "refresh"
                        label: ""
                        active: root.refreshing
                        spinning: root.refreshing
                        enabled: !root.refreshing && !root.loading
                        compact: root.compact
                        reducedMotion: root.reducedMotion
                        tooltip: root.refreshing ? "Refreshing…" : "Refresh tracks (Ctrl+R / F5)"
                        onClicked: root.refreshRequested()
                    }

                    // Share YTM/SC Link pill
                    TmusHeroPill {
                        icon: "link"
                        label: ""
                        compact: root.compact
                        reducedMotion: root.reducedMotion
                        tooltip: "Copy link (Y)"
                        onClicked: root.copyLinkClicked()
                    }
                }
            }
        }

        // Tracklist area
        Item {
            width: parent.width
            height: root.listHeight

            TmusSkeleton {
                visible: (!root.tracks || root.tracks.length === 0) && root.loading
                width: parent.width
                mode: "tracks"
                compact: root.compact
                reducedMotion: root.reducedMotion
            }

            Column {
                anchors.centerIn: parent
                visible: root.displayedRows.length === 0 && !root.loading
                spacing: 8

                Label {
                    anchors.horizontalCenter: parent.horizontalCenter
                    width: Math.min(implicitWidth, root.width - 36)
                    horizontalAlignment: Text.AlignHCenter
                    wrapMode: Text.WordWrap
                    text: root.errorText.length > 0
                        ? root.errorText
                        : (root.localFilterOpen && root.localFilterText.trim().length > 0 ? "No matching tracks" : "No tracks in this release")
                    font.pixelSize: 13
                    color: root.errorText.length > 0 ? Theme.urgent : Theme.subtext
                }

                Rectangle {
                    visible: root.errorText.length > 0
                    anchors.horizontalCenter: parent.horizontalCenter
                    width: relRetryLbl.implicitWidth + 22
                    height: 28
                    radius: 14
                    color: Qt.alpha(Theme.accent, relRetryMouse.pressed ? 0.30 : (relRetryMouse.containsMouse ? 0.24 : 0.16))
                    border.width: 1
                    border.color: Qt.alpha(Theme.accent, relRetryMouse.containsMouse ? 0.55 : 0.35)

                    Label {
                        id: relRetryLbl
                        anchors.centerIn: parent
                        text: "Retry"
                        font.pixelSize: 12
                        font.weight: Font.DemiBold
                        color: Theme.accent
                    }

                    MouseArea {
                        id: relRetryMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            Sfx.tap("click");
                            root.retryRequested();
                        }
                    }
                }
            }

            // Scroll edge hairlines
            Rectangle {
                anchors.top: parent.top
                width: parent.width
                height: 1
                z: 3
                color: Qt.alpha(Theme.text, 0.10)
                opacity: releaseList.count > 0 && !releaseList.atYBeginning ? 1 : 0
                Behavior on opacity { enabled: !root.reducedMotion; NumberAnimation { duration: 140 } }
            }
            Rectangle {
                anchors.bottom: parent.bottom
                width: parent.width
                height: 1
                z: 3
                color: Qt.alpha(Theme.text, 0.10)
                opacity: releaseList.count > 0 && !releaseList.atYEnd ? 1 : 0
                Behavior on opacity { enabled: !root.reducedMotion; NumberAnimation { duration: 140 } }
            }

            ListView {
                id: releaseList

                anchors.fill: parent
                anchors.rightMargin: relBar.policy === QQC.ScrollBar.AlwaysOn ? 8 : 0
                visible: root.displayedRows.length > 0
                clip: true
                spacing: root.compact ? 2 : 4
                boundsBehavior: Flickable.StopAtBounds
                model: root.displayedRows.length
                onVisibleChanged: if (visible) root.applyPendingScroll()
                onCountChanged: {
                    root.applyPendingScroll();
                    root.maybeTriggerShortPageLoadMore();
                }
                onHeightChanged: {
                    root.applyPendingScroll();
                    root.maybeTriggerShortPageLoadMore();
                }
                onContentHeightChanged: {
                    root.applyPendingScroll();
                    root.maybeTriggerShortPageLoadMore();
                }
                onAtYEndChanged: {
                    if (atYEnd)
                        root.maybeTriggerShortPageLoadMore();
                }
                onMovementStarted: root.noteUserScroll()

                WheelHandler {
                    target: null
                    onWheel: event => {
                        root.noteUserScroll();
                        event.accepted = false;
                    }
                }

                QQC.ScrollBar.vertical: QQC.ScrollBar {
                    id: relBar
                    parent: releaseList.parent
                    z: 2
                    x: releaseList.parent.width - width
                    y: 4
                    height: releaseList.height - 8
                    width: 6
                    policy: releaseList.contentHeight > releaseList.height ? QQC.ScrollBar.AlwaysOn : QQC.ScrollBar.AlwaysOff
                    opacity: hovered || pressed || releaseList.moving || userScrollTimer.running ? 0.72 : 0
                    Behavior on opacity { enabled: !root.reducedMotion; NumberAnimation { duration: 150 } }
                    onPressedChanged: if (pressed) root.noteUserScroll()
                    background: null
                    contentItem: Rectangle {
                        implicitWidth: 4
                        radius: 2
                        color: relBar.pressed ? Theme.accent : Qt.alpha(Theme.subtext, relBar.hovered ? 0.75 : 0.48)
                    }
                }

                delegate: TmusTrackRow {
                    required property int index
                    readonly property var rowObj: root.displayedRows[index] ?? ({ track: ({}), origIndex: index })
                    readonly property var tr: rowObj.track
                    readonly property string tKey: Tmus.keyOf(tr?.id)

                    width: releaseList.width
                    rowHeight: root.compact ? 46 : 58
                    numberWidth: root.numberWidth
                    entry: tr
                    rowIndex: rowObj.origIndex
                    selected: index === root.cursor
                    playing: root.playingTrackId.length > 0 && tKey === root.playingTrackId
                    isPlayingAudio: root.isPlayingAudio
                    compact: root.compact
                    reducedMotion: root.reducedMotion
                    rateable: true
                    showProviderBadge: root.isLikedMusic || root.hasMixedProviders
                    showArtistAction: true
                    rating: { void root.ratingsVersion; return Tmus.ratingOf(tr?.id); }

                    onHovered: (item, x, y) => root.rowHovered(item, x, y, index)
                    onRowSelected: root.rowSelected(index)
                    onActivated: root.trackActivated(rowObj.origIndex, index)
                    onArtistClicked: root.trackArtist(tr)
                    onArtistRefClicked: refObj => root.trackArtistRef(tr, refObj)
                    onQueueNextClicked: root.trackQueueNext(tr)
                    onRadioClicked: root.trackRadio(tr)
                    onLikeClicked: root.trackLike(tr)
                    onContextMenuRequested: (lx, ly) => {
                        const p = mapToItem(root, lx, ly);
                        root.trackContextMenu(tr, index, rowObj.origIndex, p.x, p.y);
                    }
                }

                footer: Item {
                    readonly property bool showBtn: root.hasMore && !root.loadingMore && !root.localFilterOpen
                    width: releaseList.width
                    height: root.loadingMore || showBtn ? 36 : 0
                    visible: root.loadingMore || showBtn

                    Label {
                        visible: root.loadingMore
                        anchors.centerIn: parent
                        text: "Loading next tracks…"
                        font.pixelSize: 12
                        color: Theme.subtext
                    }

                    Rectangle {
                        visible: parent.showBtn
                        anchors.centerIn: parent
                        height: 24
                        width: relMoreLbl.implicitWidth + 18
                        radius: 12
                        color: Qt.alpha(Theme.text, relMoreMouse.containsMouse ? 0.14 : 0.07)
                        border.width: 1
                        border.color: Qt.alpha(Theme.text, 0.12)

                        Label {
                            id: relMoreLbl
                            anchors.centerIn: parent
                            text: "Load more tracks"
                            font.pixelSize: 11
                            font.weight: Font.Medium
                            color: Theme.subtext
                        }

                        MouseArea {
                            id: relMoreMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                Sfx.tap("click");
                                root.loadMore();
                            }
                        }
                    }
                }
            }
        }
    }
}
