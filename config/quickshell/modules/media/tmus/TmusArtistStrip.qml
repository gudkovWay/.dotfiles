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

    signal artistActivated(var artist)
    signal cursorHovered(int index)

    readonly property bool hasArtists: artists && artists.length > 0

    function cleanSubtitle(raw, provTag) {
        let s = String(raw ?? "").trim();
        // Strip redundant "Artist • " / "Artist · " prefix inside an already-labeled Artists strip
        s = s.replace(/^Artist\s*[•·\-]\s*/i, "").trim();
        if (s.length > 0)
            return s;
        return provTag.length > 0 ? (provTag + " Artist") : "Artist";
    }

    implicitHeight: hasArtists ? col.implicitHeight : 0
    visible: hasArtists

    onCursorChanged: {
        if (focusedZone && cursor >= 0 && cursor < rail.count)
            rail.positionViewAtIndex(cursor, ListView.Contain);
    }
    onFocusedZoneChanged: {
        if (focusedZone && cursor >= 0 && cursor < rail.count)
            rail.positionViewAtIndex(cursor, ListView.Contain);
    }

    Column {
        id: col

        width: parent.width
        spacing: 6

        // Quiet uppercase tracked section header
        Row {
            width: parent.width
            spacing: 8

            Label {
                text: root.headerTitle + " · " + (root.artists ? root.artists.length : 0)
                font.pixelSize: 10
                font.weight: Font.DemiBold
                font.letterSpacing: 0.9
                color: root.focusedZone ? Theme.accent : Qt.alpha(Theme.subtext, 0.85)
                Behavior on color { ColorAnimation { duration: 140 } }
            }

            Label {
                visible: root.focusedZone && !root.compact
                text: "h/l · ←/→ select · Enter / Ctrl+L profile"
                font.pixelSize: 10
                font.weight: Font.Normal
                color: Qt.alpha(Theme.subtext, 0.72)
            }
        }

        // Horizontal artist chip rail with peeking right card edge (BentoCardStack primitive)
        ListView {
            id: rail

            width: parent.width
            height: root.compact ? 54 : 60
            orientation: ListView.Horizontal
            spacing: 8
            clip: true
            boundsBehavior: Flickable.StopAtBounds
            model: root.artists ? root.artists.length : 0

            delegate: Item {
                id: card

                required property int index
                readonly property var rawItem: root.artists[index] ?? ({})
                readonly property var artist: rawItem.artist ? rawItem.artist : rawItem
                readonly property string reason: rawItem.reason ?? ""
                readonly property bool selected: root.focusedZone && index === root.cursor
                readonly property string artUrl: artist.art_url ?? ""
                readonly property string prov: artist.provider ?? artist.id?.provider ?? ""
                readonly property string provTag: prov === "ytmusic" ? "YTM" : prov === "soundcloud" ? "SC" : ""
                readonly property color provColor: prov === "ytmusic" ? "#ff5c5c" : prov === "soundcloud" ? "#ff8533" : Theme.subtext

                width: root.compact ? 164 : 206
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
                    Behavior on scale { NumberAnimation { duration: 90; easing.type: Easing.OutCubic } }
                    Behavior on color { ColorAnimation { duration: 140 } }
                    Behavior on border.color { ColorAnimation { duration: 140 } }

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
                    onEntered: root.cursorHovered(card.index)
                    onClicked: {
                        Sfx.tap("click");
                        root.artistActivated(card.artist);
                    }
                }
            }
        }
    }
}
