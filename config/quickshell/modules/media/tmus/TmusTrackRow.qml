import QtQuick
import QtQuick.Controls as QQC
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
    signal rowSelected()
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
    readonly property string entryKey: Tmus.keyOf(track)
    readonly property string rawId: Tmus.rawIdOf(track)
    readonly property bool isPlaylistRow: !rateable && !showArtistAction
    readonly property bool isLikedMusicRow: !rateable && (
        entryKey === "local:liked"
        || rawId === "LM"
        || rawId === "liked"
        || /^liked\s+(music|songs|tracks)$/i.test(titleText.trim())
    )
    readonly property string providerId: {
        const id = track ? track.id : null;
        if (!id)
            return "";
        return typeof id === "string" ? id.split(":")[0] : (id.provider ?? "");
    }
    readonly property string providerTag: providerId === "ytmusic" ? "YTM" : providerId === "soundcloud" ? "SC" : providerId === "local" ? "LOC" : ""
    readonly property color providerColor: providerId === "ytmusic"
        ? (Theme.light ? "#c92a2a" : "#ff5c5c")
        : providerId === "soundcloud"
            ? (Theme.light ? "#c2410c" : "#ff8533")
            : Theme.subtext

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

    readonly property string baseSubtitle: {
        if (isLikedMusicRow && (subtitleOverride.length === 0 || subtitleOverride === "Playlist"))
            return "Favorites";
        return subtitleOverride.length > 0 ? subtitleOverride : artistDisplay;
    }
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

    // Root-level HoverHandler covers collabRow, artistMouse, and rightCluster uniformly.
    // Action cluster visibility is driven strictly by `selected` so two rows NEVER show
    // duplicate action clusters simultaneously; non-selected hover gets a subtle bg tint only.
    readonly property bool isHovered: rootHover.hovered
    readonly property bool showHoverActions: root.selected

    height: rowHeight

    Component.onCompleted: if (artUrl) Art.fetch(artUrl)
    onArtUrlChanged: if (artUrl) Art.fetch(artUrl)

    HoverHandler {
        id: rootHover
        onPointChanged: {
            if (hovered)
                root.hovered(root, point.position.x, point.position.y);
        }
    }

    // Right-click anywhere on the row (including over artist links & action buttons) opens context menu
    TapHandler {
        acceptedButtons: Qt.RightButton
        gesturePolicy: TapHandler.WithinBounds
        onTapped: eventPoint => root.contextMenuRequested(eventPoint.position.x, eventPoint.position.y)
    }

    // Frameless PowerMenu single luminous focus gesture:
    // idle & hover stay borderless (zero competing box); ONLY selected carries the luminous accent surface + rim!
    Rectangle {
        id: bg

        anchors.fill: parent
        radius: root.compact ? 10 : 14
        color: root.playing
            ? Qt.alpha(Theme.accent, rowMouse.pressed ? 0.28 : (root.selected ? 0.19 : (root.compact ? (root.isHovered ? 0.14 : 0.09) : 0.06)))
            : (root.selected
                ? Qt.alpha(Theme.accent, rowMouse.pressed ? 0.22 : (root.compact ? 0.12 : 0.14))
                : Qt.alpha(Theme.text, rowMouse.pressed ? 0.09 : (root.compact && root.isHovered ? 0.03 : 0.0)))
        border.width: root.selected ? 1 : 0
        border.color: root.playing
            ? Qt.alpha(Theme.accent, 0.58)
            : Qt.alpha(Theme.accent, root.compact ? 0.34 : 0.50)

        Behavior on color {
            enabled: !root.reducedMotion
            ColorAnimation { duration: 140 }
        }
        Behavior on border.color {
            enabled: !root.reducedMotion
            ColorAnimation { duration: 140 }
        }
    }

    // Left accent rail kept in compact mode; frameless MediaShade uses the full luminous rim instead
    Rectangle {
        visible: root.compact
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

    // Base row MouseArea (left-click activates; clicking already-playing row toggles play/pause & syncs cursor/focus)
    MouseArea {
        id: rowMouse

        anchors.fill: parent
        hoverEnabled: true
        acceptedButtons: Qt.LeftButton
        cursorShape: Qt.PointingHandCursor
        onClicked: {
            if (root.playing) {
                Sfx.tap("click");
                root.rowSelected();
                Tmus.send(["toggle"]);
            } else {
                root.activated();
            }
        }
    }

    // Left slot: track index | play_arrow | animated 3-bar equalizer (uniformly centered)
    Item {
        id: indexSlot

        x: 10
        width: root.numberWidth
        height: parent.height

        Label {
            anchors.fill: parent
            horizontalAlignment: Text.AlignHCenter
            visible: !root.playing && !root.selected && !(root.isPlaylistRow && root.isHovered)
            text: root.rowIndex + 1
            font.pixelSize: 12
            color: Theme.subtext
        }

        Icon {
            anchors.centerIn: parent
            visible: !root.playing && (root.selected || (root.isPlaylistRow && root.isHovered))
            text: root.isPlaylistRow ? "chevron_right" : "play_arrow"
            font.pixelSize: root.isPlaylistRow ? 19 : 18
            color: root.selected ? Theme.text : Theme.subtext
        }

        Icon {
            anchors.centerIn: parent
            visible: root.playing && root.reducedMotion
            text: root.isPlayingAudio ? "graphic_eq" : "pause"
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
                    { minH: 4, maxH: 13, pausedH: 5, dur: 460 },
                    { minH: 5, maxH: 14, pausedH: 9, dur: 360 },
                    { minH: 3, maxH: 11, pausedH: 6, dur: 520 }
                ]

                Rectangle {
                    id: eqBar

                    required property var modelData
                    required property int index

                    width: 2.5
                    height: root.isPlayingAudio ? modelData.minH : modelData.pausedH
                    radius: 1.25
                    anchors.verticalCenter: parent.verticalCenter
                    color: root.isPlayingAudio ? Theme.accent : Qt.alpha(Theme.accent, 0.72)

                    SequentialAnimation on height {
                        running: root.playing && root.isPlayingAudio && !root.reducedMotion && root.visible
                        loops: Animation.Infinite
                        onRunningChanged: if (!running) eqBar.height = eqBar.modelData.pausedH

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

        readonly property int artSize: root.compact ? 34 : 42

        anchors.left: indexSlot.right
        anchors.leftMargin: root.compact ? 8 : 10
        anchors.verticalCenter: parent.verticalCenter
        width: artSize
        height: artSize
        radius: root.compact ? 6 : 9
        color: Qt.alpha(Theme.surface, 0.65)

        Rectangle {
            anchors.fill: parent
            visible: root.isLikedMusicRow && coverImg.status !== Image.Ready
            gradient: Gradient {
                orientation: Gradient.Vertical
                GradientStop { position: 0.0; color: Qt.alpha("#ff5c8a", 0.78) }
                GradientStop { position: 1.0; color: Qt.alpha("#6c5ce7", 0.82) }
            }

            Icon {
                anchors.centerIn: parent
                text: "favorite"
                font.pixelSize: root.compact ? 16 : 18
                fill: 1
                color: "#ffffff"
            }
        }

        Icon {
            anchors.centerIn: parent
            visible: !root.isLikedMusicRow && coverImg.status !== Image.Ready
            text: root.isPlaylistRow ? "queue_music" : "music_note"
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
        anchors.leftMargin: root.compact ? 11 : 14
        anchors.right: rightCluster.left
        anchors.rightMargin: 10
        anchors.verticalCenter: parent.verticalCenter
        spacing: root.compact ? 2 : 3

        Label {
            width: parent.width
            text: root.titleText
            font.pixelSize: root.compact ? 13 : 15
            font.weight: (root.playing || root.selected) ? Font.DemiBold : Font.Medium
            color: root.playing
                ? Theme.accent
                : ((root.selected || root.isHovered) ? "#ffffff" : Qt.alpha(Theme.text, 0.94))
            elide: Text.ElideRight
        }

        Row {
            id: subRow

            readonly property real prefixW: (glyphMark.visible ? glyphMark.width + 6 : 0) + (provBadge.visible ? provBadge.width + 6 : 0)
            readonly property real availW: Math.max(0, width - prefixW)
            readonly property real artistBudget: (root.metaSuffix.length > 0 && !root.compact && availW > 120)
                ? Math.max(Math.min(availW, 96), availW - Math.min(availW * 0.44, metaSuffixLbl.implicitWidth + 6))
                : availW
            readonly property real artistUsedW: collabWrap.visible
                ? (collabWrap.width + 6)
                : (singleArtistWrap.visible ? (singleArtistWrap.width + 6) : 0)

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

            // Quiet inline provider tag (!compact) | bordered pill (compact)
            Rectangle {
                id: provBadge

                visible: root.showProviderBadge && root.providerTag.length > 0
                anchors.verticalCenter: parent.verticalCenter
                width: root.compact ? (badgeLabel.implicitWidth + 8) : badgeLabel.implicitWidth
                height: 15
                radius: root.compact ? 4 : 0
                color: root.compact ? Qt.alpha(Theme.bg, 0.82) : "transparent"
                border.width: root.compact ? 1 : 0
                border.color: root.compact ? Qt.alpha(root.providerColor, root.providerId === "local" ? 0.22 : 0.42) : "transparent"

                Label {
                    id: badgeLabel
                    anchors.centerIn: parent
                    text: root.providerTag
                    font.pixelSize: root.compact ? 9 : 11
                    font.weight: Font.DemiBold
                    color: root.compact ? root.providerColor : Qt.alpha(root.providerColor, 0.86)
                }
            }

            // Individually clickable collaborator links with combined width budget
            Item {
                id: collabWrap

                readonly property real perCollabMax: {
                    const n = Math.max(1, root.artistRefs.length);
                    const sepSpace = Math.max(0, n - 1) * 14;
                    return Math.max(44, Math.min(130, Math.floor((subRow.artistBudget - sepSpace) / n)));
                }

                visible: root.showArtistAction && root.subtitleOverride.length === 0 && root.artistRefs.length > 1
                width: Math.min(subRow.artistBudget, collabRow.implicitWidth)
                height: 16
                clip: true
                anchors.verticalCenter: parent.verticalCenter

                Row {
                    id: collabRow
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
                                width: Math.min(collabWrap.perCollabMax, collabLbl.implicitWidth)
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
                                    acceptedButtons: Qt.LeftButton
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: mouse => {
                                        mouse.accepted = true;
                                        Sfx.tap("click");
                                        root.rowSelected();
                                        root.artistRefClicked(refObj);
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // Standard single clickable Artist Subtitle
            Item {
                id: singleArtistWrap

                visible: !collabWrap.visible && root.baseSubtitle.length > 0
                width: Math.min(subRow.artistBudget, subLabel.implicitWidth)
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
                    Behavior on color {
                        enabled: !root.reducedMotion
                        ColorAnimation { duration: 120 }
                    }
                }

                MouseArea {
                    id: artistMouse

                    anchors.fill: parent
                    enabled: root.showArtistAction && root.baseSubtitle.length > 0
                    hoverEnabled: true
                    acceptedButtons: Qt.LeftButton
                    cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                    onClicked: mouse => {
                        mouse.accepted = true;
                        Sfx.tap("click");
                        root.rowSelected();
                        root.artistClicked();
                    }
                }
            }

            // Quiet stats / reason tag suffix with explicit width so ElideRight works cleanly
            Label {
                id: metaSuffixLbl
                visible: root.metaSuffix.length > 0 && !root.compact && subRow.availW - subRow.artistUsedW > 24
                width: Math.max(0, subRow.availW - subRow.artistUsedW)
                anchors.verticalCenter: parent.verticalCenter
                text: (singleArtistWrap.visible || collabWrap.visible ? "· " : "") + root.metaSuffix
                font.pixelSize: 11
                font.weight: Font.Normal
                color: Qt.alpha(Theme.subtext, 0.84)
                elide: Text.ElideRight
            }
        }
    }

    // Right cluster: Collapsible Hover Quick Actions + Like Heart + Tabular Duration
    Row {
        id: rightCluster

        anchors.right: parent.right
        anchors.rightMargin: 10
        anchors.verticalCenter: parent.verticalCenter
        spacing: 2

        // Collapsible quick actions container (reclaims ~114px width on idle rows)
        Item {
            id: hoverActionsWrap

            width: root.showHoverActions ? hoverActionsRow.implicitWidth : 0
            height: 26
            clip: true
            opacity: root.showHoverActions ? 1 : 0
            anchors.verticalCenter: parent.verticalCenter

            Behavior on width {
                enabled: !root.reducedMotion
                NumberAnimation { duration: 130; easing.type: Easing.OutCubic }
            }
            Behavior on opacity {
                enabled: !root.reducedMotion
                NumberAnimation { duration: 120 }
            }

            Row {
                id: hoverActionsRow
                spacing: 2

                // Play Next quick icon (non-queue rateable tracks)
                Rectangle {
                    visible: root.rateable && !root.removable && !root.compact
                    width: 26
                    height: 26
                    radius: 7
                    anchors.verticalCenter: parent.verticalCenter
                    color: Qt.alpha(Theme.text, nextMouse.pressed ? 0.20 : (nextMouse.containsMouse ? 0.14 : 0))
                    scale: nextMouse.pressed && !root.reducedMotion ? 0.92 : 1
                    Behavior on scale { enabled: !root.reducedMotion; NumberAnimation { duration: 80 } }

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
                        acceptedButtons: Qt.LeftButton
                        enabled: root.showHoverActions
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            Sfx.tap("click");
                            root.rowSelected();
                            root.queueNextClicked();
                        }
                    }

                    QQC.ToolTip {
                        id: nextTip
                        visible: nextMouse.containsMouse && !nextMouse.pressed && root.showHoverActions
                        delay: 450
                        timeout: 3000
                        text: "Play next"
                        leftPadding: 8; rightPadding: 8; topPadding: 4; bottomPadding: 4
                        contentItem: Label { text: nextTip.text; font.pixelSize: 11; font.weight: Font.Medium; color: Theme.text }
                        background: Rectangle { radius: 6; color: Theme.bg; border.width: 1; border.color: Qt.alpha(Theme.text, 0.16) }
                    }
                }

                // Go to Artist quick icon
                Rectangle {
                    visible: root.showArtistAction && !root.compact
                    width: 26
                    height: 26
                    radius: 7
                    anchors.verticalCenter: parent.verticalCenter
                    color: Qt.alpha(Theme.text, goArtistMouse.pressed ? 0.20 : (goArtistMouse.containsMouse ? 0.14 : 0))
                    scale: goArtistMouse.pressed && !root.reducedMotion ? 0.92 : 1
                    Behavior on scale { enabled: !root.reducedMotion; NumberAnimation { duration: 80 } }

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
                        acceptedButtons: Qt.LeftButton
                        enabled: root.showHoverActions
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            Sfx.tap("click");
                            root.rowSelected();
                            root.artistClicked();
                        }
                    }

                    QQC.ToolTip {
                        id: artistTip
                        visible: goArtistMouse.containsMouse && !goArtistMouse.pressed && root.showHoverActions
                        delay: 450
                        timeout: 3000
                        text: "Go to artist"
                        leftPadding: 8; rightPadding: 8; topPadding: 4; bottomPadding: 4
                        contentItem: Label { text: artistTip.text; font.pixelSize: 11; font.weight: Font.Medium; color: Theme.text }
                        background: Rectangle { radius: 6; color: Theme.bg; border.width: 1; border.color: Qt.alpha(Theme.text, 0.16) }
                    }
                }

                // Start Radio quick icon
                Rectangle {
                    visible: root.rateable && !root.compact
                    width: 26
                    height: 26
                    radius: 7
                    anchors.verticalCenter: parent.verticalCenter
                    color: Qt.alpha(Theme.text, radioMouse.pressed ? 0.20 : (radioMouse.containsMouse ? 0.14 : 0))
                    scale: radioMouse.pressed && !root.reducedMotion ? 0.92 : 1
                    Behavior on scale { enabled: !root.reducedMotion; NumberAnimation { duration: 80 } }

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
                        acceptedButtons: Qt.LeftButton
                        enabled: root.showHoverActions
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            Sfx.tap("click");
                            root.rowSelected();
                            root.radioClicked();
                        }
                    }

                    QQC.ToolTip {
                        id: radioTip
                        visible: radioMouse.containsMouse && !radioMouse.pressed && root.showHoverActions
                        delay: 450
                        timeout: 3000
                        text: "Start radio"
                        leftPadding: 8; rightPadding: 8; topPadding: 4; bottomPadding: 4
                        contentItem: Label { text: radioTip.text; font.pixelSize: 11; font.weight: Font.Medium; color: Theme.text }
                        background: Rectangle { radius: 6; color: Theme.bg; border.width: 1; border.color: Qt.alpha(Theme.text, 0.16) }
                    }
                }

                // Remove from Queue quick icon (Queue tab)
                Rectangle {
                    visible: root.removable
                    width: 26
                    height: 26
                    radius: 7
                    anchors.verticalCenter: parent.verticalCenter
                    color: Qt.alpha(Theme.urgent, rmMouse.pressed ? 0.24 : (rmMouse.containsMouse ? 0.18 : 0))
                    scale: rmMouse.pressed && !root.reducedMotion ? 0.92 : 1
                    Behavior on scale { enabled: !root.reducedMotion; NumberAnimation { duration: 80 } }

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
                        acceptedButtons: Qt.LeftButton
                        enabled: root.showHoverActions
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            Sfx.tap("click");
                            root.rowSelected();
                            root.removeClicked();
                        }
                    }

                    QQC.ToolTip {
                        id: rmTip
                        visible: rmMouse.containsMouse && !rmMouse.pressed && root.showHoverActions
                        delay: 450
                        timeout: 3000
                        text: "Remove from queue"
                        leftPadding: 8; rightPadding: 8; topPadding: 4; bottomPadding: 4
                        contentItem: Label { text: rmTip.text; font.pixelSize: 11; font.weight: Font.Medium; color: Theme.text }
                        background: Rectangle { radius: 6; color: Theme.bg; border.width: 1; border.color: Qt.alpha(Theme.text, 0.16) }
                    }
                }
            }
        }

        // Like / Dislike Heart (collapses when unliked on idle row; click-guarded on shown)
        Rectangle {
            id: heartBtn

            readonly property bool shown: root.rateable && (root.rating !== "none" || root.showHoverActions)
            readonly property string trackKey: Tmus.keyOf(root.track?.id)
            property real heartScale: 1.0
            property bool readyForPop: false
            property string _lastPopKey: ""

            Component.onCompleted: {
                _lastPopKey = trackKey;
                readyForPop = true;
            }
            onTrackKeyChanged: {
                readyForPop = false;
                Qt.callLater(() => {
                    _lastPopKey = trackKey;
                    readyForPop = true;
                });
            }

            visible: root.rateable
            width: shown ? 28 : 0
            height: 28
            clip: true
            radius: 7
            anchors.verticalCenter: parent.verticalCenter
            color: Qt.alpha(Theme.text, heartMouse.pressed && shown ? 0.18 : (heartMouse.containsMouse && shown ? 0.12 : 0))
            scale: heartMouse.pressed && shown && !root.reducedMotion ? 0.92 : 1

            Behavior on width {
                enabled: !root.reducedMotion
                NumberAnimation { duration: 130; easing.type: Easing.OutCubic }
            }
            Behavior on scale {
                enabled: !root.reducedMotion
                NumberAnimation { duration: 80 }
            }

            Icon {
                id: heartIcon

                anchors.centerIn: parent
                scale: heartBtn.heartScale
                text: root.rating === "disliked" ? "heart_broken" : "favorite"
                font.pixelSize: 17
                fill: root.rating === "liked" ? 1 : 0
                color: root.rating === "liked"
                    ? Theme.accent
                    : (root.rating === "disliked"
                        ? Theme.urgent
                        : (heartMouse.containsMouse ? Theme.accent : Qt.alpha(Theme.text, 0.72)))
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
                    if (heartBtn.readyForPop && !root.reducedMotion && root.visible && root.rating !== "none" && heartBtn.trackKey.length > 0 && heartBtn.trackKey === heartBtn._lastPopKey)
                        heartPop.restart();
                }
            }

            MouseArea {
                id: heartMouse
                anchors.fill: parent
                enabled: heartBtn.shown
                hoverEnabled: true
                acceptedButtons: Qt.LeftButton
                cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                onClicked: {
                    Sfx.tap("click");
                    root.rowSelected();
                    root.likeClicked();
                }
            }

            QQC.ToolTip {
                id: heartTip
                visible: heartMouse.containsMouse && !heartMouse.pressed && heartBtn.shown
                delay: 450
                timeout: 3000
                text: root.rating === "liked" ? "Unlike (L)" : "Like (L)"
                leftPadding: 8; rightPadding: 8; topPadding: 4; bottomPadding: 4
                contentItem: Label { text: heartTip.text; font.pixelSize: 11; font.weight: Font.Medium; color: Theme.text }
                background: Rectangle { radius: 6; color: Theme.bg; border.width: 1; border.color: Qt.alpha(Theme.text, 0.16) }
            }
        }

        // Tabular-nums Duration (never clips H:MM:SS tracks)
        Label {
            visible: root.durationText.length > 0
            width: Math.max(40, implicitWidth)
            horizontalAlignment: Text.AlignRight
            anchors.verticalCenter: parent.verticalCenter
            text: root.durationText
            font.pixelSize: 12
            font.weight: Font.Normal
            color: root.playing ? Qt.alpha(Theme.accent, 0.85) : Theme.subtext
        }
    }
}
