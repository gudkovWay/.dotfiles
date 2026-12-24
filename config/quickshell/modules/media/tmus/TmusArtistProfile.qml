import QtQuick
import QtQuick.Controls as QQC
import Quickshell.Widgets
import qs.config
import qs.components
import qs.services

Item {
    id: root

    property var profile: null
    property bool loading: false
    property bool loadingMore: false
    property string errorText: ""
    property int subTab: 0 // 0 = Top Tracks, 1 = Releases, 2 = Related
    property int cursor: 0
    property bool compact: false
    property bool reducedMotion: false
    property string playingTrackId: ""
    property bool isPlayingAudio: false
    property int ratingsVersion: 0
    property real listHeight: 300

    signal subTabSelected(int tab)
    signal playAll(bool shuffle)
    signal startRadio()
    signal trackActivated(int index)
    signal trackRadio(var track)
    signal trackLike(var track)
    signal trackContextMenu(var track, int index, real gx, real gy)
    signal releaseActivated(var release)
    signal relatedActivated(var artist)
    signal loadMore()
    signal rowHovered(Item item, real x, real y, int index)
    signal retryRequested()

    readonly property var topTracks: profile?.top_tracks ?? []
    readonly property var releases: profile?.releases ?? []
    readonly property var relatedArtists: profile?.related_artists ?? []
    readonly property bool hasMoreTracks: !!(profile?.tracks_next)
    readonly property int gridColumns: compact ? 1 : 2
    readonly property string artistProvider: profile?.id?.provider ?? ""
    readonly property string providerTag: artistProvider === "ytmusic" ? "YTM" : artistProvider === "soundcloud" ? "SC" : ""
    readonly property color providerColor: artistProvider === "ytmusic" ? "#ff5c5c" : artistProvider === "soundcloud" ? "#ff8533" : Theme.subtext
    readonly property string avatarUrl: profile?.avatar_url ?? ""
    readonly property string bannerUrl: profile?.banner_url ?? ""
    readonly property int numberWidth: Math.max(22, String(Math.max(1, topTracks.length)).length * 9 + 4)

    function itemCountForTab(t) {
        if (t === 0) return topTracks.length;
        if (t === 1) return releases.length;
        if (t === 2) return relatedArtists.length;
        return 0;
    }

    function positionAtCursor() {
        if (subTab === 0 && cursor >= 0 && cursor < tracksList.count) {
            tracksList.positionViewAtIndex(cursor, ListView.Contain);
            if (hasMoreTracks && cursor >= topTracks.length - 3)
                root.loadMore();
        } else if (subTab === 1 && cursor >= 0 && cursor < releasesGrid.count) {
            releasesGrid.positionViewAtIndex(cursor, GridView.Contain);
        } else if (subTab === 2 && cursor >= 0 && cursor < relatedGrid.count) {
            relatedGrid.positionViewAtIndex(cursor, GridView.Contain);
        }
    }

    function currentScrollOffset() {
        if (subTab === 0) return Math.max(0, tracksList.contentY - tracksList.originY);
        if (subTab === 1) return Math.max(0, releasesGrid.contentY - releasesGrid.originY);
        return Math.max(0, relatedGrid.contentY - relatedGrid.originY);
    }

    function restoreScrollOffset(offset) {
        const y = Math.max(0, offset || 0);
        Qt.callLater(() => {
            if (subTab === 0) tracksList.contentY = tracksList.originY + Math.min(y, Math.max(0, tracksList.contentHeight - tracksList.height));
            else if (subTab === 1) releasesGrid.contentY = releasesGrid.originY + Math.min(y, Math.max(0, releasesGrid.contentHeight - releasesGrid.height));
            else relatedGrid.contentY = relatedGrid.originY + Math.min(y, Math.max(0, relatedGrid.contentHeight - relatedGrid.height));
        });
    }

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

        // Skeleton while initial artist profile loads
        TmusSkeleton {
            visible: !root.profile && root.loading
            width: parent.width
            mode: "artist"
            compact: root.compact
            reducedMotion: root.reducedMotion
        }

        // Error state when no profile loaded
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

        // Artist Hero Header (ambient wash + circular avatar + action pills)
        ClippingRectangle {
            id: heroCard

            visible: !!root.profile
            width: parent.width
            height: root.compact ? 94 : 114
            radius: 12
            color: Qt.alpha(Theme.surface, 0.92)

            // Subtle banner texture underneath ambient gradient when available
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

            // Ambient soft gradient wash from Theme.accent
            Rectangle {
                anchors.fill: parent
                gradient: Gradient {
                    orientation: Gradient.Horizontal
                    GradientStop { position: 0.0; color: Qt.alpha(Theme.accent, 0.22) }
                    GradientStop { position: 0.55; color: Qt.alpha(Theme.accent, 0.07) }
                    GradientStop { position: 1.0; color: Qt.alpha(Theme.bg, 0.05) }
                }
            }

            // Top-lit optical hairline border
            Rectangle {
                anchors.fill: parent
                radius: heroCard.radius
                color: "transparent"
                border.width: 1
                border.color: Qt.alpha(Theme.text, 0.10)
            }

            // Circular Artist Avatar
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

            // Identity + Stats + Primary Action Pills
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

                // Action Pills: Play All | Radio | Shuffle
                Row {
                    spacing: 6

                    // Primary CTA: Play All
                    Rectangle {
                        height: root.compact ? 26 : 29
                        width: playAllRow.implicitWidth + 20
                        radius: height / 2
                        color: playAllMouse.pressed
                            ? Qt.darker(Theme.accent, 1.15)
                            : (playAllMouse.containsMouse ? Qt.lighter(Theme.accent, 1.08) : Theme.accent)
                        scale: playAllMouse.pressed && !root.reducedMotion ? 0.97 : 1
                        Behavior on scale { NumberAnimation { duration: 90 } }

                        Row {
                            id: playAllRow
                            anchors.centerIn: parent
                            spacing: 4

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

                    // Radio Pill
                    Rectangle {
                        height: root.compact ? 26 : 29
                        width: radioRow.implicitWidth + 18
                        radius: height / 2
                        color: Qt.alpha(Theme.text, radioBtnMouse.pressed ? 0.18 : radioBtnMouse.containsMouse ? 0.14 : 0.08)
                        border.width: 1
                        border.color: Qt.alpha(Theme.text, 0.10)
                        scale: radioBtnMouse.pressed && !root.reducedMotion ? 0.97 : 1
                        Behavior on scale { NumberAnimation { duration: 90 } }

                        Row {
                            id: radioRow
                            anchors.centerIn: parent
                            spacing: 4

                            Icon {
                                anchors.verticalCenter: parent.verticalCenter
                                text: "radio"
                                font.pixelSize: 15
                                color: Theme.text
                            }

                            Label {
                                anchors.verticalCenter: parent.verticalCenter
                                text: "Radio"
                                font.pixelSize: 11
                                font.weight: Font.Medium
                                color: Theme.text
                            }
                        }

                        MouseArea {
                            id: radioBtnMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                Sfx.tap("click");
                                root.startRadio();
                            }
                        }
                    }

                    // Shuffle Pill
                    Rectangle {
                        height: root.compact ? 26 : 29
                        width: shuffleRow.implicitWidth + 18
                        radius: height / 2
                        color: Qt.alpha(Theme.text, shuffleMouse.pressed ? 0.18 : shuffleMouse.containsMouse ? 0.14 : 0.08)
                        border.width: 1
                        border.color: Qt.alpha(Theme.text, 0.10)
                        scale: shuffleMouse.pressed && !root.reducedMotion ? 0.97 : 1
                        Behavior on scale { NumberAnimation { duration: 90 } }

                        Row {
                            id: shuffleRow
                            anchors.centerIn: parent
                            spacing: 4

                            Icon {
                                anchors.verticalCenter: parent.verticalCenter
                                text: "shuffle"
                                font.pixelSize: 15
                                color: Theme.text
                            }

                            Label {
                                visible: !root.compact
                                anchors.verticalCenter: parent.verticalCenter
                                text: "Shuffle"
                                font.pixelSize: 11
                                font.weight: Font.Medium
                                color: Theme.text
                            }
                        }

                        MouseArea {
                            id: shuffleMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                Sfx.tap("click");
                                root.playAll(true);
                            }
                        }
                    }
                }
            }
        }

        // Segmented Sub-Tab Bar (Top Tracks | Releases | Related) with sliding indicator
        Rectangle {
            id: subTabBar

            readonly property var tabs: [
                { label: "Top Tracks", count: root.topTracks.length + (root.hasMoreTracks ? "+" : "") },
                { label: "Releases", count: String(root.releases.length) },
                { label: "Related", count: String(root.relatedArtists.length) }
            ]

            visible: !!root.profile
            width: parent.width
            height: 34
            radius: 10
            color: Qt.alpha(Theme.text, 0.05)
            border.width: 1
            border.color: Qt.alpha(Theme.text, 0.07)

            Rectangle {
                id: subTabPill

                readonly property real segW: (subTabBar.width - 6) / 3

                x: 3 + root.subTab * segW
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
            }

            Row {
                anchors.fill: parent
                anchors.margins: 3

                Repeater {
                    model: subTabBar.tabs

                    Item {
                        required property var modelData
                        required property int index
                        readonly property bool active: index === root.subTab

                        width: (subTabBar.width - 6) / 3
                        height: parent.height

                        Row {
                            anchors.centerIn: parent
                            spacing: 6

                            Label {
                                anchors.verticalCenter: parent.verticalCenter
                                text: modelData.label
                                font.pixelSize: root.compact ? 11 : 12
                                font.weight: active ? Font.DemiBold : Font.Medium
                                color: active ? Theme.text : (subTabMouse.containsMouse ? Theme.text : Theme.subtext)
                            }

                            Rectangle {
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

            // TAB 0: Top Tracks
            Item {
                anchors.fill: parent
                visible: root.subTab === 0

                Label {
                    anchors.centerIn: parent
                    visible: root.topTracks.length === 0
                    text: "No top tracks found"
                    font.pixelSize: 13
                    color: Theme.subtext
                }

                // Scroll edge hairlines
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
                    model: root.topTracks.length
                    onAtYEndChanged: {
                        if (atYEnd && root.visible && count > 0 && root.hasMoreTracks && !root.loading && !root.loadingMore) {
                            Qt.callLater(() => {
                                if (tracksList.atYEnd && root.visible && tracksList.count > 0 && root.hasMoreTracks && !root.loading && !root.loadingMore)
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
                        opacity: hovered || pressed || tracksList.moving ? 1 : 0.35
                        Behavior on opacity { NumberAnimation { duration: 150 } }
                        background: null
                        contentItem: Rectangle {
                            implicitWidth: 4
                            radius: 2
                            color: trackBar.pressed ? Theme.accent : Qt.alpha(Theme.subtext, trackBar.hovered ? 0.7 : 0.42)
                        }
                    }

                    delegate: TmusTrackRow {
                        required property int index
                        readonly property var tr: root.topTracks[index] ?? ({})
                        readonly property string tKey: Tmus.keyOf(tr?.id)

                        width: tracksList.width
                        rowHeight: root.compact ? 46 : 52
                        numberWidth: root.numberWidth
                        entry: tr
                        rowIndex: index
                        selected: root.subTab === 0 && index === root.cursor
                        playing: root.playingTrackId.length > 0 && tKey === root.playingTrackId
                        isPlayingAudio: root.isPlayingAudio
                        compact: root.compact
                        reducedMotion: root.reducedMotion
                        rateable: true
                        showProviderBadge: false
                        showArtistAction: false
                        subtitleOverride: tr.album && tr.album.length > 0 ? tr.album : ""
                        rating: { void root.ratingsVersion; return Tmus.ratingOf(tr?.id); }

                        onHovered: (item, x, y) => root.rowHovered(item, x, y, index)
                        onActivated: root.trackActivated(index)
                        onRadioClicked: root.trackRadio(tr)
                        onLikeClicked: root.trackLike(tr)
                        onContextMenuRequested: (lx, ly) => {
                            const p = mapToItem(root, lx, ly);
                            root.trackContextMenu(tr, index, p.x, p.y);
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

            // TAB 1: Releases (Albums / Singles / EPs / Playlists) — 2-col Bento Grid
            Item {
                anchors.fill: parent
                visible: root.subTab === 1

                Label {
                    anchors.centerIn: parent
                    visible: root.releases.length === 0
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
                    model: root.releases.length

                    delegate: Item {
                        id: relCell

                        required property int index
                        readonly property var rel: root.releases[index] ?? ({})
                        readonly property bool selected: root.subTab === 1 && index === root.cursor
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

            // TAB 2: Related Artists — 2-col Circular Avatar Grid
            Item {
                anchors.fill: parent
                visible: root.subTab === 2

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

                    delegate: Item {
                        id: simCell

                        required property int index
                        readonly property var sim: root.relatedArtists[index] ?? ({})
                        readonly property bool selected: root.subTab === 2 && index === root.cursor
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
                                    text: simCell.sim.subtitle ?? "Artist"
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
