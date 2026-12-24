import QtQuick
import QtQuick.Controls as QQC
import Quickshell.Widgets
import qs.config
import qs.components
import qs.services

// Upgraded Artist Profile View:
// - Cross-provider bridge pill ("On SC ↗" / "On YTM ↗") + Share Link button in Hero
// - Provider-adaptive sub-tabs: YTM (Top Tracks | Releases | Related) vs SC (Tracks | Reposts & Likes | Releases | Related)
// - YTM Releases kind filter chips (All | Albums | Singles & EPs | Playlists)
// - Local filter support on Top Tracks, reliable scroll restore, auto-hide idle scrollbars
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

    // YTM Releases kind sub-filter: "all" | "album" | "single" | "playlist"
    property string releaseKindFilter: "all"

    signal subTabSelected(int tab)
    signal scFeedKindSelected(string kind)
    signal playAll(bool shuffle)
    signal startRadio()
    signal crossProviderClicked()
    signal copyLinkClicked()
    signal trackActivated(int origIndex)
    signal feedTrackActivated(int index)
    signal trackArtist(var track)
    signal trackArtistRef(var track, var refObj)
    signal trackQueueNext(var track)
    signal trackRadio(var track)
    signal trackLike(var track)
    signal trackContextMenu(var track, int index, real gx, real gy)
    signal releaseActivated(var release)
    signal relatedActivated(var artist)
    signal loadMore()
    signal rowHovered(Item item, real x, real y, int index)
    signal retryRequested()

    readonly property string artistProvider: profile?.id?.provider ?? ""
    readonly property bool isSoundCloud: artistProvider === "soundcloud"
    readonly property string providerTag: artistProvider === "ytmusic" ? "YTM" : artistProvider === "soundcloud" ? "SC" : ""
    readonly property color providerColor: artistProvider === "ytmusic" ? "#ff5c5c" : artistProvider === "soundcloud" ? "#ff8533" : Theme.subtext
    readonly property string otherProviderTag: isSoundCloud ? "On YTM ↗" : "On SC ↗"
    readonly property color otherProviderColor: isSoundCloud ? "#ff5c5c" : "#ff8533"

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
    readonly property int gridColumns: compact ? 1 : 2
    readonly property string avatarUrl: profile?.avatar_url ?? ""
    readonly property string bannerUrl: profile?.banner_url ?? ""
    readonly property int numberWidth: Math.max(22, String(Math.max(1, topTracks.length)).length * 9 + 4)

    // Detect if Releases has mixed kinds & > 6 items -> show kind filter chips
    readonly property bool showReleaseFilters: {
        if (allReleases.length <= 6) return false;
        const kinds = {};
        for (let i = 0; i < allReleases.length; ++i) {
            const k = (allReleases[i]?.kind ?? "album").toString().toLowerCase();
            kinds[k === "ep" ? "single" : k] = true;
        }
        return Object.keys(kinds).length >= 2;
    }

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
        if (subTab === tabTracks) {
            const it = tracksList.itemAtIndex(cursor);
            return it ? it.mapToItem(root, 0, it.height).y : 180;
        }
        if (subTab === tabScFeed) {
            const it = scFeedList.itemAtIndex(cursor);
            return it ? it.mapToItem(root, 0, it.height).y : 180;
        }
        return 180;
    }

    function positionAtCursor() {
        if (subTab === tabTracks && cursor >= 0 && cursor < tracksList.count) {
            tracksList.positionViewAtIndex(cursor, ListView.Contain);
            if (hasMoreTracks && !localFilterOpen && cursor >= displayedTopTracks.length - 3)
                root.loadMore();
        } else if (subTab === tabScFeed && cursor >= 0 && cursor < scFeedList.count) {
            scFeedList.positionViewAtIndex(cursor, ListView.Contain);
        } else if (subTab === tabReleases && cursor >= 0 && cursor < releasesGrid.count) {
            releasesGrid.positionViewAtIndex(cursor, GridView.Contain);
        } else if (subTab === tabRelated && cursor >= 0 && cursor < relatedGrid.count) {
            relatedGrid.positionViewAtIndex(cursor, GridView.Contain);
        }
    }

    function currentScrollOffset() {
        if (subTab === tabTracks) return Math.max(0, tracksList.contentY - tracksList.originY);
        if (subTab === tabScFeed) return Math.max(0, scFeedList.contentY - scFeedList.originY);
        if (subTab === tabReleases) return Math.max(0, releasesGrid.contentY - releasesGrid.originY);
        return Math.max(0, relatedGrid.contentY - relatedGrid.originY);
    }

    function applyPendingScroll() {
        if (pendingScrollOffset < 0)
            return;
        const view = subTab === tabTracks ? tracksList
            : subTab === tabScFeed ? scFeedList
            : subTab === tabReleases ? releasesGrid
            : relatedGrid;
        if (!view || view.count <= 0 || view.height <= 0)
            return;
        const maxOff = Math.max(0, view.contentHeight - view.height);
        view.contentY = view.originY + Math.min(pendingScrollOffset, maxOff);
        pendingScrollOffset = -1;
    }

    function restoreScrollOffset(offset) {
        pendingScrollOffset = Math.max(0, offset || 0);
        Qt.callLater(applyPendingScroll);
    }

    onProfileChanged: releaseKindFilter = "all"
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
                    color: Qt.alpha(Theme.accent, retryMouse.containsMouse ? 0.25 : 0.16)
                    border.width: 1
                    border.color: Qt.alpha(Theme.accent, 0.4)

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
                        onClicked: root.retryRequested()
                    }
                }
            }
        }

        // Artist Hero Header
        ClippingRectangle {
            id: heroCard

            visible: !!root.profile
            width: parent.width
            height: root.compact ? 94 : 114
            radius: 12
            color: Qt.alpha(Theme.surface, 0.92)

            Image {
                anchors.fill: parent
                visible: root.bannerUrl.length > 0
                source: Art.local(root.bannerUrl)
                fillMode: Image.PreserveAspectCrop
                opacity: status === Image.Ready ? 0.16 : 0
                Behavior on opacity {
                    enabled: !root.reducedMotion
                    NumberAnimation { duration: 240 }
                }
            }

            Rectangle {
                anchors.fill: parent
                gradient: Gradient {
                    orientation: Gradient.Horizontal
                    GradientStop { position: 0.0; color: Qt.alpha(Theme.accent, 0.22) }
                    GradientStop { position: 0.55; color: Qt.alpha(Theme.accent, 0.07) }
                    GradientStop { position: 1.0; color: Qt.alpha(Theme.bg, 0.05) }
                }
            }

            Rectangle {
                anchors.fill: parent
                radius: heroCard.radius
                color: "transparent"
                border.width: 1
                border.color: Qt.alpha(Theme.text, 0.10)
            }

            ClippingRectangle {
                id: heroAvatar

                readonly property int avSize: root.compact ? 56 : 74

                x: root.compact ? 12 : 16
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
                anchors.leftMargin: root.compact ? 12 : 16
                anchors.right: parent.right
                anchors.rightMargin: root.compact ? 12 : 16
                anchors.verticalCenter: parent.verticalCenter
                spacing: root.compact ? 5 : 7

                Row {
                    width: parent.width
                    spacing: 8

                    Label {
                        anchors.verticalCenter: parent.verticalCenter
                        width: Math.min(implicitWidth, parent.width - (heroProvBadge.visible ? heroProvBadge.width + 8 : 0))
                        text: root.profile?.name ?? ""
                        font.pixelSize: root.compact ? 16 : 20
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

                Label {
                    visible: text.length > 0
                    width: parent.width
                    text: root.profile?.subtitle ?? ""
                    font.pixelSize: 12
                    font.weight: Font.Normal
                    color: Theme.subtext
                    elide: Text.ElideRight
                }

                // Action Pills: Play All | Radio | Shuffle | On SC/YTM ↗ | Copy Link
                Row {
                    spacing: 6

                    Rectangle {
                        height: root.compact ? 26 : 29
                        width: playAllRow.implicitWidth + 22
                        radius: height / 2
                        color: playAllMouse.pressed
                            ? Qt.darker(Theme.accent, 1.15)
                            : (playAllMouse.containsMouse ? Qt.lighter(Theme.accent, 1.08) : Theme.accent)
                        scale: playAllMouse.pressed && !root.reducedMotion ? 0.97 : 1
                        Behavior on scale { NumberAnimation { duration: 90 } }

                        Row {
                            id: playAllRow
                            anchors.centerIn: parent
                            spacing: 6

                            Icon {
                                anchors.verticalCenter: parent.verticalCenter
                                text: "play_arrow"
                                font.pixelSize: 16
                                color: Theme.bg
                            }

                            Label {
                                anchors.verticalCenter: parent.verticalCenter
                                text: "Play All"
                                font.pixelSize: 11
                                font.weight: Font.DemiBold
                                color: Theme.bg
                            }
                        }

                        MouseArea {
                            id: playAllMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                Sfx.tap("click");
                                root.playAll(false);
                            }
                        }
                    }

                    TmusHeroPill {
                        icon: "radio"
                        label: "Radio"
                        compact: root.compact
                        reducedMotion: root.reducedMotion
                        onClicked: root.startRadio()
                    }

                    TmusHeroPill {
                        icon: "shuffle"
                        label: root.compact ? "" : "Shuffle"
                        compact: root.compact
                        reducedMotion: root.reducedMotion
                        onClicked: root.playAll(true)
                    }

                    // Cross-provider Bridge Pill ("On SC ↗" / "On YTM ↗")
                    Rectangle {
                        visible: root.artistProvider.length > 0 && !root.compact
                        height: 29
                        width: bridgeRow.implicitWidth + 18
                        radius: height / 2
                        color: Qt.alpha(Theme.bg, bridgeMouse.containsMouse ? 0.80 : 0.56)
                        border.width: 1
                        border.color: Qt.alpha(root.otherProviderColor, bridgeMouse.containsMouse ? 0.72 : 0.45)
                        scale: bridgeMouse.pressed && !root.reducedMotion ? 0.97 : 1
                        Behavior on scale { NumberAnimation { duration: 90 } }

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
                    }

                    // Copy shareable YTM / SC link button
                    TmusHeroPill {
                        icon: "link"
                        label: ""
                        compact: root.compact
                        reducedMotion: root.reducedMotion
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

                x: 3 + Math.min(root.subTab, root.tabCount - 1) * segW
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
                        readonly property bool active: index === root.subTab

                        width: (subTabBar.width - 6) / Math.max(1, root.tabCount)
                        height: parent.height

                        Row {
                            anchors.centerIn: parent
                            spacing: 5

                            Label {
                                anchors.verticalCenter: parent.verticalCenter
                                text: modelData.label
                                font.pixelSize: root.compact ? 11 : 12
                                font.weight: active ? Font.DemiBold : Font.Medium
                                color: active ? Theme.text : (subTabMouse.containsMouse ? Theme.text : Theme.subtext)
                            }

                            Rectangle {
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
                visible: root.subTab === root.tabTracks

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
                    Behavior on opacity { NumberAnimation { duration: 140 } }
                }
                Rectangle {
                    anchors.bottom: parent.bottom
                    width: parent.width
                    height: 1
                    z: 3
                    color: Qt.alpha(Theme.text, 0.10)
                    opacity: tracksList.count > 0 && !tracksList.atYEnd ? 1 : 0
                    Behavior on opacity { NumberAnimation { duration: 140 } }
                }

                ListView {
                    id: tracksList

                    anchors.fill: parent
                    anchors.rightMargin: 8
                    clip: true
                    spacing: 2
                    boundsBehavior: Flickable.StopAtBounds
                    model: root.displayedTopTracks.length
                    onCountChanged: root.applyPendingScroll()
                    onHeightChanged: root.applyPendingScroll()
                    onAtYEndChanged: {
                        if (atYEnd && root.visible && count > 0 && !root.localFilterOpen && root.hasMoreTracks && !root.loading && !root.loadingMore) {
                            Qt.callLater(() => {
                                if (tracksList.atYEnd && root.visible && tracksList.count > 0 && !root.localFilterOpen && root.hasMoreTracks && !root.loading && !root.loadingMore)
                                    root.loadMore();
                            });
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
                        opacity: hovered || pressed || tracksList.moving ? 0.72 : 0
                        Behavior on opacity { NumberAnimation { duration: 150 } }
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
                        selected: root.subTab === root.tabTracks && index === root.cursor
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
                        onActivated: root.trackActivated(rowObj.origIndex)
                        onArtistClicked: root.trackArtist(tr)
                        onArtistRefClicked: refObj => root.trackArtistRef(tr, refObj)
                        onQueueNextClicked: root.trackQueueNext(tr)
                        onRadioClicked: root.trackRadio(tr)
                        onLikeClicked: root.trackLike(tr)
                        onContextMenuRequested: (lx, ly) => {
                            const p = mapToItem(root, lx, ly);
                            root.trackContextMenu(tr, rowObj.origIndex, p.x, p.y);
                        }
                    }

                    footer: Item {
                        width: tracksList.width
                        height: root.loadingMore ? 34 : 0
                        visible: root.loadingMore

                        Label {
                            anchors.centerIn: parent
                            text: "Loading more tracks…"
                            font.pixelSize: 12
                            color: Theme.subtext
                        }
                    }
                }
            }

            // TAB: SoundCloud Reposts & Likes
            Column {
                anchors.fill: parent
                visible: root.isSoundCloud && root.subTab === root.tabScFeed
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

                    Label {
                        anchors.centerIn: parent
                        visible: !root.scFeedLoading && root.scFeedTracks.length === 0
                        text: root.scFeedError.length > 0 ? root.scFeedError : ("No " + root.scFeedKind + " found")
                        font.pixelSize: 13
                        color: root.scFeedError.length > 0 ? Theme.urgent : Theme.subtext
                    }

                    ListView {
                        id: scFeedList

                        anchors.fill: parent
                        anchors.rightMargin: 8
                        visible: root.scFeedTracks.length > 0
                        clip: true
                        spacing: 2
                        boundsBehavior: Flickable.StopAtBounds
                        model: root.scFeedTracks.length
                        onCountChanged: root.applyPendingScroll()

                        delegate: TmusTrackRow {
                            required property int index
                            readonly property var tr: root.scFeedTracks[index] ?? ({})
                            readonly property string tKey: Tmus.keyOf(tr?.id)

                            width: scFeedList.width
                            rowHeight: root.compact ? 46 : 52
                            numberWidth: root.numberWidth
                            entry: tr
                            rowIndex: index
                            selected: root.subTab === root.tabScFeed && index === root.cursor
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
                            onActivated: root.feedTrackActivated(index)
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

            // TAB: Releases (Albums / Singles / EPs / Playlists) + Kind Filter Chips
            Column {
                anchors.fill: parent
                visible: root.subTab === root.tabReleases
                spacing: 6

                // Kind filter chips when >6 releases & mixed kinds
                Row {
                    visible: root.showReleaseFilters
                    spacing: 6

                    Repeater {
                        model: [
                            { id: "all", label: "All" },
                            { id: "album", label: "Albums" },
                            { id: "single", label: "Singles & EPs" },
                            { id: "playlist", label: "Playlists" }
                        ]

                        Rectangle {
                            required property var modelData
                            readonly property bool active: root.releaseKindFilter === modelData.id

                            height: 22
                            width: rfLbl.implicitWidth + 14
                            radius: 6
                            color: active ? Qt.alpha(Theme.accent, 0.18) : Qt.alpha(Theme.text, rfMouse.containsMouse ? 0.10 : 0.05)
                            border.width: 1
                            border.color: active ? Qt.alpha(Theme.accent, 0.42) : Qt.alpha(Theme.text, 0.07)

                            Label {
                                id: rfLbl
                                anchors.centerIn: parent
                                text: modelData.label
                                font.pixelSize: 10
                                font.weight: active ? Font.DemiBold : Font.Medium
                                color: active ? Theme.accent : Theme.subtext
                            }

                            MouseArea {
                                id: rfMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    Sfx.tap("click");
                                    root.releaseKindFilter = modelData.id;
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

                    GridView {
                        id: releasesGrid

                        anchors.fill: parent
                        anchors.rightMargin: 8
                        clip: true
                        boundsBehavior: Flickable.StopAtBounds
                        cellWidth: Math.floor(width / root.gridColumns)
                        cellHeight: root.compact ? 66 : 74
                        model: root.filteredReleases.length
                        onCountChanged: root.applyPendingScroll()

                        delegate: Item {
                            id: relCell

                            required property int index
                            readonly property var rel: root.filteredReleases[index] ?? ({})
                            readonly property bool selected: root.subTab === root.tabReleases && index === root.cursor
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
                                Behavior on scale { NumberAnimation { duration: 90 } }
                                Behavior on color { ColorAnimation { duration: 140 } }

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
                                    root.releaseActivated(relCell.rel);
                                }
                            }
                        }
                    }
                }
            }

            // TAB: Related Artists
            Item {
                anchors.fill: parent
                visible: root.subTab === root.tabRelated

                Label {
                    anchors.centerIn: parent
                    visible: root.relatedArtists.length === 0
                    text: "No related artists found"
                    font.pixelSize: 13
                    color: Theme.subtext
                }

                GridView {
                    id: relatedGrid

                    anchors.fill: parent
                    anchors.rightMargin: 8
                    clip: true
                    boundsBehavior: Flickable.StopAtBounds
                    cellWidth: Math.floor(width / root.gridColumns)
                    cellHeight: root.compact ? 58 : 64
                    model: root.relatedArtists.length
                    onCountChanged: root.applyPendingScroll()

                    delegate: Item {
                        id: simCell

                        required property int index
                        readonly property var sim: root.relatedArtists[index] ?? ({})
                        readonly property bool selected: root.subTab === root.tabRelated && index === root.cursor
                        readonly property string artUrl: sim.art_url ?? ""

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
                            Behavior on scale { NumberAnimation { duration: 90 } }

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
                                root.relatedActivated(simCell.sim);
                            }
                        }
                    }
                }
            }
        }
    }
}
