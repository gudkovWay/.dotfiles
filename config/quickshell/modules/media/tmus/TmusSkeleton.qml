import QtQuick
import qs.config

Item {
    id: root

    property string mode: "tracks" // "tracks" | "artist"
    property bool compact: false
    property bool reducedMotion: false
    property int rowCount: compact ? 4 : 5

    property real pulse: 0.09

    SequentialAnimation on pulse {
        running: root.visible && !root.reducedMotion
        loops: Animation.Infinite
        NumberAnimation { to: 0.14; duration: 650; easing.type: Easing.InOutSine }
        NumberAnimation { to: 0.06; duration: 650; easing.type: Easing.InOutSine }
    }

    implicitHeight: col.implicitHeight

    Column {
        id: col

        width: parent.width
        spacing: 8

        // Artist hero skeleton stub
        Rectangle {
            visible: root.mode === "artist"
            width: parent.width
            height: root.compact ? 94 : 114
            radius: 12
            color: Qt.alpha(Theme.text, root.pulse * 0.7)

            Rectangle {
                id: avStub
                x: 16
                anchors.verticalCenter: parent.verticalCenter
                width: root.compact ? 56 : 74
                height: width
                radius: width / 2
                color: Qt.alpha(Theme.text, root.pulse * 1.2)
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
                    color: Qt.alpha(Theme.text, root.pulse * 1.3)
                }

                Rectangle {
                    width: root.compact ? 95 : 135
                    height: 11
                    radius: 5
                    color: Qt.alpha(Theme.text, root.pulse)
                }

                Row {
                    spacing: 8
                    Repeater {
                        model: 3
                        Rectangle {
                            width: 68
                            height: 24
                            radius: 12
                            color: Qt.alpha(Theme.text, root.pulse)
                        }
                    }
                }
            }
        }

        // Placeholder track rows
        Repeater {
            model: root.mode === "artist" ? 4 : root.rowCount

            Item {
                required property int index

                width: col.width
                height: root.compact ? 46 : 52

                Rectangle {
                    id: sqStub
                    x: 38
                    anchors.verticalCenter: parent.verticalCenter
                    width: root.compact ? 34 : 38
                    height: width
                    radius: 6
                    color: Qt.alpha(Theme.text, root.pulse * 1.15)
                }

                Column {
                    anchors.left: sqStub.right
                    anchors.leftMargin: 11
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 6

                    Rectangle {
                        width: Math.max(90, (col.width - 140) * (index % 2 === 0 ? 0.56 : 0.44))
                        height: 12
                        radius: 5
                        color: Qt.alpha(Theme.text, root.pulse * 1.25)
                    }

                    Rectangle {
                        width: Math.max(60, (col.width - 140) * (index % 2 === 0 ? 0.30 : 0.36))
                        height: 10
                        radius: 4
                        color: Qt.alpha(Theme.text, root.pulse * 0.9)
                    }
                }

                Rectangle {
                    anchors.right: parent.right
                    anchors.rightMargin: 14
                    anchors.verticalCenter: parent.verticalCenter
                    width: 30
                    height: 10
                    radius: 4
                    color: Qt.alpha(Theme.text, root.pulse * 0.85)
                }
            }
        }
    }
}
