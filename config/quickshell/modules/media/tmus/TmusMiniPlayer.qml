import QtQuick
import Quickshell.Widgets
import qs.config
import qs.components
import qs.services

// Sleek 40px Mini Now-Playing strip (!compact MediaShade only) with 2px scrubbable progress hairline
Item {
    id: root

    property bool active: false
    property bool reducedMotion: false

    signal artistClicked()

    readonly property var track: Tmus.track ?? null
    readonly property bool hasTrack: !!track && !!(track.title)
    readonly property string artUrl: track?.art_url ?? ""
    readonly property real pos: Math.max(0, Tmus.position || 0)
    readonly property real dur: Math.max(0, Tmus.duration || 0)
    readonly property real frac: dur > 0 ? Math.max(0, Math.min(1, pos / dur)) : 0
    readonly property bool liked: {
        void Tmus.ratingsVersion;
        return Tmus.trackId.length > 0 && Tmus.ratingOf(Tmus.trackId) === "liked";
    }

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
        if (p && p.canSeek && p.positionSupported && p.length > 0) {
            p.position = clamped * p.length;
        } else {
            const targetSecs = Math.round(clamped * dur);
            const delta = targetSecs - Math.round(pos);
            if (delta !== 0)
                Tmus.send(["seek", (delta > 0 ? "+" : "") + String(delta)]);
        }
    }

    visible: hasTrack
    implicitHeight: visible ? 40 : 0

    onArtUrlChanged: if (artUrl) Art.fetch(artUrl)
    Component.onCompleted: if (artUrl) Art.fetch(artUrl)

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

        // Cover art
        ClippingRectangle {
            id: miniCover

            x: 7
            anchors.verticalCenter: parent.verticalCenter
            anchors.verticalCenterOffset: -1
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
                border.color: Qt.alpha(Theme.text, 0.12)
            }
        }

        // Title · Clickable Artist
        Row {
            anchors.left: miniCover.right
            anchors.leftMargin: 9
            anchors.right: miniControls.left
            anchors.rightMargin: 10
            anchors.verticalCenter: parent.verticalCenter
            anchors.verticalCenterOffset: -1
            spacing: 6
            clip: true

            Label {
                id: miniTitle
                anchors.verticalCenter: parent.verticalCenter
                width: Math.min(implicitWidth, parent.width * 0.58)
                text: Tmus.title
                font.pixelSize: 12
                font.weight: Font.DemiBold
                color: Theme.text
                elide: Text.ElideRight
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
                width: Math.max(0, Math.min(miniArtistLbl.implicitWidth, parent.width - miniTitle.width - 18))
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
            }
        }

        // Right controls: tabular time + prev/play/next/like
        Row {
            id: miniControls

            anchors.right: parent.right
            anchors.rightMargin: 8
            anchors.verticalCenter: parent.verticalCenter
            anchors.verticalCenterOffset: -1
            spacing: 2

            Label {
                visible: root.dur > 0
                anchors.verticalCenter: parent.verticalCenter
                text: root.fmtTime(root.pos) + " / " + root.fmtTime(root.dur)
                font.pixelSize: 11
                font.weight: Font.Normal
                color: Theme.subtext
                rightPadding: 6
            }

            TmusIconButton {
                size: 24
                cornerRadius: 6
                iconSize: 16
                subtleBg: false
                icon: "skip_previous"
                onClicked: Tmus.send(["prev"])
            }
            TmusIconButton {
                size: 24
                cornerRadius: 6
                iconSize: 16
                subtleBg: false
                icon: Tmus.playing ? "pause" : "play_arrow"
                accented: true
                onClicked: Tmus.send(["toggle"])
            }
            TmusIconButton {
                size: 24
                cornerRadius: 6
                iconSize: 16
                subtleBg: false
                icon: "skip_next"
                onClicked: Tmus.send(["next"])
            }
            TmusIconButton {
                size: 24
                cornerRadius: 6
                iconSize: 16
                subtleBg: false
                icon: "favorite"
                filled: root.liked
                accented: root.liked
                onClicked: if (Tmus.trackId.length > 0) Tmus.toggleLike(Tmus.trackId)
            }
        }

        // Bottom 2px scrubbable progress hairline
        Item {
            id: scrubTrack

            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            height: 8

            Rectangle {
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                height: scrubMouse.containsMouse ? 4 : 2
                color: Qt.alpha(Theme.text, 0.08)
                Behavior on height { NumberAnimation { duration: 120 } }

                Rectangle {
                    anchors.left: parent.left
                    anchors.top: parent.top
                    anchors.bottom: parent.bottom
                    width: parent.width * root.frac
                    color: Theme.accent
                }
            }

            MouseArea {
                id: scrubMouse
                anchors.fill: parent
                hoverEnabled: true
                enabled: root.dur > 0
                cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                onClicked: mouse => root.seekToFraction(mouse.x / width)
            }
        }
    }
}
