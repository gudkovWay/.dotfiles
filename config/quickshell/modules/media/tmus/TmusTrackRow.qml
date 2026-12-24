import QtQuick
import Quickshell.Widgets
import qs.config
import qs.components
import qs.services

Item {
    id: root

    property var entry: ({})
    property int rowIndex: 0
    property int rowHeight: 52
    property int numberWidth: 26
    property bool selected: false
    property bool playing: false
    property bool isPlayingAudio: false
    property bool compact: false
    property bool reducedMotion: false
    property bool rateable: true
    property bool removable: false
    property bool showProviderBadge: true
    property bool showArtistAction: true
    property string subtitleOverride: ""
    property string reasonTag: ""
    property string badgeGlyph: ""
    property color badgeGlyphColor: "#ff8533"
    property string rating: "none" // "none" | "liked" | "disliked"

    signal hovered(Item item, real x, real y)
    signal activated()
    signal artistClicked()
    signal artistRefClicked(var refObj)
    signal queueNextClicked()
    signal radioClicked()
    signal likeClicked()
    signal removeClicked()
    signal contextMenuRequested(real localX, real localY)

    readonly property var track: entry && entry.track ? entry.track : (entry ?? ({}))
    readonly property string artUrl: track.art_url ?? track.art ?? ""
    readonly property string titleText: track.title ?? entry?.title ?? ""
    readonly property string providerId: {
        const id = track ? track.id : null;
        if (!id)
            return "";
        return typeof id === "string" ? id.split(":")[0] : (id.provider ?? "");
    }
    readonly property string providerTag: providerId === "ytmusic" ? "YTM" : providerId === "soundcloud" ? "SC" : providerId === "local" ? "LOC" : ""
    readonly property color providerColor: providerId === "ytmusic" ? "#ff5c5c" : providerId === "soundcloud" ? "#ff8533" : Theme.subtext

    readonly property var artistRefs: {
        const refs = track ? track.artist_refs : null;
        if (refs && refs.length > 0)
            return refs;
        return [];
    }

    readonly property string artistDisplay: {
        const value = track ? track.artists : null;
        if (value === null || value === undefined)
            return "";
        if (typeof value === "string")
            return value;
        if (value.length === undefined)
            return String(value);
        const names = [];
        for (let i = 0; i < value.length; ++i) {
            const name = String(value[i] ?? "").trim();
            if (name.length)
                names.push(name);
        }
        return names.join(", ");
    }

    readonly property string statsSuffix: {
        const parts = [];
        const p = track ? track.plays : null;
        if (typeof p === "number" && p > 0) {
            if (p >= 1000000)
                parts.push((p / 1000000).toFixed(p >= 10000000 ? 0 : 1) + "M plays");
            else if (p >= 1000)
                parts.push((p / 1000).toFixed(p >= 10000 ? 0 : 1) + "K plays");
            else
                parts.push(String(p) + " plays");
        }
        if (track && track.year && String(track.year).length > 0)
            parts.push(String(track.year));
        return parts.join(" · ");
    }

    readonly property string baseSubtitle: subtitleOverride.length > 0 ? subtitleOverride : artistDisplay
    readonly property string metaSuffix: reasonTag.length > 0 ? reasonTag : statsSuffix

    readonly property string durationText: {
        const d = track ? track.duration : null;
        if (d === null || d === undefined)
            return "";
        let total = 0;
        if (typeof d === "number")
            total = d;
        else if (typeof d === "object" && d.secs !== undefined)
            total = Math.floor(d.secs + (d.nanos || 0) / 1e9);
        else
            return "";
        if (!(total > 0))
            return "";
        const h = Math.floor(total / 3600);
        const m = Math.floor((total % 3600) / 60);
        const s = String(total % 60).padStart(2, "0");
        return h > 0 ? (h + ":" + String(m).padStart(2, "0") + ":" + s) : (m + ":" + s);
    }

    readonly property bool isHovered: rowMouse.containsMouse || artistMouse.containsMouse || actionsHover.hovered
    readonly property bool showHoverActions: selected || isHovered

    height: rowHeight

    Component.onCompleted: if (artUrl) Art.fetch(artUrl)
    onArtUrlChanged: if (artUrl) Art.fetch(artUrl)

    // 4-state background surface: idle | selected | playing | playing+selected
    Rectangle {
        id: bg

        anchors.fill: parent
        radius: 10
        color: root.playing
            ? Qt.alpha(Theme.accent, rowMouse.pressed ? 0.28 : (root.selected ? 0.22 : 0.12))
            : Qt.alpha(Theme.text, rowMouse.pressed ? 0.13 : (root.selected ? 0.08 : 0.0))
        border.width: root.selected ? 1 : 0
        border.color: root.playing
            ? Qt.alpha(Theme.accent, 0.48)
            : Qt.alpha(Theme.text, 0.14)

        Behavior on color {
            enabled: !root.reducedMotion
            ColorAnimation { duration: 140 }
        }
        Behavior on border.color {
            enabled: !root.reducedMotion
            ColorAnimation { duration: 140 }
        }
    }

    // Crisp left accent rail for keyboard-selected row
    Rectangle {
        x: 3
        width: 3
        height: 22
        radius: 1.5
        anchors.verticalCenter: parent.verticalCenter
        color: Theme.accent
        opacity: root.selected ? 1 : 0
        scale: root.selected ? 1 : 0.5
        Behavior on opacity {
            enabled: !root.reducedMotion
            NumberAnimation { duration: 140 }
        }
        Behavior on scale {
            enabled: !root.reducedMotion
            NumberAnimation { duration: 160; easing.type: Easing.OutCubic }
        }
    }

    // Base row MouseArea
    MouseArea {
        id: rowMouse

        anchors.fill: parent
        hoverEnabled: true
        acceptedButtons: Qt.LeftButton | Qt.RightButton
        cursorShape: Qt.PointingHandCursor
        onPositionChanged: mouse => root.hovered(rowMouse, mouse.x, mouse.y)
        onClicked: mouse => {
            if (mouse.button === Qt.RightButton)
                root.contextMenuRequested(mouse.x, mouse.y);
            else
                root.activated();
        }
    }

    // Left slot: track index | play_arrow | animated 3-bar equalizer
    Item {
        id: indexSlot

        x: 10
        width: root.numberWidth
        height: parent.height

        Label {
            anchors.fill: parent
            horizontalAlignment: Text.AlignRight
            visible: !root.playing && !root.selected
            text: root.rowIndex + 1
            font.pixelSize: 12
            color: Theme.subtext
        }

        Icon {
            anchors.centerIn: parent
            visible: root.selected && !root.playing
            text: "play_arrow"
            font.pixelSize: 18
            color: Theme.text
        }

        Icon {
            anchors.centerIn: parent
            visible: root.playing && root.reducedMotion
            text: "graphic_eq"
            font.pixelSize: 17
            color: Theme.accent
        }

        Row {
            id: eqBars

            visible: root.playing && !root.reducedMotion
            anchors.centerIn: parent
            spacing: 2
            height: 14

            Repeater {
                model: [
                    { minH: 4, maxH: 13, dur: 460 },
                    { minH: 5, maxH: 14, dur: 360 },
                    { minH: 3, maxH: 11, dur: 520 }
                ]

                Rectangle {
                    id: eqBar

                    required property var modelData
                    required property int index

                    width: 2.5
                    height: root.isPlayingAudio ? modelData.minH : 3
                    radius: 1.25
                    anchors.bottom: parent.bottom
                    color: Theme.accent

                    SequentialAnimation on height {
                        running: root.playing && root.isPlayingAudio && !root.reducedMotion && root.visible
                        loops: Animation.Infinite

                        NumberAnimation {
                            to: eqBar.modelData.maxH
                            duration: eqBar.modelData.dur
                            easing.type: Easing.InOutQuad
                        }
                        NumberAnimation {
                            to: eqBar.modelData.minH
                            duration: eqBar.modelData.dur * 0.9
                            easing.type: Easing.InOutQuad
                        }
                    }
                }
            }
        }
    }

    // Artwork with explicit art.radius hairline + fallback
    ClippingRectangle {
        id: art

        readonly property int artSize: root.compact ? 34 : 38

        anchors.left: indexSlot.right
        anchors.leftMargin: 8
        anchors.verticalCenter: parent.verticalCenter
        width: artSize
        height: artSize
        radius: 6
        color: Theme.surface

        Icon {
            anchors.centerIn: parent
            visible: coverImg.status !== Image.Ready
            text: "music_note"
            font.pixelSize: 16
            color: Qt.alpha(Theme.subtext, 0.42)
        }

        Image {
            id: coverImg

            anchors.fill: parent
            source: Art.local(root.artUrl)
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
            radius: art.radius
            color: "transparent"
            border.width: 1
            border.color: Qt.alpha(Theme.text, 0.11)
        }
    }

    // Title + Provider/Repost badge + Clickable Artist(s) + Stats/Reason suffix
    Column {
        anchors.left: art.right
        anchors.leftMargin: 11
        anchors.right: rightCluster.left
        anchors.rightMargin: 8
        anchors.verticalCenter: parent.verticalCenter
        spacing: 2

        Label {
            width: parent.width
            text: root.titleText
            font.pixelSize: root.compact ? 13 : 14
            font.weight: root.playing ? Font.DemiBold : Font.Medium
            color: root.playing ? Theme.accent : Theme.text
            elide: Text.ElideRight
        }

        Row {
            id: subRow
            width: parent.width
            spacing: 6
            clip: true

            // Optional SC repost/like micro-glyph
            Icon {
                id: glyphMark
                visible: root.badgeGlyph.length > 0
                anchors.verticalCenter: parent.verticalCenter
                text: root.badgeGlyph
                font.pixelSize: 13
                color: root.badgeGlyphColor
            }

            // Dark-backed micro provider badge
            Rectangle {
                id: provBadge

                visible: root.showProviderBadge && root.providerTag.length > 0
                anchors.verticalCenter: parent.verticalCenter
                width: badgeLabel.implicitWidth + 8
                height: 15
                radius: 4
                color: Qt.alpha(Theme.bg, 0.78)
                border.width: 1
                border.color: Qt.alpha(root.providerColor, root.providerId === "local" ? 0.22 : 0.40)

                Label {
                    id: badgeLabel
                    anchors.centerIn: parent
                    text: root.providerTag
                    font.pixelSize: 9
                    font.weight: Font.DemiBold
                    color: root.providerColor
                }
            }

            // Individually clickable collaborator links when artist_refs.length > 1 (and no override)
            Row {
                id: collabRow
                visible: root.showArtistAction && root.subtitleOverride.length === 0 && root.artistRefs.length > 1
                anchors.verticalCenter: parent.verticalCenter
                spacing: 0

                Repeater {
                    model: root.artistRefs.length

                    Row {
                        required property int index
                        readonly property var refObj: root.artistRefs[index] ?? ({})

                        anchors.verticalCenter: parent.verticalCenter

                        Label {
                            visible: index > 0
                            anchors.verticalCenter: parent.verticalCenter
                            text: ", "
                            font.pixelSize: 12
                            font.weight: Font.Normal
                            color: Theme.subtext
                        }

                        Item {
                            width: Math.min(130, collabLbl.implicitWidth)
                            height: 16
                            anchors.verticalCenter: parent.verticalCenter

                            Label {
                                id: collabLbl
                                anchors.verticalCenter: parent.verticalCenter
                                width: parent.width
                                text: refObj.name ?? ""
                                font.pixelSize: 12
                                font.weight: Font.Normal
                                font.underline: collabMouse.containsMouse
                                color: collabMouse.containsMouse ? Theme.text : Theme.subtext
                                elide: Text.ElideRight
                            }

                            MouseArea {
                                id: collabMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onPositionChanged: mouse => root.hovered(collabMouse, mouse.x, mouse.y)
                                onClicked: mouse => {
                                    mouse.accepted = true;
                                    Sfx.tap("click");
                                    root.artistRefClicked(refObj);
                                }
                            }
                        }
                    }
                }
            }

            // Standard single clickable Artist Subtitle
            Item {
                id: singleArtistWrap
                visible: !collabRow.visible && root.baseSubtitle.length > 0
                readonly property real usedBefore: (glyphMark.visible ? glyphMark.width + 6 : 0) + (provBadge.visible ? provBadge.width + 6 : 0)
                readonly property real maxW: Math.max(0, subRow.width - usedBefore - (metaSuffixLbl.visible ? Math.min(180, metaSuffixLbl.implicitWidth + 14) : 0))

                width: Math.min(maxW, subLabel.implicitWidth)
                height: 16
                anchors.verticalCenter: parent.verticalCenter

                Label {
                    id: subLabel

                    anchors.verticalCenter: parent.verticalCenter
                    width: parent.width
                    text: root.baseSubtitle
                    font.pixelSize: 12
                    font.weight: Font.Normal
                    font.underline: root.showArtistAction && artistMouse.containsMouse
                    color: root.showArtistAction && artistMouse.containsMouse ? Theme.text : Theme.subtext
                    elide: Text.ElideRight
                    Behavior on color { ColorAnimation { duration: 120 } }
                }

                MouseArea {
                    id: artistMouse

                    anchors.fill: parent
                    enabled: root.showArtistAction && root.baseSubtitle.length > 0
                    hoverEnabled: true
                    cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                    onPositionChanged: mouse => root.hovered(artistMouse, mouse.x, mouse.y)
                    onClicked: mouse => {
                        mouse.accepted = true;
                        Sfx.tap("click");
                        root.artistClicked();
                    }
                }
            }

            // Quiet stats / reason tag suffix (e.g. "· 142K plays · 2024" or "· Because you replay daryana")
            Label {
                id: metaSuffixLbl
                visible: root.metaSuffix.length > 0 && !root.compact
                anchors.verticalCenter: parent.verticalCenter
                text: (singleArtistWrap.visible || collabRow.visible ? "· " : "") + root.metaSuffix
                font.pixelSize: 11
                font.weight: Font.Normal
                color: Qt.alpha(Theme.subtext, 0.72)
                elide: Text.ElideRight
            }
        }
    }

    // Right cluster: Hover Quick Actions (Play Next / Artist / Radio / Remove) + Like Heart + Duration
    Row {
        id: rightCluster

        anchors.right: parent.right
        anchors.rightMargin: 10
        anchors.verticalCenter: parent.verticalCenter
        spacing: 2

        HoverHandler { id: actionsHover }

        // Play Next quick icon (non-queue rateable tracks)
        Rectangle {
            visible: root.rateable && !root.removable && !root.compact
            width: 26
            height: 26
            radius: 7
            anchors.verticalCenter: parent.verticalCenter
            color: Qt.alpha(Theme.text, nextMouse.containsMouse ? 0.14 : 0)
            opacity: root.showHoverActions ? 1 : 0
            Behavior on opacity {
                enabled: !root.reducedMotion
                NumberAnimation { duration: 140 }
            }

            Icon {
                anchors.centerIn: parent
                text: "queue_play_next"
                font.pixelSize: 16
                color: nextMouse.containsMouse ? Theme.accent : Theme.subtext
            }

            MouseArea {
                id: nextMouse
                anchors.fill: parent
                hoverEnabled: true
                enabled: root.showHoverActions
                cursorShape: Qt.PointingHandCursor
                onPositionChanged: mouse => root.hovered(nextMouse, mouse.x, mouse.y)
                onClicked: {
                    Sfx.tap("click");
                    root.queueNextClicked();
                }
            }
        }

        // Go to Artist quick icon
        Rectangle {
            visible: root.showArtistAction && !root.compact
            width: 26
            height: 26
            radius: 7
            anchors.verticalCenter: parent.verticalCenter
            color: Qt.alpha(Theme.text, goArtistMouse.containsMouse ? 0.14 : 0)
            opacity: root.showHoverActions ? 1 : 0
            Behavior on opacity {
                enabled: !root.reducedMotion
                NumberAnimation { duration: 140 }
            }

            Icon {
                anchors.centerIn: parent
                text: "person"
                font.pixelSize: 16
                fill: goArtistMouse.containsMouse ? 1 : 0
                color: goArtistMouse.containsMouse ? Theme.accent : Theme.subtext
            }

            MouseArea {
                id: goArtistMouse
                anchors.fill: parent
                hoverEnabled: true
                enabled: root.showHoverActions
                cursorShape: Qt.PointingHandCursor
                onPositionChanged: mouse => root.hovered(goArtistMouse, mouse.x, mouse.y)
                onClicked: {
                    Sfx.tap("click");
                    root.artistClicked();
                }
            }
        }

        // Start Radio quick icon
        Rectangle {
            visible: root.rateable && !root.compact
            width: 26
            height: 26
            radius: 7
            anchors.verticalCenter: parent.verticalCenter
            color: Qt.alpha(Theme.text, radioMouse.containsMouse ? 0.14 : 0)
            opacity: root.showHoverActions ? 1 : 0
            Behavior on opacity {
                enabled: !root.reducedMotion
                NumberAnimation { duration: 140 }
            }

            Icon {
                anchors.centerIn: parent
                text: "radio"
                font.pixelSize: 16
                color: radioMouse.containsMouse ? Theme.accent : Theme.subtext
            }

            MouseArea {
                id: radioMouse
                anchors.fill: parent
                hoverEnabled: true
                enabled: root.showHoverActions
                cursorShape: Qt.PointingHandCursor
                onPositionChanged: mouse => root.hovered(radioMouse, mouse.x, mouse.y)
                onClicked: {
                    Sfx.tap("click");
                    root.radioClicked();
                }
            }
        }

        // Remove from Queue quick icon (Queue tab)
        Rectangle {
            visible: root.removable
            width: 26
            height: 26
            radius: 7
            anchors.verticalCenter: parent.verticalCenter
            color: Qt.alpha(Theme.urgent, rmMouse.containsMouse ? 0.18 : 0)
            opacity: root.showHoverActions ? 1 : 0
            Behavior on opacity {
                enabled: !root.reducedMotion
                NumberAnimation { duration: 140 }
            }

            Icon {
                anchors.centerIn: parent
                text: "close"
                font.pixelSize: 15
                color: rmMouse.containsMouse ? Theme.urgent : Theme.subtext
            }

            MouseArea {
                id: rmMouse
                anchors.fill: parent
                hoverEnabled: true
                enabled: root.showHoverActions
                cursorShape: Qt.PointingHandCursor
                onPositionChanged: mouse => root.hovered(rmMouse, mouse.x, mouse.y)
                onClicked: {
                    Sfx.tap("click");
                    root.removeClicked();
                }
            }
        }

        // Like / Dislike Heart
        Rectangle {
            id: heartBtn

            readonly property bool shown: root.rateable && (root.rating !== "none" || root.showHoverActions)
            property real heartScale: 1.0
            property bool readyForPop: false

            Component.onCompleted: readyForPop = true

            visible: root.rateable
            width: 28
            height: 28
            radius: 7
            anchors.verticalCenter: parent.verticalCenter
            color: Qt.alpha(Theme.text, heartMouse.containsMouse ? 0.12 : 0)

            Icon {
                id: heartIcon

                anchors.centerIn: parent
                scale: heartBtn.heartScale
                text: root.rating === "disliked" ? "heart_broken" : "favorite"
                font.pixelSize: 17
                fill: root.rating === "liked" ? 1 : 0
                color: root.rating === "liked"
                    ? Theme.accent
                    : (root.rating === "disliked" ? Theme.urgent : Theme.subtext)
                opacity: heartBtn.shown ? 1 : 0
                Behavior on opacity {
                    enabled: !root.reducedMotion
                    NumberAnimation { duration: 140 }
                }
            }

            SequentialAnimation {
                id: heartPop
                NumberAnimation { target: heartBtn; property: "heartScale"; to: 1.26; duration: 95; easing.type: Easing.OutCubic }
                NumberAnimation { target: heartBtn; property: "heartScale"; to: 1.0; duration: 180; easing.type: Easing.OutBack; easing.overshoot: 1.6 }
            }

            Connections {
                target: root
                function onRatingChanged() {
                    if (heartBtn.readyForPop && !root.reducedMotion && root.visible && root.rating !== "none")
                        heartPop.restart();
                }
            }

            MouseArea {
                id: heartMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onPositionChanged: mouse => root.hovered(heartMouse, mouse.x, mouse.y)
                onClicked: {
                    Sfx.tap("click");
                    root.likeClicked();
                }
            }
        }

        // Tabular-nums Duration
        Label {
            visible: root.durationText.length > 0
            width: 40
            horizontalAlignment: Text.AlignRight
            anchors.verticalCenter: parent.verticalCenter
            text: root.durationText
            font.pixelSize: 12
            font.weight: Font.Normal
            color: root.playing ? Qt.alpha(Theme.accent, 0.85) : Theme.subtext
        }
    }
}
