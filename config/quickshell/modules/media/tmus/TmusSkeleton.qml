import QtQuick
import qs.config

Item {
    id: root

    property string mode: "tracks" // "tracks" | "artist" | "release" | "foryou" | "home"
    property bool compact: false
    property bool reducedMotion: false
    property int rowCount: compact ? 4 : 5

    // Normalized pulse [0.22..0.50], resting cleanly at 0.35 when paused/hidden
    property real pulse: 0.35
    readonly property real baseAlpha: pulse * 0.26

    onVisibleChanged: {
        if (!visible || reducedMotion)
            pulse = 0.35;
    }
    onReducedMotionChanged: {
        if (reducedMotion || !visible)
            pulse = 0.35;
    }

    SequentialAnimation on pulse {
        running: root.visible && !root.reducedMotion
        loops: Animation.Infinite
        NumberAnimation { to: 0.50; duration: 650; easing.type: Easing.InOutSine }
        NumberAnimation { to: 0.22; duration: 650; easing.type: Easing.InOutSine }
    }

    implicitHeight: col.implicitHeight

    Column {
        id: col

        width: parent.width
        spacing: 8

        // Artist / Release hero skeleton stub
        Rectangle {
            visible: root.mode === "artist" || root.mode === "release"
            width: parent.width
            height: root.compact ? 94 : 114
            radius: 12
            color: Qt.alpha(Theme.text, root.baseAlpha * 0.72)

            Rectangle {
                id: avStub
                x: 16
                anchors.verticalCenter: parent.verticalCenter
                width: root.compact ? 56 : 74
                height: width
                radius: root.mode === "artist" ? width / 2 : 10
                color: Qt.alpha(Theme.text, root.baseAlpha * 1.2)
            }

            Column {
                anchors.left: avStub.right
                anchors.leftMargin: 16
                anchors.verticalCenter: parent.verticalCenter
                spacing: 8

                Rectangle {
                    width: root.compact ? 130 : 180
                    height: 16
                    radius: 6
                    color: Qt.alpha(Theme.text, root.baseAlpha * 1.3)
                }

                Rectangle {
                    width: root.compact ? 95 : 135
                    height: 11
                    radius: 5
                    color: Qt.alpha(Theme.text, root.baseAlpha)
                }

                Row {
                    spacing: 8
                    Repeater {
                        model: 3
                        Rectangle {
                            width: 68
                            height: 24
                            radius: 12
                            color: Qt.alpha(Theme.text, root.baseAlpha)
                        }
                    }
                }
            }
        }

        // Artist sub-tab bar skeleton stub (matches 34px TmusArtistProfile subTabBar height)
        Rectangle {
            visible: root.mode === "artist"
            width: parent.width
            height: 34
            radius: 10
            color: Qt.alpha(Theme.text, root.baseAlpha * 0.62)
        }

        // For You artist strip skeleton stub (matches TmusArtistStrip height to prevent ~88px pop-in)
        Column {
            visible: root.mode === "foryou"
            width: parent.width
            spacing: 6

            Rectangle {
                width: 118
                height: 12
                radius: 4
                color: Qt.alpha(Theme.text, root.baseAlpha * 0.95)
            }

            Item {
                width: parent.width
                height: root.compact ? 54 : 60
                clip: true

                Row {
                    spacing: 8

                    Repeater {
                        model: 4

                        Rectangle {
                            width: root.compact ? 164 : 206
                            height: root.compact ? 54 : 60
                            radius: 12
                            color: Qt.alpha(Theme.text, root.baseAlpha * 0.72)

                            Rectangle {
                                id: artAvStub
                                x: 10
                                anchors.verticalCenter: parent.verticalCenter
                                width: root.compact ? 34 : 38
                                height: width
                                radius: width / 2
                                color: Qt.alpha(Theme.text, root.baseAlpha * 1.2)
                            }

                            Column {
                                anchors.left: artAvStub.right
                                anchors.leftMargin: 9
                                anchors.verticalCenter: parent.verticalCenter
                                spacing: 5

                                Rectangle {
                                    width: root.compact ? 82 : 112
                                    height: 11
                                    radius: 4
                                    color: Qt.alpha(Theme.text, root.baseAlpha * 1.25)
                                }

                                Rectangle {
                                    width: root.compact ? 64 : 88
                                    height: 9
                                    radius: 4
                                    color: Qt.alpha(Theme.text, root.baseAlpha * 0.85)
                                }
                            }
                        }
                    }
                }
            }
        }

        // Home Quick Picks header stub
        Rectangle {
            visible: root.mode === "home"
            width: 96
            height: 11
            radius: 4
            color: Qt.alpha(Theme.text, root.baseAlpha * 0.95)
        }

        // Placeholder track rows (matches TmusTrackRow spacing: 2 and cover art x: 44)
        Column {
            width: parent.width
            spacing: 2

            Repeater {
                model: root.mode === "artist" || root.mode === "release"
                    ? 4
                    : (root.mode === "home" ? (root.compact ? 3 : 4) : root.rowCount)

                Item {
                    required property int index

                    width: parent.width
                    height: root.compact ? 46 : 52

                    // Quiet index slot stub
                    Rectangle {
                        x: 20
                        anchors.verticalCenter: parent.verticalCenter
                        width: 12
                        height: 10
                        radius: 3
                        color: Qt.alpha(Theme.text, root.baseAlpha * 0.65)
                    }

                    // Cover art stub aligned to TmusTrackRow (10 + 26 + 8 = 44)
                    Rectangle {
                        id: sqStub
                        x: 44
                        anchors.verticalCenter: parent.verticalCenter
                        width: root.compact ? 34 : 38
                        height: width
                        radius: 6
                        color: Qt.alpha(Theme.text, root.baseAlpha * 1.15)
                    }

                    Column {
                        anchors.left: sqStub.right
                        anchors.leftMargin: 11
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: 6

                        Rectangle {
                            width: Math.max(90, (col.width - 148) * (index % 2 === 0 ? 0.54 : 0.42))
                            height: 12
                            radius: 5
                            color: Qt.alpha(Theme.text, root.baseAlpha * 1.25)
                        }

                        Rectangle {
                            width: Math.max(60, (col.width - 148) * (index % 2 === 0 ? 0.28 : 0.35))
                            height: 10
                            radius: 4
                            color: Qt.alpha(Theme.text, root.baseAlpha * 0.9)
                        }
                    }

                    Rectangle {
                        anchors.right: parent.right
                        anchors.rightMargin: 14
                        anchors.verticalCenter: parent.verticalCenter
                        width: 30
                        height: 10
                        radius: 4
                        color: Qt.alpha(Theme.text, root.baseAlpha * 0.85)
                    }
                }
            }
        }

        // Home horizontal shelf skeleton stub
        Column {
            visible: root.mode === "home"
            width: parent.width
            spacing: 6

            Rectangle {
                width: 112
                height: 11
                radius: 4
                color: Qt.alpha(Theme.text, root.baseAlpha * 0.9)
            }

            Item {
                width: parent.width
                height: 60
                clip: true

                Row {
                    spacing: 8

                    Repeater {
                        model: 4

                        Rectangle {
                            width: root.compact ? 168 : 204
                            height: 60
                            radius: 10
                            color: Qt.alpha(Theme.text, root.baseAlpha * 0.72)

                            Rectangle {
                                id: shStubArt
                                x: 8
                                anchors.verticalCenter: parent.verticalCenter
                                width: 42
                                height: 42
                                radius: 6
                                color: Qt.alpha(Theme.text, root.baseAlpha * 1.15)
                            }

                            Column {
                                anchors.left: shStubArt.right
                                anchors.leftMargin: 9
                                anchors.verticalCenter: parent.verticalCenter
                                spacing: 5

                                Rectangle {
                                    width: root.compact ? 86 : 114
                                    height: 11
                                    radius: 4
                                    color: Qt.alpha(Theme.text, root.baseAlpha * 1.2)
                                }

                                Rectangle {
                                    width: root.compact ? 62 : 84
                                    height: 9
                                    radius: 4
                                    color: Qt.alpha(Theme.text, root.baseAlpha * 0.85)
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
