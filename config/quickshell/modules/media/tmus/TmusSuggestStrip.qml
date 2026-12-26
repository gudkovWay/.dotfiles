import QtQuick
import Quickshell.Widgets
import qs.config
import qs.components
import qs.services

// Live Search Suggestions Strip (tmus suggest --json):
// Renders direct-hit artists/tracks/releases from Tmus.suggestItems + query completion chips
// while the search input is focused and matches the active query/source.
Item {
    id: root

    property var items: []
    property var queries: []
    property string currentQuery: ""
    property bool compact: false
    property bool reducedMotion: false

    signal artistClicked(var artist)
    signal trackClicked(var track)
    signal releaseClicked(var release)
    signal playlistClicked(var playlist)
    signal queryClicked(string query)

    readonly property var displayedItems: (items && items.length > 0) ? items.slice(0, compact ? 3 : 4) : []
    readonly property var displayedQueries: {
        const list = queries ?? [];
        const cur = (currentQuery || "").trim().toLowerCase();
        const out = [];
        for (let i = 0; i < list.length && out.length < (compact ? 3 : 5); ++i) {
            const q = String(list[i] ?? "").trim();
            if (q.length > 0 && q.toLowerCase() !== cur)
                out.push(q);
        }
        return out;
    }
    readonly property bool hasContent: displayedItems.length > 0 || displayedQueries.length > 0

    function _artistSubtitle(item) {
        if (!item) return "";
        if (item.kind === "artist")
            return item.subtitle ? String(item.subtitle) : "Artist";
        const a = item.artists;
        if (Array.isArray(a) && a.length > 0)
            return a.join(", ");
        if (typeof a === "string" && a.trim().length > 0)
            return a.trim();
        if (item.subtitle)
            return String(item.subtitle);
        return item.kind ? String(item.kind) : "";
    }

    function _itemTitle(item) {
        if (!item) return "";
        return String(item.title ?? item.name ?? "").trim();
    }

    function _itemArt(item) {
        if (!item) return "";
        return String(item.art_url ?? item.avatar_url ?? item.art ?? "");
    }

    function _activateItem(item) {
        if (!item) return;
        const kind = String(item.kind || "").toLowerCase();
        if (kind === "artist")
            root.artistClicked(item);
        else if (kind === "album" || kind === "single" || kind === "ep")
            root.releaseClicked(item);
        else if (kind === "playlist")
            root.playlistClicked(item);
        else
            root.trackClicked(item);
    }

    visible: hasContent
    implicitHeight: visible ? col.implicitHeight : 0

    Column {
        id: col
        width: parent.width
        spacing: 7

        // Direct-hit items (artists, tracks, releases)
        Item {
            visible: root.displayedItems.length > 0
            width: parent.width
            height: 44

            ListView {
                id: hitsRail
                anchors.fill: parent
                orientation: ListView.Horizontal
                spacing: 8
                clip: true
                boundsBehavior: Flickable.StopAtBounds
                model: root.displayedItems.length

                delegate: Rectangle {
                    id: hitCard

                    required property int index
                    readonly property var item: root.displayedItems[index] ?? ({})
                    readonly property string kind: String(item.kind || "track").toLowerCase()
                    readonly property bool isArtist: kind === "artist"
                    readonly property string artUrl: root._itemArt(item)
                    readonly property string titleTxt: root._itemTitle(item)
                    readonly property string subTxt: root._artistSubtitle(item)

                    height: 44
                    width: Math.min(root.compact ? 180 : 220, hitRow.implicitWidth + 18)
                    radius: isArtist ? 22 : 12
                    color: Qt.alpha(Theme.text, hitMouse.pressed ? 0.16 : (hitMouse.containsMouse ? 0.12 : 0.06))
                    border.width: 1
                    border.color: hitMouse.containsMouse
                        ? Qt.alpha(Theme.accent, 0.50)
                        : Qt.alpha(Theme.text, 0.10)

                    Behavior on color {
                        enabled: !root.reducedMotion
                        ColorAnimation { duration: 120 }
                    }

                    Component.onCompleted: if (artUrl) Art.fetch(artUrl)
                    onArtUrlChanged: if (artUrl) Art.fetch(artUrl)

                    Row {
                        id: hitRow
                        x: 8
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: 9

                        ClippingRectangle {
                            width: 30
                            height: 30
                            radius: hitCard.isArtist ? 15 : 7
                            anchors.verticalCenter: parent.verticalCenter
                            color: Qt.alpha(Theme.surface, 0.75)

                            Icon {
                                anchors.centerIn: parent
                                visible: hitImg.status !== Image.Ready
                                text: hitCard.isArtist ? "person" : (hitCard.kind === "album" ? "album" : "music_note")
                                font.pixelSize: 15
                                color: Theme.subtext
                            }

                            Image {
                                id: hitImg
                                anchors.fill: parent
                                source: Art.local(hitCard.artUrl)
                                sourceSize.width: 72
                                sourceSize.height: 72
                                fillMode: Image.PreserveAspectCrop
                                opacity: status === Image.Ready ? 1 : 0
                            }
                        }

                        Column {
                            anchors.verticalCenter: parent.verticalCenter
                            width: Math.min(root.compact ? 120 : 156, Math.max(hitTitleLbl.implicitWidth, hitSubLbl.implicitWidth))
                            spacing: 1

                            Label {
                                id: hitTitleLbl
                                width: parent.width
                                text: hitCard.titleTxt
                                font.pixelSize: 12
                                font.weight: Font.DemiBold
                                color: hitMouse.containsMouse ? "#ffffff" : Theme.text
                                elide: Text.ElideRight
                            }

                            Label {
                                id: hitSubLbl
                                visible: hitCard.subTxt.length > 0
                                width: parent.width
                                text: hitCard.subTxt
                                font.pixelSize: 10
                                color: hitCard.isArtist ? Qt.alpha(Theme.accent, 0.90) : Theme.subtext
                                elide: Text.ElideRight
                            }
                        }
                    }

                    MouseArea {
                        id: hitMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            Sfx.tap("click");
                            root._activateItem(hitCard.item);
                        }
                    }
                }
            }
        }

        // Autocomplete query chips (single-row bounded rail so height never overflows short screens)
        Item {
            visible: root.displayedQueries.length > 0
            width: parent.width
            height: 26

            ListView {
                anchors.fill: parent
                orientation: ListView.Horizontal
                spacing: 6
                clip: true
                boundsBehavior: Flickable.StopAtBounds
                model: root.displayedQueries

                delegate: Rectangle {
                    id: qPill
                    required property var modelData
                    readonly property string qText: String(modelData ?? "")

                    height: 26
                    width: qPillRow.implicitWidth + 16
                    radius: 13
                    color: Qt.alpha(Theme.text, qPillMouse.containsMouse ? 0.13 : 0.06)
                    border.width: 1
                    border.color: qPillMouse.containsMouse
                        ? Qt.alpha(Theme.accent, 0.42)
                        : Qt.alpha(Theme.text, 0.09)

                    Behavior on color {
                        enabled: !root.reducedMotion
                        ColorAnimation { duration: 120 }
                    }

                    Row {
                        id: qPillRow
                        anchors.centerIn: parent
                        spacing: 5

                        Icon {
                            anchors.verticalCenter: parent.verticalCenter
                            text: "search"
                            font.pixelSize: 12
                            color: qPillMouse.containsMouse ? Theme.accent : Theme.subtext
                        }

                        Label {
                            anchors.verticalCenter: parent.verticalCenter
                            text: qPill.qText
                            font.pixelSize: 11
                            font.weight: Font.Medium
                            color: qPillMouse.containsMouse ? "#ffffff" : Qt.alpha(Theme.text, 0.85)
                            width: Math.min(implicitWidth, 160)
                            elide: Text.ElideRight
                        }
                    }

                    MouseArea {
                        id: qPillMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            Sfx.tap("click");
                            root.queryClicked(qPill.qText);
                        }
                    }
                }
            }
        }
    }
}
