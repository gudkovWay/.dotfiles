import QtQuick
import QtQuick.Controls as QQC
import Quickshell.Widgets
import qs.config
import qs.components
import qs.services

Item {
    id: root

    property var meta: null // ArtistRelease or Playlist object
    property string fallbackArtistName: ""
    property var tracks: []
    property bool loading: false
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

    signal playAll()
    signal artistClicked()
    signal trackActivated(int index)
    signal trackArtist(var track)
    signal trackRadio(var track)
    signal trackLike(var track)
    signal trackContextMenu(var track, int index, real gx, real gy)
    signal loadMore()
    signal rowHovered(Item item, real x, real y, int index)
    signal retryRequested()

    readonly property string artUrl: meta?.art_url ?? ""
    readonly property string titleText: meta?.title ?? "Release"
    readonly property string kindText: {
        const k = (meta?.kind ? String(meta.kind) : "playlist").toLowerCase();
        if (k === "ep") return "EP";
        return k.charAt(0).toUpperCase() + k.slice(1);
    }
    readonly property string metaLine: {
        const parts = [kindText];
        if (meta?.year) parts.push(String(meta.year));
        const count = tracks && tracks.length > 0 ? tracks.length : (meta?.track_count ?? 0);
        if (count > 0) parts.push(count + (hasMore ? "+" : "") + " tracks");
        return parts.join(" · ");
    }
    readonly property int numberWidth: Math.max(22, String(Math.max(1, tracks ? tracks.length : 1)).length * 9 + 4)

    function positionAtCursor() {
        if (cursor >= 0 && cursor < releaseList.count) {
            releaseList.positionViewAtIndex(cursor, ListView.Contain);
            if (hasMore && cursor >= tracks.length - 3)
                root.loadMore();
        }
    }

    function currentScrollOffset() {
        return Math.max(0, releaseList.contentY - releaseList.originY);
    }

    function restoreScrollOffset(offset) {
        const y = Math.max(0, offset || 0);
        Qt.callLater(() => {
            releaseList.contentY = releaseList.originY + Math.min(y, Math.max(0, releaseList.contentHeight - releaseList.height));
        });
    }

    onArtUrlChanged: if (artUrl) Art.fetch(artUrl)
    Component.onCompleted: if (artUrl) Art.fetch(artUrl)

    implicitHeight: col.implicitHeight

    Column {
        id: col

        width: parent.width
        spacing: root.compact ? 8 : 10

        // Compact Release Header Card
        Rectangle {
            width: parent.width
            height: root.compact ? 64 : 74
            radius: 12
            color: Qt.alpha(Theme.surface, 0.90)
            border.width: 1
            border.color: Qt.alpha(Theme.text, 0.09)

            ClippingRectangle {
                id: relCover
                x: 10
                anchors.verticalCenter: parent.verticalCenter
                width: root.compact ? 44 : 52
                height: width
                radius: 7
                color: Qt.alpha(Theme.text, 0.06)

                Icon {
                    anchors.centerIn: parent
                    visible: relCoverImg.status !== Image.Ready
                    text: "album"
                    font.pixelSize: 22
                    color: Qt.alpha(Theme.subtext, 0.55)
                }

                Image {
                    id: relCoverImg
                    anchors.fill: parent
                    source: Art.local(root.artUrl)
                    sourceSize.width: 128
                    sourceSize.height: 128
                    fillMode: Image.PreserveAspectCrop
                    opacity: status === Image.Ready ? 1 : 0
                    Behavior on opacity {
                        enabled: !root.reducedMotion
                        NumberAnimation { duration: 180 }
                    }
                }

                Rectangle {
                    anchors.fill: parent
                    radius: relCover.radius
                    color: "transparent"
                    border.width: 1
                    border.color: Qt.alpha(Theme.text, 0.12)
                }
            }

            Column {
                anchors.left: relCover.right
                anchors.leftMargin: 12
                anchors.right: playRelBtn.left
                anchors.rightMargin: 10
                anchors.verticalCenter: parent.verticalCenter
                spacing: 2

                Label {
                    width: parent.width
                    text: root.titleText
                    font.pixelSize: root.compact ? 14 : 16
                    font.weight: Font.DemiBold
                    color: Theme.text
                    elide: Text.ElideRight
                }

                Row {
                    width: parent.width
                    spacing: 6

                    Item {
                        visible: root.fallbackArtistName.length > 0
                        width: Math.min(parent.width * 0.55, relArtistLbl.implicitWidth)
                        height: 16
                        anchors.verticalCenter: parent.verticalCenter

                        Label {
                            id: relArtistLbl
                            anchors.verticalCenter: parent.verticalCenter
                            width: parent.width
                            text: root.fallbackArtistName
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
                        visible: root.fallbackArtistName.length > 0
                        anchors.verticalCenter: parent.verticalCenter
                        text: "·"
                        font.pixelSize: 12
                        color: Theme.subtext
                    }

                    Label {
                        anchors.verticalCenter: parent.verticalCenter
                        width: Math.max(0, parent.width - (root.fallbackArtistName.length > 0 ? Math.min(parent.width * 0.55, relArtistLbl.implicitWidth) + 18 : 0))
                        text: root.metaLine
                        font.pixelSize: 12
                        font.weight: Font.Normal
                        color: Theme.subtext
                        elide: Text.ElideRight
                    }
                }
            }

            // Play All pill
            Rectangle {
                id: playRelBtn

                anchors.right: parent.right
                anchors.rightMargin: 12
                anchors.verticalCenter: parent.verticalCenter
                height: root.compact ? 28 : 30
                width: playRelRow.implicitWidth + 18
                radius: height / 2
                color: playRelMouse.containsMouse ? Qt.lighter(Theme.accent, 1.08) : Theme.accent
                scale: playRelMouse.pressed && !root.reducedMotion ? 0.97 : 1
                Behavior on scale { NumberAnimation { duration: 90 } }

                Row {
                    id: playRelRow
                    anchors.centerIn: parent
                    spacing: 4

                    Icon {
                        anchors.verticalCenter: parent.verticalCenter
                        text: "play_arrow"
                        font.pixelSize: 16
                        color: Theme.bg
                    }

                    Label {
                        visible: !root.compact
                        anchors.verticalCenter: parent.verticalCenter
                        text: "Play All"
                        font.pixelSize: 11
                        font.weight: Font.DemiBold
                        color: Theme.bg
                    }
                }

                MouseArea {
                    id: playRelMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        Sfx.tap("click");
                        root.playAll();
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
                visible: (!root.tracks || root.tracks.length === 0) && !root.loading
                spacing: 8

                Label {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: root.errorText.length > 0 ? root.errorText : "No tracks in this release"
                    font.pixelSize: 13
                    color: root.errorText.length > 0 ? Theme.urgent : Theme.subtext
                }

                Rectangle {
                    visible: root.errorText.length > 0
                    anchors.horizontalCenter: parent.horizontalCenter
                    width: relRetryLbl.implicitWidth + 22
                    height: 28
                    radius: 14
                    color: Qt.alpha(Theme.accent, 0.16)
                    border.width: 1
                    border.color: Qt.alpha(Theme.accent, 0.35)

                    Label {
                        id: relRetryLbl
                        anchors.centerIn: parent
                        text: "Retry"
                        font.pixelSize: 12
                        font.weight: Font.DemiBold
                        color: Theme.accent
                    }

                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.retryRequested()
                    }
                }
            }

            ListView {
                id: releaseList

                anchors.fill: parent
                anchors.rightMargin: 8
                visible: root.tracks && root.tracks.length > 0
                clip: true
                spacing: 2
                boundsBehavior: Flickable.StopAtBounds
                model: root.tracks ? root.tracks.length : 0
                onAtYEndChanged: {
                    if (atYEnd && root.visible && count > 0 && root.hasMore && !root.loading && !root.loadingMore) {
                        Qt.callLater(() => {
                            if (releaseList.atYEnd && root.visible && releaseList.count > 0 && root.hasMore && !root.loading && !root.loadingMore)
                                root.loadMore();
                        });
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
                    opacity: hovered || pressed || releaseList.moving ? 1 : 0.35
                    Behavior on opacity { NumberAnimation { duration: 150 } }
                    background: null
                    contentItem: Rectangle {
                        implicitWidth: 4
                        radius: 2
                        color: relBar.pressed ? Theme.accent : Qt.alpha(Theme.subtext, relBar.hovered ? 0.7 : 0.42)
                    }
                }

                delegate: TmusTrackRow {
                    required property int index
                    readonly property var tr: root.tracks[index] ?? ({})
                    readonly property string tKey: Tmus.keyOf(tr?.id)

                    width: releaseList.width
                    rowHeight: root.compact ? 46 : 52
                    numberWidth: root.numberWidth
                    entry: tr
                    rowIndex: index
                    selected: index === root.cursor
                    playing: root.playingTrackId.length > 0 && tKey === root.playingTrackId
                    isPlayingAudio: root.isPlayingAudio
                    compact: root.compact
                    reducedMotion: root.reducedMotion
                    rateable: true
                    showProviderBadge: false
                    showArtistAction: true
                    rating: { void root.ratingsVersion; return Tmus.ratingOf(tr?.id); }

                    onHovered: (item, x, y) => root.rowHovered(item, x, y, index)
                    onActivated: root.trackActivated(index)
                    onArtistClicked: root.trackArtist(tr)
                    onRadioClicked: root.trackRadio(tr)
                    onLikeClicked: root.trackLike(tr)
                    onContextMenuRequested: (lx, ly) => {
                        const p = mapToItem(root, lx, ly);
                        root.trackContextMenu(tr, index, p.x, p.y);
                    }
                }

                footer: Item {
                    width: releaseList.width
                    height: root.loadingMore ? 34 : 0
                    visible: root.loadingMore

                    Label {
                        anchors.centerIn: parent
                        text: "Loading next tracks…"
                        font.pixelSize: 12
                        color: Theme.subtext
                    }
                }
            }
        }
    }
}
