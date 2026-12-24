import QtQuick
import Quickshell.Widgets
import qs.config
import qs.components
import qs.services

// Empty-Search Launchpad: Recent Artists (circular pills) + Recent Searches (history chips)
// Shown when Search is focused with empty query so favorite artists are 1 click/tap away.
Item {
    id: root

    property var recentArtists: [] // [{ provider, id, name, art_url, subtitle }]
    property var recentSearches: [] // [string]
    property bool compact: false
    property bool reducedMotion: false

    signal artistClicked(var artist)
    signal searchClicked(string query)
    signal searchRemoved(string query)

    readonly property bool hasContent: (recentArtists && recentArtists.length > 0) || (recentSearches && recentSearches.length > 0)

    visible: hasContent
    implicitHeight: visible ? col.implicitHeight : 0

    Column {
        id: col
        width: parent.width
        spacing: 8

        // Recent Artists circular avatar pills
        Column {
            visible: root.recentArtists && root.recentArtists.length > 0
            width: parent.width
            spacing: 5

            Label {
                text: "RECENT ARTISTS"
                font.pixelSize: 10
                font.weight: Font.DemiBold
                font.letterSpacing: 0.9
                color: Qt.alpha(Theme.subtext, 0.82)
            }

            ListView {
                width: parent.width
                height: 36
                orientation: ListView.Horizontal
                spacing: 6
                clip: true
                boundsBehavior: Flickable.StopAtBounds
                model: root.recentArtists ? root.recentArtists.length : 0

                delegate: Rectangle {
                    id: chip

                    required property int index
                    readonly property var art: root.recentArtists[index] ?? ({})
                    readonly property string prov: art.provider ?? art.id?.provider ?? ""
                    readonly property color provColor: prov === "ytmusic" ? "#ff5c5c" : prov === "soundcloud" ? "#ff8533" : Theme.subtext
                    readonly property string artUrl: art.art_url ?? ""

                    height: 36
                    width: chipRow.implicitWidth + 16
                    radius: 18
                    color: Qt.alpha(Theme.surface, chipMouse.containsMouse ? 0.96 : 0.80)
                    border.width: 1
                    border.color: Qt.alpha(chipMouse.containsMouse ? Theme.accent : Theme.text, chipMouse.containsMouse ? 0.45 : 0.09)
                    Behavior on color { ColorAnimation { duration: 120 } }

                    Component.onCompleted: if (artUrl) Art.fetch(artUrl)

                    Row {
                        id: chipRow
                        x: 5
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: 7

                        ClippingRectangle {
                            id: rcAv
                            width: 26
                            height: 26
                            radius: 13
                            anchors.verticalCenter: parent.verticalCenter
                            color: Qt.alpha(Theme.text, 0.08)

                            Icon {
                                anchors.centerIn: parent
                                visible: rcImg.status !== Image.Ready
                                text: "person"
                                font.pixelSize: 14
                                color: Theme.subtext
                            }

                            Image {
                                id: rcImg
                                anchors.fill: parent
                                source: Art.local(chip.artUrl)
                                sourceSize.width: 64
                                sourceSize.height: 64
                                fillMode: Image.PreserveAspectCrop
                                opacity: status === Image.Ready ? 1 : 0
                            }

                            Rectangle {
                                anchors.fill: parent
                                radius: rcAv.radius
                                color: "transparent"
                                border.width: 1
                                border.color: Qt.alpha(Theme.text, 0.14)
                            }
                        }

                        Label {
                            anchors.verticalCenter: parent.verticalCenter
                            text: chip.art.name ?? ""
                            font.pixelSize: 12
                            font.weight: Font.Medium
                            color: chipMouse.containsMouse ? Theme.accent : Theme.text
                            width: Math.min(implicitWidth, 120)
                            elide: Text.ElideRight
                        }

                        Rectangle {
                            visible: chip.prov.length > 0
                            anchors.verticalCenter: parent.verticalCenter
                            width: 6
                            height: 6
                            radius: 3
                            color: chip.provColor
                        }
                    }

                    MouseArea {
                        id: chipMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            Sfx.tap("click");
                            root.artistClicked(chip.art);
                        }
                    }
                }
            }
        }

        // Recent Searches history chips with hover × delete
        Column {
            visible: root.recentSearches && root.recentSearches.length > 0
            width: parent.width
            spacing: 5

            Label {
                text: "RECENT SEARCHES"
                font.pixelSize: 10
                font.weight: Font.DemiBold
                font.letterSpacing: 0.9
                color: Qt.alpha(Theme.subtext, 0.82)
            }

            Flow {
                width: parent.width
                spacing: 6

                Repeater {
                    model: root.recentSearches ? root.recentSearches.slice(0, root.compact ? 4 : 6) : []

                    Rectangle {
                        id: qChip
                        required property var modelData
                        readonly property string qText: String(modelData ?? "")

                        height: 26
                        width: qRow.implicitWidth + 14
                        radius: 8
                        color: Qt.alpha(Theme.surface, qMouse.containsMouse || rmQMouse.containsMouse ? 0.96 : 0.72)
                        border.width: 1
                        border.color: Qt.alpha(Theme.text, qMouse.containsMouse ? 0.16 : 0.08)

                        MouseArea {
                            id: qMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                Sfx.tap("click");
                                root.searchClicked(qChip.qText);
                            }
                        }

                        Row {
                            id: qRow
                            anchors.centerIn: parent
                            spacing: 5

                            Icon {
                                anchors.verticalCenter: parent.verticalCenter
                                text: "history"
                                font.pixelSize: 13
                                color: Theme.subtext
                            }

                            Label {
                                anchors.verticalCenter: parent.verticalCenter
                                text: qChip.qText
                                font.pixelSize: 11
                                font.weight: Font.Normal
                                color: qMouse.containsMouse ? Theme.text : Theme.subtext
                                width: Math.min(implicitWidth, 140)
                                elide: Text.ElideRight
                            }

                            Item {
                                width: 14
                                height: 14
                                anchors.verticalCenter: parent.verticalCenter

                                Icon {
                                    anchors.centerIn: parent
                                    text: "close"
                                    font.pixelSize: 12
                                    color: rmQMouse.containsMouse ? Theme.urgent : Qt.alpha(Theme.subtext, 0.65)
                                }

                                MouseArea {
                                    id: rmQMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: mouse => {
                                        mouse.accepted = true;
                                        Sfx.tap("click");
                                        root.searchRemoved(qChip.qText);
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
