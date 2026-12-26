import QtQuick
import qs.config
import qs.components

// Focus-gated, mode-reactive keybind footer (local-linux-keyboard-ui §5-6):
// NEVER shown on passive/unfocused surfaces; strictly reflects active mode.
Item {
    id: root

    property bool shown: false
    property bool compact: false
    property var hints: [] // [{ key: "Enter", label: "play" }]
    property string statusNote: ""

    readonly property var visibleHints: {
        const list = root.hints ?? [];
        if (!root.compact || list.length <= 4)
            return list;
        const last = list[list.length - 1];
        if (last && String(last.key || "").toLowerCase() === "esc")
            return list.slice(0, 3).concat([last]);
        return list.slice(0, 4);
    }

    visible: shown && (visibleHints.length > 0 || statusNote.length > 0)
    implicitHeight: visible ? 28 : 0
    opacity: root.compact ? 1 : 0.78

    Rectangle {
        visible: root.compact
        anchors.top: parent.top
        width: parent.width
        height: 1
        color: Qt.alpha(Theme.text, 0.08)
    }

    Label {
        anchors.centerIn: parent
        visible: root.statusNote.length > 0
        text: root.statusNote
        font.pixelSize: 11
        color: Theme.subtext
    }

    Row {
        visible: root.statusNote.length === 0
        anchors.centerIn: parent
        spacing: root.compact ? 8 : 12

        Repeater {
            model: root.visibleHints

            Row {
                required property var modelData
                anchors.verticalCenter: parent.verticalCenter
                spacing: 4

                Rectangle {
                    anchors.verticalCenter: parent.verticalCenter
                    height: 18
                    width: keyLbl.implicitWidth + 9
                    radius: 4
                    color: Qt.alpha(Theme.text, 0.09)
                    border.width: 1
                    border.color: Qt.alpha(Theme.text, 0.08)

                    Label {
                        id: keyLbl
                        anchors.centerIn: parent
                        text: modelData.key ?? ""
                        font.pixelSize: 10
                        font.weight: Font.DemiBold
                        color: Theme.text
                    }
                }

                Label {
                    anchors.verticalCenter: parent.verticalCenter
                    text: modelData.label ?? ""
                    font.pixelSize: 11
                    font.weight: Font.Normal
                    color: Theme.subtext
                }
            }
        }
    }
}
