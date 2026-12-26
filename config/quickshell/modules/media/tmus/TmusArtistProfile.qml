import QtQuick
import QtQuick.Controls as QQC
import Quickshell.Widgets
import qs.config
import qs.components
import qs.services

// Upgraded Artist Profile View:
// - Cross-provider bridge pill ("On SC ↗" / "On YTM ↗") + Local Filter + Share Link in Hero
// - Provider-adaptive sub-tabs: YTM (Top Tracks | Releases | Related) vs SC (Tracks | Reposts & Likes | Releases | Related)
// - Dynamic YTM/SC Releases kind filter chips (only non-empty kinds with counts)
// - Reliable scroll restore across all 4 sub-views, auto-hide scrollbars + edge hairlines on all tabs
Item {
    id: root

    property var profile: null
    property bool loading: false
    property bool loadingMore: false
    property string errorText: ""
    property int subTab: 0
    property int cursor: 0
    property bool compact: false
    property bool reducedMotion: false
    property string playingTrackId: ""
    property bool isPlayingAudio: false
    property int ratingsVersion: 0
    property real listHeight: 300
    property bool localFilterOpen: false
    property string localFilterText: ""

    // SoundCloud artist feed state (passed from TmusView)
    property var scFeedTracks: []
    property string scFeedKind: "reposts" // "reposts" | "likes"
    property bool scFeedLoading: false
    property string scFeedError: ""

    // Releases kind sub-filter: "all" | "album" | "single" | "playlist" (bound from TmusView frame state)
    property string releaseKindFilter: "all"

    signal subTabSelected(int tab)
    signal scFeedKindSelected(string kind)
    signal scFeedRetryRequested()
    signal releaseKindFilterSelected(string kind)
    signal filterToggleClicked()
    signal playAll(bool shuffle)
    signal startRadio()
    signal crossProviderClicked()
    signal copyLinkClicked()
    signal trackActivated(int origIndex, int displayIndex)
    signal feedTrackActivated(int index)
    signal rowSelected(int displayIndex)
    signal trackArtist(var track)
    signal trackArtistRef(var track, var refObj)
    signal trackQueueNext(var track)
    signal trackRadio(var track)
    signal trackLike(var track)
    signal trackContextMenu(var track, int displayIndex, int origIndex, real gx, real gy)
    signal releaseActivated(var release, int index)
    signal relatedActivated(var artist, int index)
    signal loadMore()
    signal rowHovered(Item item, real x, real y, int index)
    signal retryRequested()

    readonly property int effectiveSubTab: Math.max(0, Math.min(subTab, tabCount - 1))

    readonly property string artistProvider: profile?.id?.provider ?? ""
    readonly property bool isSoundCloud: artistProvider === "soundcloud"
    readonly property string providerTag: artistProvider === "ytmusic" ? "YTM" : artistProvider === "soundcloud" ? "SC" : ""
    readonly property color providerColor: artistProvider === "ytmusic"
        ? (Theme.light ? "#c92a2a" : "#ff5c5c")
        : artistProvider === "soundcloud"
            ? (Theme.light ? "#c2410c" : "#ff8533")
            : Theme.subtext
    readonly property bool narrowHero: compact || width < 520
    readonly property string otherProviderTag: isSoundCloud
        ? (narrowHero ? "YTM↗" : "On YTM ↗")
        : (narrowHero ? "SC↗" : "On SC ↗")
    readonly property color otherProviderColor: isSoundCloud
        ? (Theme.light ? "#c92a2a" : "#ff5c5c")
        : (Theme.light ? "#c2410c" : "#ff8533")

    // Tab semantic indices (adaptive: YTM has 3 tabs, SC has 4 tabs!)
    readonly property int tabCount: isSoundCloud ? 4 : 3
    readonly property int tabTracks: 0
    readonly property int tabScFeed: isSoundCloud ? 1 : -1
    readonly property int tabReleases: isSoundCloud ? 2 : 1
    readonly property int tabRelated: isSoundCloud ? 3 : 2

    readonly property var topTracks: profile?.top_tracks ?? []
    readonly property var allReleases: profile?.releases ?? []
    readonly property var relatedArtists: profile?.related_artists ?? []
    readonly property bool hasMoreTracks: !!(profile?.tracks_next)
    readonly property bool hasPlayableTracks: !loading && topTracks.length > 0
    readonly property int gridColumns: compact ? 1 : 2
    readonly property string avatarUrl: profile?.avatar_url ?? ""
    readonly property string bannerUrl: profile?.banner_url ?? ""
    readonly property string descriptionText: String(profile?.description ?? "").replace(/\s+/g, " ").trim()
    readonly property string subtitleText: {
        const sub = String(profile?.subtitle ?? "").trim();
        if (sub.length > 0) return sub;
        return descriptionText;
    }
    readonly property int numberWidth: Math.max(22, String(Math.max(1, topTracks.length)).length * 9 + 4)
    readonly property int scFeedNumberWidth: Math.max(22, String(Math.max(1, scFeedTracks.length)).length * 9 + 4)

    // Dynamically build kind filter chips ONLY for non-empty kinds (with counts)
    readonly property var releaseKindChips: {
        const counts = { album: 0, single: 0, playlist: 0 };
        for (let i = 0; i < allReleases.length; ++i) {
            const k = (allReleases[i]?.kind ?? "album").toString().toLowerCase();
            if (k === "single" || k === "ep") counts.single++;
            else if (k === "playlist") counts.playlist++;
            else counts.album++;
        }
        const present = [];
        if (counts.album > 0) present.push({ id: "album", label: "Albums", count: counts.album });
        if (counts.single > 0) present.push({ id: "single", label: "Singles & EPs", count: counts.single });
        if (counts.playlist > 0) present.push({ id: "playlist", label: "Playlists", count: counts.playlist });
        if (present.length < 2)
            return [];
        return [{ id: "all", label: "All", count: allReleases.length }].concat(present);
    }

    readonly property bool showReleaseFilters: allReleases.length > 6 && releaseKindChips.length >= 3

    readonly property var filteredReleases: {
        if (releaseKindFilter === "all" || !showReleaseFilters)
            return allReleases;
        return allReleases.filter(r => {
            const k = (r?.kind ?? "album").toString().toLowerCase();
            if (releaseKindFilter === "single") return k === "single" || k === "ep";
            return k === releaseKindFilter;
        });
    }

    readonly property var displayedTopTracks: {
        const q = localFilterOpen ? localFilterText.trim().toLowerCase() : "";
        const out = [];
        for (let i = 0; i < topTracks.length; ++i) {
            const tr = topTracks[i] ?? ({});
            if (q.length > 0) {
                const hay = (String(tr.title || "") + " " + String(tr.album || "") + " " + String(Array.isArray(tr.artists) ? tr.artists.join(" ") : (tr.artists || ""))).toLowerCase();
                if (!hay.includes(q)) continue;
            }
            out.push({ track: tr, origIndex: i });
        }
        return out;
    }

    readonly property var tabModel: {
        if (isSoundCloud) {
            return [
                { label: "Tracks", count: topTracks.length + (hasMoreTracks ? "+" : "") },
                { label: compact ? "Reposts" : "Reposts & Likes", count: scFeedTracks.length > 0 ? String(scFeedTracks.length) : "" },
                { label: compact ? "Albums" : "Releases", count: String(allReleases.length) },
                { label: compact ? "Similar" : "Related", count: String(relatedArtists.length) }
            ];
        }
        return [
            { label: "Top Tracks", count: topTracks.length + (hasMoreTracks ? "+" : "") },
            { label: "Releases", count: String(allReleases.length) },
            { label: "Related", count: String(relatedArtists.length) }
        ];
    }

    property real pendingScrollOffset: -1
    property int pendingScrollTab: -1
    property bool _restoringScroll: false

    Timer {
        id: userScrollTimer
        interval: 380
    }

    function _activeViewForTab(t) {
        if (t === tabTracks) return tracksList;
        if (t === tabScFeed) return scFeedList;
        if (t === tabReleases) return releasesGrid;
        return relatedGrid;
    }

    function _isTabLoading(t) {
        if (t === tabScFeed) return scFeedLoading;
        return loading;
    }

    function noteUserScroll() {
        if (_restoringScroll)
            return;
        pendingScrollOffset = -1;
        pendingScrollTab = -1;
        userScrollTimer.restart();
    }

    function resetScroll() {
        _restoringScroll = true;
        try {
            pendingScrollOffset = -1;
            pendingScrollTab = -1;
            tracksList.contentY = tracksList.originY;
            scFeedList.contentY = scFeedList.originY;
            releasesGrid.contentY = releasesGrid.originY;
            relatedGrid.contentY = relatedGrid.originY;
        } finally {
            _restoringScroll = false;
        }
    }

    function maybeTriggerShortPageLoadMore() {
        if (!root.visible || root.effectiveSubTab !== root.tabTracks || !tracksList.visible || tracksList.count <= 0 || tracksList.height <= 0)
            return;
        if (!root.localFilterOpen && root.hasMoreTracks && !root.loading && !root.loadingMore
                && (tracksList.atYEnd || tracksList.contentHeight <= tracksList.height)) {
            Qt.callLater(() => {
                if (root.visible && root.effectiveSubTab === root.tabTracks && tracksList.visible && tracksList.count > 0
                        && !root.localFilterOpen && root.hasMoreTracks && !root.loading && !root.loadingMore
                        && (tracksList.atYEnd || tracksList.contentHeight <= tracksList.height)) {
                    root.loadMore();
                }
            });
        }
    }

    function itemCountForTab(t) {
        if (t === tabTracks) return displayedTopTracks.length;
        if (t === tabScFeed) return scFeedTracks.length;
        if (t === tabReleases) return filteredReleases.length;
        if (t === tabRelated) return relatedArtists.length;
        return 0;
    }

    function currentReleaseAt(idx) {
        return filteredReleases[idx] ?? null;
    }

    function currentTopTrackRowAt(idx) {
        return displayedTopTracks[idx] ?? null;
    }

    function cursorVisualY() {
        const t = effectiveSubTab;
        const view = _activeViewForTab(t);
        const it = view ? view.itemAtIndex(cursor) : null;
        return it ? it.mapToItem(root, 0, it.height).y : 180;
    }

    function positionAtCursor() {
        pendingScrollOffset = -1;
        pendingScrollTab = -1;
        const t = effectiveSubTab;
        if (t === tabTracks && cursor >= 0 && cursor < tracksList.count) {
            tracksList.positionViewAtIndex(cursor, ListView.Contain);
            if (hasMoreTracks && !localFilterOpen && cursor >= displayedTopTracks.length - 3)
                root.loadMore();
        } else if (t === tabScFeed && cursor >= 0 && cursor < scFeedList.count) {
            scFeedList.positionViewAtIndex(cursor, ListView.Contain);
        } else if (t === tabReleases && cursor >= 0 && cursor < releasesGrid.count) {
            releasesGrid.positionViewAtIndex(cursor, GridView.Contain);
        } else if (t === tabRelated && cursor >= 0 && cursor < relatedGrid.count) {
            relatedGrid.positionViewAtIndex(cursor, GridView.Contain);
        }
    }

    function currentScrollOffset() {
        const t = effectiveSubTab;
        if (pendingScrollOffset >= 0 && (pendingScrollTab < 0 || pendingScrollTab === t))
            return pendingScrollOffset;
        const view = _activeViewForTab(t);
        return view ? Math.max(0, view.contentY - view.originY) : 0;
    }

    function applyPendingScroll() {
        if (pendingScrollOffset < 0 || !root.visible || _restoringScroll)
            return;
        const t = effectiveSubTab;
        if (pendingScrollTab >= 0 && pendingScrollTab !== t)
            return;
        const isList = (t === tabTracks || t === tabScFeed);
        const view = _activeViewForTab(t);
        if (!view || !view.visible)
            return;
        if (view.count <= 0) {
            if (!_isTabLoading(t) && !!root.profile) {
                pendingScrollOffset = -1;
                pendingScrollTab = -1;
            }
            return;
        }
        if (view.height <= 0 || view.contentHeight <= 0)
            return;
        const estContentH = isList
            ? Math.max(0, view.count * ((root.compact ? 46 : 52) + 2) - 2)
            : (Math.ceil(view.count / Math.max(1, root.gridColumns)) * view.cellHeight);
        const neededH = pendingScrollOffset > 0
            ? Math.min(estContentH, pendingScrollOffset + view.height)
            : 0;
        if (pendingScrollOffset > 0 && ((view.contentHeight <= view.height && estContentH > view.height)
                || view.contentHeight + 4 < neededH))
            return;
        _restoringScroll = true;
        try {
            const maxOff = Math.max(0, view.contentHeight - view.height);
            view.contentY = view.originY + Math.min(pendingScrollOffset, maxOff);
            pendingScrollOffset = -1;
            pendingScrollTab = -1;
        } finally {
            _restoringScroll = false;
        }
    }

    function restoreScrollOffset(offset, targetTab) {
        pendingScrollTab = (targetTab !== undefined && targetTab !== null) ? targetTab : effectiveSubTab;
        pendingScrollOffset = Math.max(0, offset || 0);
        applyPendingScroll();
        Qt.callLater(applyPendingScroll);
    }

    onVisibleChanged: if (visible) Qt.callLater(applyPendingScroll)
    onSubTabChanged: if (pendingScrollOffset >= 0) Qt.callLater(applyPendingScroll)
    onLoadingChanged: if (!loading && pendingScrollOffset >= 0) Qt.callLater(applyPendingScroll)
    onScFeedLoadingChanged: if (!scFeedLoading && pendingScrollOffset >= 0) Qt.callLater(applyPendingScroll)
    onAvatarUrlChanged: if (avatarUrl) Art.fetch(avatarUrl)
    onBannerUrlChanged: if (bannerUrl) Art.fetch(bannerUrl)
    Component.onCompleted: {
        if (avatarUrl) Art.fetch(avatarUrl);
        if (bannerUrl) Art.fetch(bannerUrl);
    }

    implicitHeight: contentCol.implicitHeight

    Column {
        id: contentCol

        width: parent.width
        spacing: root.compact ? 8 : 10

        TmusSkeleton {
            visible: !root.profile && root.loading
            width: parent.width
            mode: "artist"
            compact: root.compact
            reducedMotion: root.reducedMotion
        }

        Item {
            visible: !root.profile && !root.loading && root.errorText.length > 0
            width: parent.width
            height: root.listHeight + 90

            Column {
                anchors.centerIn: parent
                spacing: 10

                Icon {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: "error_outline"
                    font.pixelSize: 32
                    color: Theme.urgent
                }

                Label {
                    anchors.horizontalCenter: parent.horizontalCenter
                    width: Math.min(implicitWidth, root.width - 40)
                    horizontalAlignment: Text.AlignHCenter
                    wrapMode: Text.Wrap
                    text: /unrecognized subcommand|unknown command/i.test(root.errorText)
                        ? "Artist profiles require updated tmus/tmusd binaries"
                        : root.errorText
                    font.pixelSize: 13
                    color: Theme.subtext
                }

                Rectangle {
                    anchors.horizontalCenter: parent.horizontalCenter
                    width: retryLbl.implicitWidth + 24
                    height: 30
                    radius: 15
                    color: Qt.alpha(Theme.accent, retryMouse.pressed ? 0.30 : (retryMouse.containsMouse ? 0.25 : 0.16))
                    border.width: 1
                    border.color: Qt.alpha(Theme.accent, retryMouse.containsMouse ? 0.55 : 0.4)

                    Label {
                        id: retryLbl
                        anchors.centerIn: parent
                        text: "Retry"
                        font.pixelSize: 12
                        font.weight: Font.DemiBold
                        color: Theme.accent
                    }

                    MouseArea {
                        id: retryMouse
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
        }

        // Artist Hero Header (frameless in !compact, card in compact)
        ClippingRectangle {
            id: heroCard

            visible: !!root.profile
            width: parent.width
            height: root.compact ? 94 : 108
            radius: root.compact ? 12 : 0
            color: root.compact ? Qt.alpha(Theme.surface, 0.92) : "transparent"

            Image {
                anchors.fill: parent
                visible: root.compact && root.bannerUrl.length > 0
                source: Art.local(root.bannerUrl)
                fillMode: Image.PreserveAspectCrop
                opacity: status === Image.Ready ? 0.16 : 0
                Behavior on opacity {
                    enabled: !root.reducedMotion
                    NumberAnimation { duration: 240 }
                }
            }

            Rectangle {
                visible: root.compact
                anchors.fill: parent
                gradient: Gradient {
                    orientation: Gradient.Horizontal
                    GradientStop { position: 0.0; color: Qt.alpha(Theme.accent, 0.22) }
                    GradientStop { position: 0.55; color: Qt.alpha(Theme.accent, 0.07) }
                    GradientStop { position: 1.0; color: Qt.alpha(Theme.bg, 0.05) }
                }
            }

            Rectangle {
                visible: root.compact
                anchors.fill: parent
                radius: heroCard.radius
                color: "transparent"
                border.width: 1
                border.color: Qt.alpha(Theme.text, 0.10)
            }

            ClippingRectangle {
                id: heroAvatar

                readonly property int avSize: root.compact ? 56 : 78

                x: root.compact ? 12 : 0
                anchors.verticalCenter: parent.verticalCenter
                width: avSize
                height: avSize
                radius: avSize / 2
                color: Qt.alpha(Theme.bg, 0.6)

                Icon {
                    anchors.centerIn: parent
                    visible: heroAvImg.status !== Image.Ready
                    text: "person"
                    font.pixelSize: root.compact ? 26 : 32
                    color: Qt.alpha(Theme.subtext, 0.65)
                }

                Image {
                    id: heroAvImg
                    anchors.fill: parent
                    source: Art.local(root.avatarUrl)
                    sourceSize.width: 160
                    sourceSize.height: 160
                    fillMode: Image.PreserveAspectCrop
                    opacity: status === Image.Ready ? 1 : 0
                    Behavior on opacity {
                        enabled: !root.reducedMotion
                        NumberAnimation { duration: 200 }
                    }
                }

                Rectangle {
                    anchors.fill: parent
                    radius: heroAvatar.radius
                    color: "transparent"
                    border.width: 1.5
                    border.color: Qt.alpha(Theme.accent, 0.44)
                }
            }

            Column {
                anchors.left: heroAvatar.right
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
                        width: Math.max(0, Math.min(implicitWidth, parent.width - (heroProvBadge.visible ? heroProvBadge.width + 8 : 0)))
                        text: root.profile?.name ?? ""
                        font.pixelSize: root.compact ? 16 : 26
                        font.weight: Font.DemiBold
                        color: Theme.text
                        elide: Text.ElideRight
                    }

                    Rectangle {
                        id: heroProvBadge
                        visible: root.providerTag.length > 0
                        anchors.verticalCenter: parent.verticalCenter
                        width: heroProvLbl.implicitWidth + 10
                        height: 18
                        radius: 5
                        color: Qt.alpha(Theme.bg, 0.82)
                        border.width: 1
                        border.color: Qt.alpha(root.providerColor, 0.45)

                        Label {
                            id: heroProvLbl
                            anchors.centerIn: parent
                            text: root.providerTag
                            font.pixelSize: 10
                            font.weight: Font.DemiBold
                            color: root.providerColor
                        }
                    }
                }

                Item {
                    visible: root.subtitleText.length > 0
                    width: parent.width
                    height: subMetaLbl.implicitHeight

                    Label {
                        id: subMetaLbl
                        width: parent.width
                        text: root.subtitleText
                        font.pixelSize: 12
                        font.weight: Font.Normal
                        color: Theme.subtext
                        elide: Text.ElideRight
                    }

                    MouseArea {
                        id: bioHover
                        anchors.fill: parent
                        hoverEnabled: true
                        acceptedButtons: Qt.NoButton
                    }

                    QQC.ToolTip {
                        id: bioTip
                        visible: root.descriptionText.length > 0 && bioHover.containsMouse
                        delay: 450
                        timeout: 6000
                        text: root.descriptionText.length > 260
                            ? (root.descriptionText.slice(0, 260) + "…")
                            : root.descriptionText
                        leftPadding: 10
                        rightPadding: 10
                        topPadding: 6
                        bottomPadding: 6

                        contentItem: Label {
                            width: Math.min(implicitWidth, 340)
                            wrapMode: Text.WordWrap
                            text: bioTip.text
                            font.pixelSize: 11
                            font.weight: Font.Normal
                            color: Theme.text
                        }
                        background: Rectangle {
                            radius: 8
                            color: Theme.bg
                            border.width: 1
                            border.color: Qt.alpha(Theme.text, 0.16)
                        }
                    }
                }

                // Action Pills: Play All | Radio | Shuffle | Filter | On SC/YTM ↗ | Copy Link
                Row {
                    width: parent.width
                    clip: true
                    spacing: root.compact ? 5 : 6

                    TmusHeroPill {
                        primary: true
                        icon: "play_arrow"
                        label: root.compact ? "Play" : "Play All"
                        enabled: root.hasPlayableTracks
                        compact: root.compact
                        reducedMotion: root.reducedMotion
                        tooltip: "Play top tracks"
                        onClicked: root.playAll(false)
                    }

                    TmusHeroPill {
                        icon: "radio"
                        label: root.narrowHero ? "" : "Radio"
                        enabled: root.hasPlayableTracks || !!(root.profile?.radio_seed)
                        compact: root.compact
                        reducedMotion: root.reducedMotion
                        tooltip: "Start artist radio"
                        onClicked: root.startRadio()
                    }

                    TmusHeroPill {
                        icon: "shuffle"
                        label: root.narrowHero ? "" : "Shuffle"
                        enabled: root.hasPlayableTracks
                        compact: root.compact
                        reducedMotion: root.reducedMotion
                        tooltip: "Shuffle top tracks"
                        onClicked: root.playAll(true)
                    }

                    // Local Filter toggle pill (Top Tracks tab)
                    TmusHeroPill {
                        visible: root.effectiveSubTab === root.tabTracks
                        icon: "filter_list"
                        label: ""
                        active: root.localFilterOpen
                        compact: root.compact
                        reducedMotion: root.reducedMotion
                        tooltip: "Filter top tracks"
                        onClicked: root.filterToggleClicked()
                    }

                    // Cross-provider Bridge Pill ("On SC ↗" / "SC↗" / "On YTM ↗" / "YTM↗")
                    Rectangle {
                        visible: root.artistProvider.length > 0
                        height: root.compact ? 26 : 29
                        width: bridgeRow.implicitWidth + (root.narrowHero ? 14 : 18)
                        radius: height / 2
                        color: Qt.alpha(Theme.bg, bridgeMouse.pressed ? 0.90 : (bridgeMouse.containsMouse ? 0.80 : 0.56))
                        border.width: 1
                        border.color: Qt.alpha(root.otherProviderColor, bridgeMouse.containsMouse ? 0.72 : 0.45)
                        scale: bridgeMouse.pressed && !root.reducedMotion ? 0.97 : 1
                        Behavior on scale { enabled: !root.reducedMotion; NumberAnimation { duration: 90 } }

                        Row {
                            id: bridgeRow
                            anchors.centerIn: parent
                            spacing: 5

                            Rectangle {
                                anchors.verticalCenter: parent.verticalCenter
                                width: 6
                                height: 6
                                radius: 3
                                color: root.otherProviderColor
                            }

                            Label {
                                anchors.verticalCenter: parent.verticalCenter
                                text: root.otherProviderTag
                                font.pixelSize: 11
                                font.weight: Font.DemiBold
                                color: root.otherProviderColor
                            }
                        }

                        MouseArea {
                            id: bridgeMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                Sfx.tap("click");
                                root.crossProviderClicked();
                            }
                        }

                        QQC.ToolTip {
                            id: bridgeTip
                            visible: bridgeMouse.containsMouse && !bridgeMouse.pressed
                            delay: 450
                            timeout: 3500
                            text: "Open on " + (root.isSoundCloud ? "YouTube Music" : "SoundCloud")
                            leftPadding: 8; rightPadding: 8; topPadding: 4; bottomPadding: 4
                            contentItem: Label { text: bridgeTip.text; font.pixelSize: 11; font.weight: Font.Medium; color: Theme.text }
                            background: Rectangle { radius: 6; color: Theme.bg; border.width: 1; border.color: Qt.alpha(Theme.text, 0.16) }
                        }
                    }

                    // Copy shareable YTM / SC link button
                    TmusHeroPill {
                        icon: "link"
                        label: ""
                        compact: root.compact
                        reducedMotion: root.reducedMotion
                        tooltip: "Copy artist link"
                        onClicked: root.copyLinkClicked()
                    }
                }
            }
        }

        // Provider-Adaptive Segmented Sub-Tab Bar (3 tabs YTM, 4 tabs SoundCloud)
        Rectangle {
            id: subTabBar

            visible: !!root.profile
            width: parent.width
            height: 34
            radius: 10
            color: Qt.alpha(Theme.text, 0.05)
            border.width: 1
            border.color: Qt.alpha(Theme.text, 0.07)

            Rectangle {
                id: subTabPill

                readonly property real segW: (subTabBar.width - 6) / Math.max(1, root.tabCount)

                x: 3 + root.effectiveSubTab * segW
                y: 3
                width: segW
                height: subTabBar.height - 6
                radius: 7
                color: Qt.alpha(Theme.surface, 0.96)
                border.width: 1
                border.color: Qt.alpha(Theme.accent, 0.35)

                Behavior on x {
                    enabled: !root.reducedMotion
                    NumberAnimation {
                        duration: 180
                        easing.type: Easing.BezierSpline
                        easing.bezierCurve: Theme.standard
                    }
                }
                Behavior on width {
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
                    model: root.tabModel

                    Item {
                        required property var modelData
                        required property int index
                        readonly property bool active: index === root.effectiveSubTab

                        width: (subTabBar.width - 6) / Math.max(1, root.tabCount)
                        height: parent.height
                        clip: true

                        Row {
                            anchors.centerIn: parent
                            width: Math.min(implicitWidth, parent.width - 6)
                            spacing: 4

                            Label {
                                anchors.verticalCenter: parent.verticalCenter
                                width: Math.min(implicitWidth, Math.max(0, parent.width - (tabCountPill.visible ? tabCountPill.width + 4 : 0)))
                                text: modelData.label
                                font.pixelSize: root.compact ? 11 : 12
                                font.weight: active ? Font.DemiBold : Font.Medium
                                color: active ? Theme.text : (subTabMouse.containsMouse ? Theme.text : Theme.subtext)
                                elide: Text.ElideRight
                            }

                            Rectangle {
                                id: tabCountPill
                                visible: modelData.count && modelData.count.length > 0
                                anchors.verticalCenter: parent.verticalCenter
                                height: 16
                                width: tabCountLbl.implicitWidth + 8
                                radius: 5
                                color: active ? Qt.alpha(Theme.accent, 0.18) : Qt.alpha(Theme.text, 0.07)

                                Label {
                                    id: tabCountLbl
                                    anchors.centerIn: parent
                                    text: modelData.count
                                    font.pixelSize: 10
                                    font.weight: Font.DemiBold
                                    color: active ? Theme.accent : Theme.subtext
                                }
                            }
                        }

                        MouseArea {
                            id: subTabMouse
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

        // Sub-Tab Content Viewport
        Item {
            visible: !!root.profile
            width: parent.width
            height: root.listHeight

            // TAB: Top Tracks
            Item {
                anchors.fill: parent
                visible: root.effectiveSubTab === root.tabTracks

                Label {
                    anchors.centerIn: parent
                    visible: root.displayedTopTracks.length === 0
                    text: root.localFilterOpen && root.localFilterText.trim().length > 0 ? "No matching tracks" : "No top tracks found"
                    font.pixelSize: 13
                    color: Theme.subtext
                }

                Rectangle {
                    anchors.top: parent.top
                    width: parent.width
                    height: 1
                    z: 3
                    color: Qt.alpha(Theme.text, 0.10)
                    opacity: tracksList.count > 0 && !tracksList.atYBeginning ? 1 : 0
                    Behavior on opacity { enabled: !root.reducedMotion; NumberAnimation { duration: 140 } }
                }
                Rectangle {
                    anchors.bottom: parent.bottom
                    width: parent.width
                    height: 1
                    z: 3
                    color: Qt.alpha(Theme.text, 0.10)
                    opacity: tracksList.count > 0 && !tracksList.atYEnd ? 1 : 0
                    Behavior on opacity { enabled: !root.reducedMotion; NumberAnimation { duration: 140 } }
                }

                ListView {
                    id: tracksList

                    anchors.fill: parent
                    anchors.rightMargin: trackBar.policy === QQC.ScrollBar.AlwaysOn ? 8 : 0
                    clip: true
                    spacing: 2
                    boundsBehavior: Flickable.StopAtBounds
                    model: root.displayedTopTracks.length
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
                        id: trackBar
                        parent: tracksList.parent
                        z: 2
                        x: tracksList.parent.width - width
                        y: 4
                        height: tracksList.height - 8
                        width: 6
                        policy: tracksList.contentHeight > tracksList.height ? QQC.ScrollBar.AlwaysOn : QQC.ScrollBar.AlwaysOff
                        opacity: hovered || pressed || tracksList.moving || userScrollTimer.running ? 0.72 : 0
                        Behavior on opacity { enabled: !root.reducedMotion; NumberAnimation { duration: 150 } }
                        onPressedChanged: if (pressed) root.noteUserScroll()
                        background: null
                        contentItem: Rectangle {
                            implicitWidth: 4
                            radius: 2
                            color: trackBar.pressed ? Theme.accent : Qt.alpha(Theme.subtext, trackBar.hovered ? 0.75 : 0.48)
                        }
                    }

                    delegate: TmusTrackRow {
                        required property int index
                        readonly property var rowObj: root.displayedTopTracks[index] ?? ({ track: ({}), origIndex: index })
                        readonly property var tr: rowObj.track
                        readonly property string tKey: Tmus.keyOf(tr?.id)
                        readonly property bool hasCollab: tr?.artist_refs && tr.artist_refs.length > 1

                        width: tracksList.width
                        rowHeight: root.compact ? 46 : 52
                        numberWidth: root.numberWidth
                        entry: tr
                        rowIndex: rowObj.origIndex
                        selected: root.effectiveSubTab === root.tabTracks && index === root.cursor
                        playing: root.playingTrackId.length > 0 && tKey === root.playingTrackId
                        isPlayingAudio: root.isPlayingAudio
                        compact: root.compact
                        reducedMotion: root.reducedMotion
                        rateable: true
                        showProviderBadge: false
                        showArtistAction: hasCollab
                        subtitleOverride: (!hasCollab && tr.album && tr.album.length > 0) ? tr.album : ""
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
                        readonly property bool showBtn: root.hasMoreTracks && !root.loadingMore && !root.localFilterOpen
                        width: tracksList.width
                        height: root.loadingMore || showBtn ? 36 : 0
                        visible: root.loadingMore || showBtn

                        Label {
                            visible: root.loadingMore
                            anchors.centerIn: parent
                            text: "Loading more tracks…"
                            font.pixelSize: 12
                            color: Theme.subtext
                        }

                        Rectangle {
                            visible: parent.showBtn
                            anchors.centerIn: parent
                            height: 24
                            width: moreTracksLbl.implicitWidth + 18
                            radius: 12
                            color: Qt.alpha(Theme.text, moreTracksMouse.containsMouse ? 0.14 : 0.07)
                            border.width: 1
                            border.color: Qt.alpha(Theme.text, 0.12)

                            Label {
                                id: moreTracksLbl
                                anchors.centerIn: parent
                                text: "Load more tracks"
                                font.pixelSize: 11
                                font.weight: Font.Medium
                                color: Theme.subtext
                            }

                            MouseArea {
                                id: moreTracksMouse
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

            // TAB: SoundCloud Reposts & Likes
            Column {
                anchors.fill: parent
                visible: root.isSoundCloud && root.effectiveSubTab === root.tabScFeed
                spacing: 6

                // Compact Reposts | Likes toggle bar
                Row {
                    spacing: 6

                    Repeater {
                        model: [
                            { kind: "reposts", icon: "repeat", label: "Reposts" },
                            { kind: "likes", icon: "favorite", label: "Likes" }
                        ]

                        Rectangle {
                            required property var modelData
                            readonly property bool active: root.scFeedKind === modelData.kind

                            height: 24
                            width: scChipRow.implicitWidth + 16
                            radius: 7
                            color: active ? Qt.alpha("#ff8533", 0.20) : Qt.alpha(Theme.text, scChipMouse.containsMouse ? 0.10 : 0.05)
                            border.width: 1
                            border.color: active ? Qt.alpha("#ff8533", 0.50) : Qt.alpha(Theme.text, 0.08)

                            Row {
                                id: scChipRow
                                anchors.centerIn: parent
                                spacing: 5

                                Icon {
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: modelData.icon
                                    font.pixelSize: 13
                                    fill: active ? 1 : 0
                                    color: active ? "#ff8533" : Theme.subtext
                                }

                                Label {
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: modelData.label
                                    font.pixelSize: 11
                                    font.weight: active ? Font.DemiBold : Font.Medium
                                    color: active ? "#ff8533" : Theme.subtext
                                }
                            }

                            MouseArea {
                                id: scChipMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    Sfx.tap("click");
                                    root.scFeedKindSelected(modelData.kind);
                                }
                            }
                        }
                    }
                }

                Item {
                    width: parent.width
                    height: Math.max(80, root.listHeight - 30)

                    TmusSkeleton {
                        visible: root.scFeedLoading && root.scFeedTracks.length === 0
                        width: parent.width
                        mode: "tracks"
                        rowCount: 4
                        compact: root.compact
                        reducedMotion: root.reducedMotion
                    }

                    Column {
                        anchors.centerIn: parent
                        visible: !root.scFeedLoading && root.scFeedTracks.length === 0
                        spacing: 8

                        Label {
                            anchors.horizontalCenter: parent.horizontalCenter
                            width: Math.min(implicitWidth, root.width - 36)
                            horizontalAlignment: Text.AlignHCenter
                            wrapMode: Text.WordWrap
                            text: root.scFeedError.length > 0 ? root.scFeedError : ("No " + root.scFeedKind + " found")
                            font.pixelSize: 13
                            color: root.scFeedError.length > 0 ? Theme.urgent : Theme.subtext
                        }

                        Rectangle {
                            visible: root.scFeedError.length > 0
                            anchors.horizontalCenter: parent.horizontalCenter
                            width: scRetryLbl.implicitWidth + 22
                            height: 28
                            radius: 14
                            color: Qt.alpha(Theme.accent, scRetryMouse.pressed ? 0.30 : (scRetryMouse.containsMouse ? 0.24 : 0.16))
                            border.width: 1
                            border.color: Qt.alpha(Theme.accent, scRetryMouse.containsMouse ? 0.55 : 0.35)

                            Label {
                                id: scRetryLbl
                                anchors.centerIn: parent
                                text: "Retry"
                                font.pixelSize: 12
                                font.weight: Font.DemiBold
                                color: Theme.accent
                            }

                            MouseArea {
                                id: scRetryMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    Sfx.tap("click");
                                    root.scFeedRetryRequested();
                                }
                            }
                        }
                    }

                    Rectangle {
                        anchors.top: parent.top
                        width: parent.width
                        height: 1
                        z: 3
                        color: Qt.alpha(Theme.text, 0.10)
                        opacity: scFeedList.count > 0 && !scFeedList.atYBeginning ? 1 : 0
                        Behavior on opacity { enabled: !root.reducedMotion; NumberAnimation { duration: 140 } }
                    }
                    Rectangle {
                        anchors.bottom: parent.bottom
                        width: parent.width
                        height: 1
                        z: 3
                        color: Qt.alpha(Theme.text, 0.10)
                        opacity: scFeedList.count > 0 && !scFeedList.atYEnd ? 1 : 0
                        Behavior on opacity { enabled: !root.reducedMotion; NumberAnimation { duration: 140 } }
                    }

                    ListView {
                        id: scFeedList

                        anchors.fill: parent
                        anchors.rightMargin: scFeedBar.policy === QQC.ScrollBar.AlwaysOn ? 8 : 0
                        visible: root.scFeedTracks.length > 0
                        clip: true
                        spacing: 2
                        boundsBehavior: Flickable.StopAtBounds
                        model: root.scFeedTracks.length
                        onVisibleChanged: if (visible) root.applyPendingScroll()
                        onCountChanged: root.applyPendingScroll()
                        onHeightChanged: root.applyPendingScroll()
                        onContentHeightChanged: root.applyPendingScroll()
                        onMovementStarted: root.noteUserScroll()

                        WheelHandler {
                            target: null
                            onWheel: event => {
                                root.noteUserScroll();
                                event.accepted = false;
                            }
                        }

                        QQC.ScrollBar.vertical: QQC.ScrollBar {
                            id: scFeedBar
                            parent: scFeedList.parent
                            z: 2
                            x: scFeedList.parent.width - width
                            y: 4
                            height: scFeedList.height - 8
                            width: 6
                            policy: scFeedList.contentHeight > scFeedList.height ? QQC.ScrollBar.AlwaysOn : QQC.ScrollBar.AlwaysOff
                            opacity: hovered || pressed || scFeedList.moving || userScrollTimer.running ? 0.72 : 0
                            Behavior on opacity { enabled: !root.reducedMotion; NumberAnimation { duration: 150 } }
                            onPressedChanged: if (pressed) root.noteUserScroll()
                            background: null
                            contentItem: Rectangle {
                                implicitWidth: 4
                                radius: 2
                                color: scFeedBar.pressed ? Theme.accent : Qt.alpha(Theme.subtext, scFeedBar.hovered ? 0.75 : 0.48)
                            }
                        }

                        delegate: TmusTrackRow {
                            required property int index
                            readonly property var tr: root.scFeedTracks[index] ?? ({})
                            readonly property string tKey: Tmus.keyOf(tr?.id)

                            width: scFeedList.width
                            rowHeight: root.compact ? 46 : 52
                            numberWidth: root.scFeedNumberWidth
                            entry: tr
                            rowIndex: index
                            selected: root.effectiveSubTab === root.tabScFeed && index === root.cursor
                            playing: root.playingTrackId.length > 0 && tKey === root.playingTrackId
                            isPlayingAudio: root.isPlayingAudio
                            compact: root.compact
                            reducedMotion: root.reducedMotion
                            rateable: true
                            showProviderBadge: false
                            showArtistAction: true
                            badgeGlyph: root.scFeedKind === "likes" ? "favorite" : "repeat"
                            badgeGlyphColor: "#ff8533"
                            rating: { void root.ratingsVersion; return Tmus.ratingOf(tr?.id); }

                            onHovered: (item, x, y) => root.rowHovered(item, x, y, index)
                            onRowSelected: root.rowSelected(index)
                            onActivated: root.feedTrackActivated(index)
                            onArtistClicked: root.trackArtist(tr)
                            onArtistRefClicked: refObj => root.trackArtistRef(tr, refObj)
                            onQueueNextClicked: root.trackQueueNext(tr)
                            onRadioClicked: root.trackRadio(tr)
                            onLikeClicked: root.trackLike(tr)
                            onContextMenuRequested: (lx, ly) => {
                                const p = mapToItem(root, lx, ly);
                                root.trackContextMenu(tr, index, index, p.x, p.y);
                            }
                        }
                    }
                }
            }

            // TAB: Releases (Albums / Singles / EPs / Playlists) + Dynamic Non-Empty Kind Filter Chips
            Column {
                anchors.fill: parent
                visible: root.effectiveSubTab === root.tabReleases
                spacing: 6

                // Kind filter chips when >6 releases & >=2 non-empty kinds
                Row {
                    visible: root.showReleaseFilters
                    spacing: 6

                    Repeater {
                        model: root.releaseKindChips

                        Rectangle {
                            required property var modelData
                            readonly property bool active: root.releaseKindFilter === modelData.id

                            height: 22
                            width: rfRow.implicitWidth + 14
                            radius: 6
                            color: active ? Qt.alpha(Theme.accent, 0.18) : Qt.alpha(Theme.text, rfMouse.containsMouse ? 0.10 : 0.05)
                            border.width: 1
                            border.color: active ? Qt.alpha(Theme.accent, 0.42) : Qt.alpha(Theme.text, 0.07)

                            Row {
                                id: rfRow
                                anchors.centerIn: parent
                                spacing: 4

                                Label {
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: modelData.label
                                    font.pixelSize: 10
                                    font.weight: active ? Font.DemiBold : Font.Medium
                                    color: active ? Theme.accent : Theme.subtext
                                }

                                Label {
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: String(modelData.count)
                                    font.pixelSize: 9
                                    font.weight: Font.DemiBold
                                    color: active ? Qt.alpha(Theme.accent, 0.85) : Qt.alpha(Theme.subtext, 0.72)
                                }
                            }

                            MouseArea {
                                id: rfMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    Sfx.tap("click");
                                    root.releaseKindFilterSelected(modelData.id);
                                }
                            }
                        }
                    }
                }

                Item {
                    width: parent.width
                    height: root.showReleaseFilters ? Math.max(80, root.listHeight - 28) : root.listHeight

                    Label {
                        anchors.centerIn: parent
                        visible: root.filteredReleases.length === 0
                        text: "No releases found"
                        font.pixelSize: 13
                        color: Theme.subtext
                    }

                    Rectangle {
                        anchors.top: parent.top
                        width: parent.width
                        height: 1
                        z: 3
                        color: Qt.alpha(Theme.text, 0.10)
                        opacity: releasesGrid.count > 0 && !releasesGrid.atYBeginning ? 1 : 0
                        Behavior on opacity { enabled: !root.reducedMotion; NumberAnimation { duration: 140 } }
                    }
                    Rectangle {
                        anchors.bottom: parent.bottom
                        width: parent.width
                        height: 1
                        z: 3
                        color: Qt.alpha(Theme.text, 0.10)
                        opacity: releasesGrid.count > 0 && !releasesGrid.atYEnd ? 1 : 0
                        Behavior on opacity { enabled: !root.reducedMotion; NumberAnimation { duration: 140 } }
                    }

                    GridView {
                        id: releasesGrid

                        anchors.fill: parent
                        anchors.rightMargin: releasesBar.policy === QQC.ScrollBar.AlwaysOn ? 8 : 0
                        clip: true
                        boundsBehavior: Flickable.StopAtBounds
                        cellWidth: Math.floor(width / root.gridColumns)
                        cellHeight: root.compact ? 66 : 74
                        model: root.filteredReleases.length
                        onVisibleChanged: if (visible) root.applyPendingScroll()
                        onCountChanged: root.applyPendingScroll()
                        onHeightChanged: root.applyPendingScroll()
                        onContentHeightChanged: root.applyPendingScroll()
                        onMovementStarted: root.noteUserScroll()

                        WheelHandler {
                            target: null
                            onWheel: event => {
                                root.noteUserScroll();
                                event.accepted = false;
                            }
                        }

                        QQC.ScrollBar.vertical: QQC.ScrollBar {
                            id: releasesBar
                            parent: releasesGrid.parent
                            z: 2
                            x: releasesGrid.parent.width - width
                            y: 4
                            height: releasesGrid.height - 8
                            width: 6
                            policy: releasesGrid.contentHeight > releasesGrid.height ? QQC.ScrollBar.AlwaysOn : QQC.ScrollBar.AlwaysOff
                            opacity: hovered || pressed || releasesGrid.moving || userScrollTimer.running ? 0.72 : 0
                            Behavior on opacity { enabled: !root.reducedMotion; NumberAnimation { duration: 150 } }
                            onPressedChanged: if (pressed) root.noteUserScroll()
                            background: null
                            contentItem: Rectangle {
                                implicitWidth: 4
                                radius: 2
                                color: releasesBar.pressed ? Theme.accent : Qt.alpha(Theme.subtext, releasesBar.hovered ? 0.75 : 0.48)
                            }
                        }

                        delegate: Item {
                            id: relCell

                            required property int index
                            readonly property var rel: root.filteredReleases[index] ?? ({})
                            readonly property bool selected: root.effectiveSubTab === root.tabReleases && index === root.cursor
                            readonly property string artUrl: rel.art_url ?? ""
                            readonly property string kindText: {
                                const k = (rel.kind ?? "album").toString().toLowerCase();
                                if (k === "ep") return "EP";
                                return k.charAt(0).toUpperCase() + k.slice(1);
                            }
                            readonly property string metaText: {
                                const parts = [kindText];
                                if (rel.year) parts.push(String(rel.year));
                                if (rel.track_count) parts.push(rel.track_count + " tracks");
                                else if (rel.subtitle && rel.subtitle.length > 0 && !rel.year) parts.push(rel.subtitle);
                                return parts.join(" · ");
                            }

                            width: releasesGrid.cellWidth
                            height: releasesGrid.cellHeight

                            Component.onCompleted: if (artUrl) Art.fetch(artUrl)
                            onArtUrlChanged: if (artUrl) Art.fetch(artUrl)

                            Rectangle {
                                anchors.fill: parent
                                anchors.margins: 3
                                radius: 10
                                color: relCell.selected
                                    ? Qt.alpha(Theme.accent, 0.16)
                                    : Qt.alpha(Theme.surface, relMouse.containsMouse ? 0.92 : 0.72)
                                border.width: relCell.selected ? 1.5 : 1
                                border.color: relCell.selected
                                    ? Theme.accent
                                    : Qt.alpha(Theme.text, relMouse.containsMouse ? 0.14 : 0.07)
                                scale: relMouse.pressed && !root.reducedMotion ? 0.985 : 1
                                Behavior on scale { enabled: !root.reducedMotion; NumberAnimation { duration: 90 } }
                                Behavior on color { enabled: !root.reducedMotion; ColorAnimation { duration: 140 } }

                                ClippingRectangle {
                                    id: relArt
                                    x: 8
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: root.compact ? 42 : 48
                                    height: width
                                    radius: 6
                                    color: Qt.alpha(Theme.text, 0.06)

                                    Icon {
                                        anchors.centerIn: parent
                                        visible: relImg.status !== Image.Ready
                                        text: "album"
                                        font.pixelSize: 20
                                        color: Qt.alpha(Theme.subtext, 0.5)
                                    }

                                    Image {
                                        id: relImg
                                        anchors.fill: parent
                                        source: Art.local(relCell.artUrl)
                                        sourceSize.width: 112
                                        sourceSize.height: 112
                                        fillMode: Image.PreserveAspectCrop
                                        opacity: status === Image.Ready ? 1 : 0
                                        Behavior on opacity {
                                            enabled: !root.reducedMotion
                                            NumberAnimation { duration: 160 }
                                        }
                                    }

                                    Rectangle {
                                        anchors.fill: parent
                                        radius: relArt.radius
                                        color: "transparent"
                                        border.width: 1
                                        border.color: Qt.alpha(Theme.text, 0.10)
                                    }
                                }

                                Column {
                                    anchors.left: relArt.right
                                    anchors.leftMargin: 10
                                    anchors.right: relChev.left
                                    anchors.rightMargin: 6
                                    anchors.verticalCenter: parent.verticalCenter
                                    spacing: 2

                                    Label {
                                        width: parent.width
                                        text: relCell.rel.title ?? ""
                                        font.pixelSize: 13
                                        font.weight: Font.DemiBold
                                        color: relCell.selected ? Theme.accent : Theme.text
                                        elide: Text.ElideRight
                                    }

                                    Label {
                                        width: parent.width
                                        text: relCell.metaText
                                        font.pixelSize: 11
                                        font.weight: Font.Normal
                                        color: Theme.subtext
                                        elide: Text.ElideRight
                                    }
                                }

                                Icon {
                                    id: relChev
                                    anchors.right: parent.right
                                    anchors.rightMargin: 8
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: "chevron_right"
                                    font.pixelSize: 17
                                    color: relCell.selected ? Theme.accent : Qt.alpha(Theme.subtext, 0.6)
                                }
                            }

                            MouseArea {
                                id: relMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onPositionChanged: mouse => root.rowHovered(relMouse, mouse.x, mouse.y, index)
                                onClicked: {
                                    Sfx.tap("click");
                                    root.releaseActivated(relCell.rel, index);
                                }
                            }
                        }
                    }
                }
            }

            // TAB: Related Artists
            Item {
                anchors.fill: parent
                visible: root.effectiveSubTab === root.tabRelated

                Label {
                    anchors.centerIn: parent
                    visible: root.relatedArtists.length === 0
                    text: "No related artists found"
                    font.pixelSize: 13
                    color: Theme.subtext
                }

                Rectangle {
                    anchors.top: parent.top
                    width: parent.width
                    height: 1
                    z: 3
                    color: Qt.alpha(Theme.text, 0.10)
                    opacity: relatedGrid.count > 0 && !relatedGrid.atYBeginning ? 1 : 0
                    Behavior on opacity { enabled: !root.reducedMotion; NumberAnimation { duration: 140 } }
                }
                Rectangle {
                    anchors.bottom: parent.bottom
                    width: parent.width
                    height: 1
                    z: 3
                    color: Qt.alpha(Theme.text, 0.10)
                    opacity: relatedGrid.count > 0 && !relatedGrid.atYEnd ? 1 : 0
                    Behavior on opacity { enabled: !root.reducedMotion; NumberAnimation { duration: 140 } }
                }

                GridView {
                    id: relatedGrid

                    anchors.fill: parent
                    anchors.rightMargin: relatedBar.policy === QQC.ScrollBar.AlwaysOn ? 8 : 0
                    clip: true
                    boundsBehavior: Flickable.StopAtBounds
                    cellWidth: Math.floor(width / root.gridColumns)
                    cellHeight: root.compact ? 58 : 64
                    model: root.relatedArtists.length
                    onVisibleChanged: if (visible) root.applyPendingScroll()
                    onCountChanged: root.applyPendingScroll()
                    onHeightChanged: root.applyPendingScroll()
                    onContentHeightChanged: root.applyPendingScroll()
                    onMovementStarted: root.noteUserScroll()

                    WheelHandler {
                        target: null
                        onWheel: event => {
                            root.noteUserScroll();
                            event.accepted = false;
                        }
                    }

                    QQC.ScrollBar.vertical: QQC.ScrollBar {
                        id: relatedBar
                        parent: relatedGrid.parent
                        z: 2
                        x: relatedGrid.parent.width - width
                        y: 4
                        height: relatedGrid.height - 8
                        width: 6
                        policy: relatedGrid.contentHeight > relatedGrid.height ? QQC.ScrollBar.AlwaysOn : QQC.ScrollBar.AlwaysOff
                        opacity: hovered || pressed || relatedGrid.moving || userScrollTimer.running ? 0.72 : 0
                        Behavior on opacity { enabled: !root.reducedMotion; NumberAnimation { duration: 150 } }
                        onPressedChanged: if (pressed) root.noteUserScroll()
                        background: null
                        contentItem: Rectangle {
                            implicitWidth: 4
                            radius: 2
                            color: relatedBar.pressed ? Theme.accent : Qt.alpha(Theme.subtext, relatedBar.hovered ? 0.75 : 0.48)
                        }
                    }

                    delegate: Item {
                        id: simCell

                        required property int index
                        readonly property var sim: root.relatedArtists[index] ?? ({})
                        readonly property bool selected: root.effectiveSubTab === root.tabRelated && index === root.cursor
                        readonly property string artUrl: sim.art_url ?? sim.avatar_url ?? ""

                        width: relatedGrid.cellWidth
                        height: relatedGrid.cellHeight

                        Component.onCompleted: if (artUrl) Art.fetch(artUrl)
                        onArtUrlChanged: if (artUrl) Art.fetch(artUrl)

                        Rectangle {
                            anchors.fill: parent
                            anchors.margins: 3
                            radius: 10
                            color: simCell.selected
                                ? Qt.alpha(Theme.accent, 0.16)
                                : Qt.alpha(Theme.surface, simMouse.containsMouse ? 0.92 : 0.72)
                            border.width: simCell.selected ? 1.5 : 1
                            border.color: simCell.selected
                                ? Theme.accent
                                : Qt.alpha(Theme.text, simMouse.containsMouse ? 0.14 : 0.07)
                            scale: simMouse.pressed && !root.reducedMotion ? 0.985 : 1
                            Behavior on scale { enabled: !root.reducedMotion; NumberAnimation { duration: 90 } }

                            ClippingRectangle {
                                id: simAv
                                x: 10
                                anchors.verticalCenter: parent.verticalCenter
                                width: 38
                                height: 38
                                radius: 19
                                color: Qt.alpha(Theme.text, 0.07)

                                Icon {
                                    anchors.centerIn: parent
                                    visible: simImg.status !== Image.Ready
                                    text: "person"
                                    font.pixelSize: 18
                                    color: Qt.alpha(Theme.subtext, 0.6)
                                }

                                Image {
                                    id: simImg
                                    anchors.fill: parent
                                    source: Art.local(simCell.artUrl)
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
                                    radius: simAv.radius
                                    color: "transparent"
                                    border.width: 1
                                    border.color: Qt.alpha(Theme.text, 0.14)
                                }
                            }

                            Column {
                                anchors.left: simAv.right
                                anchors.leftMargin: 10
                                anchors.right: simChev.left
                                anchors.rightMargin: 6
                                anchors.verticalCenter: parent.verticalCenter
                                spacing: 2

                                Label {
                                    width: parent.width
                                    text: simCell.sim.name ?? ""
                                    font.pixelSize: 13
                                    font.weight: Font.DemiBold
                                    color: simCell.selected ? Theme.accent : Theme.text
                                    elide: Text.ElideRight
                                }

                                Label {
                                    visible: text.length > 0
                                    width: parent.width
                                    text: String(simCell.sim.subtitle ?? "Artist").replace(/^Artist\s*[•·\-]\s*/i, "")
                                    font.pixelSize: 11
                                    font.weight: Font.Normal
                                    color: Theme.subtext
                                    elide: Text.ElideRight
                                }
                            }

                            Icon {
                                id: simChev
                                anchors.right: parent.right
                                anchors.rightMargin: 8
                                anchors.verticalCenter: parent.verticalCenter
                                text: "chevron_right"
                                font.pixelSize: 17
                                color: simCell.selected ? Theme.accent : Qt.alpha(Theme.subtext, 0.6)
                            }
                        }

                        MouseArea {
                            id: simMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onPositionChanged: mouse => root.rowHovered(simMouse, mouse.x, mouse.y, index)
                            onClicked: {
                                Sfx.tap("click");
                                root.relatedActivated(simCell.sim, index);
                            }
                        }
                    }
                }
            }
        }
    }
}
