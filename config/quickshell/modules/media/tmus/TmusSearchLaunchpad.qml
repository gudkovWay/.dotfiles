import QtQuick
import Quickshell.Widgets
import qs.config
import qs.components
import qs.services

// Empty-Search Launchpad: Recent/Suggested Artists (circular pills) + Recent Searches (history chips)
// Shown across For You, Queue, and Library when Search is focused with empty query or navigated into via Down.
Item {
    id: root

    property var recentArtists: [] // [{ provider, id, name, art_url, subtitle }]
    property var recentSearches: [] // [string]
    property var fallbackArtists: [] // Tmus.recommendFeed?.artists_for_you ?? [] when recentArtists is empty
    property bool compact: false
    property bool reducedMotion: false
    property bool keyboardActive: false
    property int cursor: -1

    signal artistClicked(var artist)
    signal searchClicked(string query)
    signal searchRemoved(string query)
    signal clearSearchesClicked()
    signal artistRemoved(var artist)

    readonly property bool showingFallbackArtists: !(recentArtists && recentArtists.length > 0) && (fallbackArtists && fallbackArtists.length > 0)
    readonly property var displayedArtists: (recentArtists && recentArtists.length > 0)
        ? recentArtists
        : (fallbackArtists ? fallbackArtists.slice(0, 8) : [])
    readonly property var displayedSearches: recentSearches ? recentSearches.slice(0, compact ? 4 : 6) : []
    readonly property bool hasContent: displayedArtists.length > 0 || displayedSearches.length > 0
    readonly property bool artistRailOverflow: artistRail.contentWidth > artistRail.width + 2

    property real _railTargetX: 0

    function unwrapArtist(raw) {
        if (!raw)
            return ({});
        return raw.artist ? raw.artist : raw;
    }

    function itemCount() {
        return displayedArtists.length + displayedSearches.length;
    }

    function activateAt(idx) {
        if (idx < 0 || idx >= itemCount())
            return;
        if (idx < displayedArtists.length) {
            Sfx.tap("click");
            root.artistClicked(unwrapArtist(displayedArtists[idx]));
        } else {
            const q = String(displayedSearches[idx - displayedArtists.length] ?? "");
            if (q.length > 0) {
                Sfx.tap("click");
                root.searchClicked(q);
            }
        }
    }

    function scrollArtistRailBy(deltaPx) {
        if (!artistRailOverflow)
            return;
        const maxX = Math.max(0, artistRail.contentWidth - artistRail.width);
        const base = artistRailAnim.running ? _railTargetX : artistRail.contentX;
        const clamped = Math.max(artistRail.originX, Math.min(artistRail.originX + maxX, base + deltaPx));
        _railTargetX = clamped;
        if (root.reducedMotion || Math.abs(clamped - artistRail.contentX) < 1) {
            artistRailAnim.stop();
            artistRail.contentX = clamped;
            return;
        }
        artistRailAnim.stop();
        artistRailAnim.to = clamped;
        artistRailAnim.start();
    }

    onCursorChanged: {
        if (keyboardActive && cursor >= 0 && cursor < artistRail.count) {
            artistRailAnim.stop();
            artistRail.positionViewAtIndex(cursor, ListView.Contain);
        }
    }
    onKeyboardActiveChanged: {
        if (keyboardActive && cursor >= 0 && cursor < artistRail.count) {
            artistRailAnim.stop();
            artistRail.positionViewAtIndex(cursor, ListView.Contain);
        }
    }

    visible: hasContent
    implicitHeight: visible ? col.implicitHeight : 0

    NumberAnimation {
        id: artistRailAnim
        target: artistRail
        property: "contentX"
        duration: 160
        easing.type: Easing.OutCubic
    }

    Column {
        id: col
        width: parent.width
        spacing: 8

        // Recent / Suggested Artists circular avatar pills
        Column {
            visible: root.displayedArtists.length > 0
            width: parent.width
            spacing: 5

            Row {
                width: parent.width
                spacing: 8

                Label {
                    anchors.verticalCenter: parent.verticalCenter
                    text: root.showingFallbackArtists ? "SUGGESTED ARTISTS" : "RECENT ARTISTS"
                    font.pixelSize: 10
                    font.weight: Font.DemiBold
                    font.letterSpacing: 0.9
                    color: (root.keyboardActive && root.cursor >= 0 && root.cursor < root.displayedArtists.length)
                        ? Theme.accent
                        : Qt.alpha(Theme.subtext, 0.82)
                }

                Label {
                    visible: root.keyboardActive && !root.compact && root.cursor >= 0 && root.cursor < root.displayedArtists.length
                    anchors.verticalCenter: parent.verticalCenter
                    text: "j/k · Enter open · ↑ search"
                    font.pixelSize: 10
                    color: Qt.alpha(Theme.subtext, 0.68)
                }
            }

            Item {
                width: parent.width
                height: 36

                WheelHandler {
                    target: null
                    acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
                    onWheel: event => {
                        if (!root.artistRailOverflow) {
                            event.accepted = false;
                            return;
                        }
                        const dx = event.angleDelta.x;
                        const dy = event.angleDelta.y;
                        const primary = Math.abs(dx) > Math.abs(dy) ? -dx : -dy;
                        if (primary === 0) {
                            event.accepted = false;
                            return;
                        }
                        root.scrollArtistRailBy(primary * 0.8);
                        event.accepted = true;
                    }
                }

                ListView {
                    id: artistRail

                    anchors.fill: parent
                    orientation: ListView.Horizontal
                    spacing: 6
                    clip: true
                    cacheBuffer: 320
                    boundsBehavior: Flickable.StopAtBounds
                    model: root.displayedArtists.length
                    onMovementStarted: artistRailAnim.stop()

                    delegate: Rectangle {
                        id: chip

                        required property int index
                        readonly property var art: root.unwrapArtist(root.displayedArtists[index])
                        readonly property string prov: art.provider ?? art.id?.provider ?? ""
                        readonly property color provColor: prov === "ytmusic"
                            ? (Theme.light ? "#c92a2a" : "#ff5c5c")
                            : prov === "soundcloud"
                                ? (Theme.light ? "#c2410c" : "#ff8533")
                                : Theme.subtext
                        readonly property string artUrl: art.art_url ?? art.avatar_url ?? ""
                        readonly property bool kbSelected: root.keyboardActive && root.cursor === index
                        readonly property bool hovered: chipHover.hovered || chipMouse.containsMouse || rmArtMouse.containsMouse
                        readonly property bool canRemove: !root.showingFallbackArtists

                        height: 36
                        width: chipRow.implicitWidth + (canRemove ? 10 : 16)
                        radius: 18
                        color: kbSelected
                            ? Qt.alpha(Theme.accent, 0.18)
                            : Qt.alpha(Theme.surface, hovered ? 0.96 : 0.80)
                        border.width: kbSelected ? 1.5 : 1
                        border.color: kbSelected
                            ? Theme.accent
                            : Qt.alpha(hovered ? Theme.accent : Theme.text, hovered ? 0.45 : 0.09)
                        Behavior on color {
                            enabled: !root.reducedMotion
                            ColorAnimation { duration: 120 }
                        }

                        Component.onCompleted: if (artUrl) Art.fetch(artUrl)
                        onArtUrlChanged: if (artUrl) Art.fetch(artUrl)

                        HoverHandler { id: chipHover }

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
                                font.weight: chip.kbSelected ? Font.DemiBold : Font.Medium
                                color: (chip.kbSelected || chip.hovered) ? Theme.accent : Theme.text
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

                            // Subtle hover remove pill for Recent Artists
                            Rectangle {
                                visible: chip.canRemove
                                width: 20
                                height: 20
                                radius: 10
                                anchors.verticalCenter: parent.verticalCenter
                                color: rmArtMouse.containsMouse ? Qt.alpha(Theme.urgent, 0.18) : "transparent"
                                opacity: chip.hovered || chip.kbSelected ? 1 : 0.45
                                Behavior on opacity {
                                    enabled: !root.reducedMotion
                                    NumberAnimation { duration: 120 }
                                }

                                Icon {
                                    anchors.centerIn: parent
                                    text: "close"
                                    font.pixelSize: 12
                                    color: rmArtMouse.containsMouse ? Theme.urgent : Qt.alpha(Theme.subtext, 0.72)
                                }

                                MouseArea {
                                    id: rmArtMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: mouse => {
                                        mouse.accepted = true;
                                        Sfx.tap("click");
                                        root.artistRemoved(chip.art);
                                    }
                                }
                            }
                        }
                    }
                }

                // Left fade
                Rectangle {
                    z: 2
                    anchors.left: parent.left
                    anchors.top: parent.top
                    anchors.bottom: parent.bottom
                    width: 24
                    visible: root.artistRailOverflow
                    opacity: artistRail.atXBeginning ? 0 : 1
                    Behavior on opacity {
                        enabled: !root.reducedMotion
                        NumberAnimation { duration: 140 }
                    }
                    gradient: Gradient {
                        orientation: Gradient.Horizontal
                        GradientStop { position: 0.0; color: Qt.alpha(Theme.bg, 0.90) }
                        GradientStop { position: 1.0; color: Qt.alpha(Theme.bg, 0.0) }
                    }
                }

                // Right fade
                Rectangle {
                    z: 2
                    anchors.right: parent.right
                    anchors.top: parent.top
                    anchors.bottom: parent.bottom
                    width: 30
                    visible: root.artistRailOverflow
                    opacity: artistRail.atXEnd ? 0 : 1
                    Behavior on opacity {
                        enabled: !root.reducedMotion
                        NumberAnimation { duration: 140 }
                    }
                    gradient: Gradient {
                        orientation: Gradient.Horizontal
                        GradientStop { position: 0.0; color: Qt.alpha(Theme.bg, 0.0) }
                        GradientStop { position: 1.0; color: Qt.alpha(Theme.bg, 0.92) }
                    }
                }
            }
        }

        // Recent Searches history chips with unified hover state, 20x20 delete pill & Clear All
        Column {
            visible: root.displayedSearches.length > 0
            width: parent.width
            spacing: 5

            Item {
                width: parent.width
                height: 16

                Label {
                    anchors.left: parent.left
                    anchors.verticalCenter: parent.verticalCenter
                    text: "RECENT SEARCHES"
                    font.pixelSize: 10
                    font.weight: Font.DemiBold
                    font.letterSpacing: 0.9
                    color: (root.keyboardActive && root.cursor >= root.displayedArtists.length)
                        ? Theme.accent
                        : Qt.alpha(Theme.subtext, 0.82)
                }

                Rectangle {
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    height: 18
                    width: clearLbl.implicitWidth + 10
                    radius: 5
                    color: clearSearchMouse.containsMouse ? Qt.alpha(Theme.urgent, 0.14) : "transparent"

                    Label {
                        id: clearLbl
                        anchors.centerIn: parent
                        text: "Clear"
                        font.pixelSize: 10
                        font.weight: Font.Medium
                        color: clearSearchMouse.containsMouse ? Theme.urgent : Qt.alpha(Theme.subtext, 0.78)
                    }

                    MouseArea {
                        id: clearSearchMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            Sfx.tap("click");
                            root.clearSearchesClicked();
                        }
                    }
                }
            }

            Flow {
                width: parent.width
                spacing: 6

                Repeater {
                    model: root.displayedSearches

                    Rectangle {
                        id: qChip

                        required property var modelData
                        required property int index
                        readonly property string qText: String(modelData ?? "")
                        readonly property int linearIndex: root.displayedArtists.length + index
                        readonly property bool kbSelected: root.keyboardActive && root.cursor === linearIndex
                        readonly property bool chipHovered: qHover.hovered || qMouse.containsMouse || rmQMouse.containsMouse

                        height: 28
                        width: qRow.implicitWidth + 12
                        radius: 8
                        color: kbSelected
                            ? Qt.alpha(Theme.accent, 0.18)
                            : Qt.alpha(Theme.surface, chipHovered ? 0.96 : 0.72)
                        border.width: kbSelected ? 1.5 : 1
                        border.color: kbSelected
                            ? Theme.accent
                            : Qt.alpha(Theme.text, chipHovered ? 0.18 : 0.08)
                        Behavior on color {
                            enabled: !root.reducedMotion
                            ColorAnimation { duration: 120 }
                        }

                        HoverHandler { id: qHover }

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
                                color: qChip.kbSelected ? Theme.accent : Theme.subtext
                            }

                            Label {
                                anchors.verticalCenter: parent.verticalCenter
                                text: qChip.qText
                                font.pixelSize: 11
                                font.weight: qChip.kbSelected ? Font.DemiBold : Font.Normal
                                color: qChip.kbSelected ? Theme.accent : (qChip.chipHovered ? Theme.text : Theme.subtext)
                                width: Math.min(implicitWidth, 140)
                                elide: Text.ElideRight
                            }

                            // 20x20 rounded delete pill with clean hover feedback
                            Rectangle {
                                width: 20
                                height: 20
                                radius: 10
                                anchors.verticalCenter: parent.verticalCenter
                                color: rmQMouse.containsMouse ? Qt.alpha(Theme.urgent, 0.18) : "transparent"

                                Icon {
                                    anchors.centerIn: parent
                                    text: "close"
                                    font.pixelSize: 12
                                    color: rmQMouse.containsMouse ? Theme.urgent : Qt.alpha(Theme.subtext, 0.72)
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
