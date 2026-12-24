import QtQuick
import QtQuick.Controls as QQC
import Quickshell.Widgets
import qs.config
import qs.components
import qs.services

// Sleek 42px Mini Now-Playing strip (!compact MediaShade only) with inset draggable scrub bar
Item {
    id: root

    property bool active: false
    property bool reducedMotion: false

    signal artistClicked()
    signal trackClicked()
    signal interacted()

    property real scrubPreview: -1

    readonly property var track: Tmus.track ?? null
    readonly property bool hasTrack: !!track && !!(track.title)
    readonly property bool canJumpQueue: Tmus.queueIndex >= 0
    readonly property string artUrl: track?.art_url ?? track?.art ?? ""
    readonly property real pos: Math.max(0, Tmus.position || 0)
    readonly property real dur: Math.max(0, Tmus.duration || 0)
    readonly property real frac: dur > 0 ? Math.max(0, Math.min(1, pos / dur)) : 0
    readonly property real displayedFrac: scrubPreview >= 0 ? scrubPreview : frac
    readonly property real displayedPos: scrubPreview >= 0 ? (scrubPreview * dur) : pos
    readonly property bool liked: {
        void Tmus.ratingsVersion;
        return Tmus.trackId.length > 0 && Tmus.ratingOf(Tmus.trackId) === "liked";
    }
    readonly property string loopMode: typeof Tmus.normalizeLoopMode === "function"
        ? Tmus.normalizeLoopMode(Tmus.loopMode)
        : (Tmus.loopMode || "none")
    readonly property bool loopActive: loopMode !== "none"

    function fmtTime(s) {
        const total = Math.max(0, Math.floor(s || 0));
        const h = Math.floor(total / 3600);
        const m = Math.floor((total % 3600) / 60);
        const sec = String(total % 60).padStart(2, "0");
        return h > 0 ? (h + ":" + String(m).padStart(2, "0") + ":" + sec) : (m + ":" + sec);
    }

    function seekToFraction(f) {
        if (dur <= 0)
            return;
        const clamped = Math.max(0, Math.min(1, f));
        const p = Players.current;
        if (Tmus.isTmusPlayer(p) && p.canSeek && p.positionSupported && p.length > 0) {
            p.position = clamped * p.length;
        } else if (typeof Tmus.seekTo === "function") {
            Tmus.seekTo(clamped * dur);
        } else {
            Tmus.send(["seek", String(Math.round(clamped * dur))]);
        }
    }

    visible: hasTrack
    implicitHeight: visible ? 42 : 0

    onActiveChanged: if (!active) scrubPreview = -1
    onArtUrlChanged: if (artUrl) Art.fetch(artUrl)
    Component.onCompleted: if (artUrl) Art.fetch(artUrl)

    Connections {
        target: Tmus
        function onTrackIdChanged() {
            root.scrubPreview = -1;
        }
    }

    ClippingRectangle {
        id: stripBox

        anchors.fill: parent
        radius: 10
        color: Qt.alpha(Theme.surface, 0.86)

        Rectangle {
            anchors.fill: parent
            radius: stripBox.radius
            color: "transparent"
            border.width: 1
            border.color: Qt.alpha(Theme.text, 0.08)
        }

        // Clickable cover art (jumps to playing track)
        ClippingRectangle {
            id: miniCover

            x: 8
            anchors.verticalCenter: parent.verticalCenter
            anchors.verticalCenterOffset: -2
            width: 26
            height: 26
            radius: 5
            color: Qt.alpha(Theme.text, 0.07)

            Icon {
                anchors.centerIn: parent
                visible: miniImg.status !== Image.Ready
                text: "music_note"
                font.pixelSize: 14
                color: Qt.alpha(Theme.subtext, 0.5)
            }

            Image {
                id: miniImg
                anchors.fill: parent
                source: Art.local(root.artUrl)
                sourceSize.width: 64
                sourceSize.height: 64
                fillMode: Image.PreserveAspectCrop
                opacity: status === Image.Ready ? 1 : 0
                Behavior on opacity {
                    enabled: !root.reducedMotion
                    NumberAnimation { duration: 150 }
                }
            }

            Rectangle {
                anchors.fill: parent
                radius: miniCover.radius
                color: "transparent"
                border.width: 1
                border.color: miniCoverMouse.containsMouse ? Qt.alpha(Theme.accent, 0.55) : Qt.alpha(Theme.text, 0.12)
            }

            MouseArea {
                id: miniCoverMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: root.canJumpQueue ? Qt.PointingHandCursor : Qt.ArrowCursor
                onClicked: {
                    if (root.canJumpQueue) {
                        Sfx.tap("click");
                        root.trackClicked();
                    } else {
                        root.interacted();
                    }
                }
            }

            QQC.ToolTip {
                id: miniCoverTip
                visible: root.canJumpQueue && miniCoverMouse.containsMouse && !miniCoverMouse.pressed
                delay: 450
                timeout: 3500
                text: "Show in Queue (Ctrl+G)"
                leftPadding: 8; rightPadding: 8; topPadding: 4; bottomPadding: 4
                contentItem: Label { text: miniCoverTip.text; font.pixelSize: 11; font.weight: Font.Medium; color: Theme.text }
                background: Rectangle { radius: 6; color: Theme.bg; border.width: 1; border.color: Qt.alpha(Theme.text, 0.16) }
            }
        }

        // Clickable Title · Clickable Artist
        Row {
            anchors.left: miniCover.right
            anchors.leftMargin: 9
            anchors.right: miniControls.left
            anchors.rightMargin: 10
            anchors.verticalCenter: parent.verticalCenter
            anchors.verticalCenterOffset: -2
            spacing: 6
            clip: true

            Item {
                id: miniTitleWrap
                width: Tmus.artists.length > 0
                    ? Math.min(miniTitle.implicitWidth, parent.width * 0.58)
                    : Math.min(miniTitle.implicitWidth, parent.width)
                height: 18
                anchors.verticalCenter: parent.verticalCenter

                Label {
                    id: miniTitle
                    anchors.verticalCenter: parent.verticalCenter
                    width: parent.width
                    text: Tmus.title
                    font.pixelSize: 12
                    font.weight: Font.DemiBold
                    font.underline: root.canJumpQueue && miniTitleMouse.containsMouse
                    color: root.canJumpQueue && miniTitleMouse.containsMouse ? Theme.accent : Theme.text
                    elide: Text.ElideRight
                }

                MouseArea {
                    id: miniTitleMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: root.canJumpQueue ? Qt.PointingHandCursor : Qt.ArrowCursor
                    onClicked: {
                        if (root.canJumpQueue) {
                            Sfx.tap("click");
                            root.trackClicked();
                        } else {
                            root.interacted();
                        }
                    }
                }

                QQC.ToolTip {
                    id: miniTitleTip
                    visible: root.canJumpQueue && miniTitleMouse.containsMouse && !miniTitleMouse.pressed
                    delay: 450
                    timeout: 3500
                    text: "Show in Queue (Ctrl+G)"
                    leftPadding: 8; rightPadding: 8; topPadding: 4; bottomPadding: 4
                    contentItem: Label { text: miniTitleTip.text; font.pixelSize: 11; font.weight: Font.Medium; color: Theme.text }
                    background: Rectangle { radius: 6; color: Theme.bg; border.width: 1; border.color: Qt.alpha(Theme.text, 0.16) }
                }
            }

            Label {
                visible: Tmus.artists.length > 0
                anchors.verticalCenter: parent.verticalCenter
                text: "·"
                font.pixelSize: 12
                color: Qt.alpha(Theme.subtext, 0.65)
            }

            Item {
                visible: Tmus.artists.length > 0
                width: Math.max(0, Math.min(miniArtistLbl.implicitWidth, parent.width - miniTitleWrap.width - 18))
                height: 18
                anchors.verticalCenter: parent.verticalCenter

                Label {
                    id: miniArtistLbl
                    anchors.verticalCenter: parent.verticalCenter
                    width: parent.width
                    text: Tmus.artists
                    font.pixelSize: 12
                    font.weight: Font.Normal
                    font.underline: miniArtistMouse.containsMouse
                    color: miniArtistMouse.containsMouse ? Theme.accent : Theme.subtext
                    elide: Text.ElideRight
                }

                MouseArea {
                    id: miniArtistMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        Sfx.tap("click");
                        root.artistClicked();
                    }
                }

                QQC.ToolTip {
                    id: miniArtistTip
                    visible: miniArtistMouse.containsMouse && !miniArtistMouse.pressed
                    delay: 450
                    timeout: 3500
                    text: "Open artist profile"
                    leftPadding: 8; rightPadding: 8; topPadding: 4; bottomPadding: 4
                    contentItem: Label { text: miniArtistTip.text; font.pixelSize: 11; font.weight: Font.Medium; color: Theme.text }
                    background: Rectangle { radius: 6; color: Theme.bg; border.width: 1; border.color: Qt.alpha(Theme.text, 0.16) }
                }
            }
        }

        // Right controls: stable-width tabular time + prev/play/next/like
        Row {
            id: miniControls

            anchors.right: parent.right
            anchors.rightMargin: 8
            anchors.verticalCenter: parent.verticalCenter
            anchors.verticalCenterOffset: -2
            spacing: 2

            Label {
                visible: root.dur > 0
                width: Math.max(implicitWidth, root.dur >= 3600 ? 104 : 78)
                horizontalAlignment: Text.AlignRight
                anchors.verticalCenter: parent.verticalCenter
                text: root.fmtTime(root.displayedPos) + " / " + root.fmtTime(root.dur)
                font.pixelSize: 11
                font.weight: root.scrubPreview >= 0 ? Font.DemiBold : Font.Normal
                color: root.scrubPreview >= 0 ? Theme.accent : Theme.subtext
                rightPadding: 6
            }

            TmusIconButton {
                anchors.verticalCenter: parent.verticalCenter
                size: 26
                cornerRadius: 6
                iconSize: 16
                subtleBg: false
                reducedMotion: root.reducedMotion
                icon: "skip_previous"
                tooltip: "Previous"
                onClicked: {
                    Tmus.send(["prev"]);
                    root.interacted();
                }
            }
            TmusIconButton {
                anchors.verticalCenter: parent.verticalCenter
                size: 26
                cornerRadius: 6
                iconSize: 16
                subtleBg: false
                reducedMotion: root.reducedMotion
                icon: Tmus.playing ? "pause" : "play_arrow"
                accented: true
                tooltip: Tmus.playing ? "Pause" : "Play"
                onClicked: {
                    Tmus.send(["toggle"]);
                    root.interacted();
                }
            }
            TmusIconButton {
                anchors.verticalCenter: parent.verticalCenter
                size: 26
                cornerRadius: 6
                iconSize: 16
                subtleBg: false
                reducedMotion: root.reducedMotion
                icon: "skip_next"
                tooltip: "Next"
                onClicked: {
                    Tmus.send(["next"]);
                    root.interacted();
                }
            }

            // Repeat mode pill: compact 26px icon when off; expands to [repeat Playlist] / [repeat_one Track] when active
            Rectangle {
                id: miniLoopBtn

                anchors.verticalCenter: parent.verticalCenter
                height: 26
                width: root.loopActive ? (miniLoopRow.implicitWidth + 12) : 26
                radius: 6
                clip: true
                color: root.loopActive
                    ? Qt.alpha(Theme.accent, miniLoopMouse.pressed ? 0.28 : (miniLoopMouse.containsMouse ? 0.24 : 0.16))
                    : Qt.alpha(Theme.text, miniLoopMouse.pressed ? 0.18 : (miniLoopMouse.containsMouse ? 0.12 : 0))
                border.width: root.loopActive ? 1 : 0
                border.color: root.loopMode === "track"
                    ? Qt.alpha(Theme.accent, 0.52)
                    : Qt.alpha(Theme.accent, 0.40)
                scale: miniLoopMouse.pressed && !root.reducedMotion ? 0.94 : 1

                Behavior on width {
                    enabled: !root.reducedMotion
                    NumberAnimation { duration: 150; easing.type: Easing.OutCubic }
                }
                Behavior on color {
                    enabled: !root.reducedMotion
                    ColorAnimation { duration: 140 }
                }
                Behavior on scale {
                    enabled: !root.reducedMotion
                    NumberAnimation { duration: 90 }
                }

                Row {
                    id: miniLoopRow
                    anchors.centerIn: parent
                    spacing: 4

                    Icon {
                        anchors.verticalCenter: parent.verticalCenter
                        text: root.loopMode === "track" ? "repeat_one" : "repeat"
                        font.pixelSize: 16
                        color: root.loopActive
                            ? Theme.accent
                            : (miniLoopMouse.containsMouse ? Theme.text : Qt.alpha(Theme.subtext, 0.78))
                    }

                    Label {
                        visible: root.loopActive
                        anchors.verticalCenter: parent.verticalCenter
                        text: root.loopMode === "track" ? "Track" : "Playlist"
                        font.pixelSize: 10
                        font.weight: Font.DemiBold
                        color: Theme.accent
                    }
                }

                MouseArea {
                    id: miniLoopMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    acceptedButtons: Qt.LeftButton | Qt.RightButton
                    cursorShape: Qt.PointingHandCursor
                    onClicked: mouse => {
                        Sfx.tap("click");
                        if (mouse.button === Qt.RightButton) {
                            if (typeof Tmus.setLoopMode === "function")
                                Tmus.setLoopMode(root.loopActive ? "none" : "track");
                            else if (typeof Tmus.cycleLoop === "function")
                                Tmus.cycleLoop();
                        } else if (typeof Tmus.cycleLoop === "function") {
                            Tmus.cycleLoop();
                        }
                        root.interacted();
                    }
                }

                QQC.ToolTip {
                    id: miniLoopTip
                    visible: miniLoopMouse.containsMouse && !miniLoopMouse.pressed
                    delay: 450
                    timeout: 3500
                    text: root.loopMode === "track"
                        ? "Repeat: Track (M) · click for off"
                        : (root.loopMode === "queue"
                            ? "Repeat: Playlist (M) · click for track, right-click for off"
                            : "Repeat: Off (M) · click for playlist, right-click for track")
                    leftPadding: 8; rightPadding: 8; topPadding: 4; bottomPadding: 4
                    contentItem: Label { text: miniLoopTip.text; font.pixelSize: 11; font.weight: Font.Medium; color: Theme.text }
                    background: Rectangle { radius: 6; color: Theme.bg; border.width: 1; border.color: Qt.alpha(Theme.text, 0.16) }
                }
            }

            TmusIconButton {
                anchors.verticalCenter: parent.verticalCenter
                size: 26
                cornerRadius: 6
                iconSize: 16
                subtleBg: false
                reducedMotion: root.reducedMotion
                enabled: Tmus.trackId.length > 0
                icon: "favorite"
                filled: root.liked
                accented: root.liked
                tooltip: root.liked ? "Unlike" : "Like"
                onClicked: {
                    if (Tmus.trackId.length > 0)
                        Tmus.toggleLike(Tmus.trackId);
                    root.interacted();
                }
            }
        }

        // Inset draggable progress bar (clears 10px bottom corner radius; visible even at 0:03)
        Item {
            id: scrubTrack

            anchors.left: parent.left
            anchors.right: parent.right
            anchors.leftMargin: 10
            anchors.rightMargin: 10
            anchors.bottom: parent.bottom
            height: 12

            Rectangle {
                id: trackBar

                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                anchors.bottomMargin: 2
                height: (scrubMouse.containsMouse || scrubMouse.pressed) ? 5 : 3
                radius: height / 2
                color: Qt.alpha(Theme.text, 0.15)
                Behavior on height {
                    enabled: !root.reducedMotion
                    NumberAnimation { duration: 120 }
                }

                Rectangle {
                    anchors.left: parent.left
                    anchors.top: parent.top
                    anchors.bottom: parent.bottom
                    width: root.displayedFrac > 0
                        ? Math.max(4, Math.min(parent.width, parent.width * root.displayedFrac))
                        : 0
                    radius: parent.radius
                    color: Theme.accent
                }
            }

            Rectangle {
                id: scrubThumb

                readonly property real d: scrubMouse.pressed ? 10 : 8

                width: d
                height: d
                radius: d / 2
                color: Theme.text
                border.width: 1.5
                border.color: Theme.accent
                anchors.verticalCenter: trackBar.verticalCenter
                x: Math.max(0, Math.min(trackBar.width - width, trackBar.width * root.displayedFrac - width / 2))
                opacity: (scrubMouse.containsMouse || scrubMouse.pressed) && root.dur > 0 ? 1 : 0
                scale: scrubMouse.pressed ? 1.1 : 1.0
                Behavior on opacity {
                    enabled: !root.reducedMotion
                    NumberAnimation { duration: 120 }
                }
                Behavior on scale {
                    enabled: !root.reducedMotion
                    NumberAnimation { duration: 100 }
                }
            }

            MouseArea {
                id: scrubMouse

                property real lastTick: -1

                function fractionAt(mx) {
                    return width > 0 ? Math.max(0, Math.min(1, mx / width)) : 0;
                }

                function updatePreview(mx) {
                    const f = fractionAt(mx);
                    root.scrubPreview = f;
                    if (Math.abs(f - lastTick) >= 0.02) {
                        lastTick = f;
                        Sfx.play("slide", 45);
                    }
                }

                anchors.fill: parent
                hoverEnabled: true
                enabled: root.dur > 0
                cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                onPressed: mouse => {
                    lastTick = -1;
                    updatePreview(mouse.x);
                }
                onPositionChanged: mouse => {
                    if (pressed && root.scrubPreview >= 0)
                        updatePreview(mouse.x);
                }
                onReleased: mouse => {
                    if (root.scrubPreview >= 0) {
                        const f = fractionAt(mouse.x);
                        root.seekToFraction(f);
                        root.scrubPreview = -1;
                    }
                    root.interacted();
                }
                onCanceled: root.scrubPreview = -1
                onEnabledChanged: if (!enabled) root.scrubPreview = -1
            }
        }
    }
}
