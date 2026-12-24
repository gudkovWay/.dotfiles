import QtQuick
import qs.config
import qs.components
import qs.services

// Inline centered glass modal sheet for Add-to-Playlist (`p`) and Save-Queue-as-Playlist
Item {
    id: root

    property bool open: false
    property bool saveQueueMode: false
    property var targetTrack: null
    property bool reducedMotion: false
    property int cursor: 0

    signal closed()

    readonly property var allPlaylists: Tmus.userPlaylists ?? []
    readonly property string filterText: filterInput.text.trim()
    readonly property var filteredPlaylists: {
        if (saveQueueMode)
            return [];
        const q = filterText.toLowerCase();
        if (!q.length)
            return allPlaylists;
        return allPlaylists.filter(p => String(p.title || "").toLowerCase().includes(q));
    }
    readonly property bool hasExactMatch: {
        const q = filterText.toLowerCase();
        if (!q.length) return true;
        return allPlaylists.some(p => String(p.title || "").toLowerCase() === q);
    }
    readonly property bool showCreateRow: saveQueueMode
        ? filterText.length > 0
        : (filterText.length > 0 && !hasExactMatch)
    readonly property int totalRows: filteredPlaylists.length + (showCreateRow ? 1 : 0)

    function openForTrack(track) {
        saveQueueMode = false;
        targetTrack = track;
        filterInput.text = "";
        cursor = 0;
        open = true;
        if (typeof Tmus.refreshUserPlaylists === "function")
            Tmus.refreshUserPlaylists();
        Qt.callLater(() => filterInput.forceActiveFocus());
    }

    function openForQueueSave() {
        saveQueueMode = true;
        targetTrack = null;
        filterInput.text = "";
        cursor = 0;
        open = true;
        Qt.callLater(() => filterInput.forceActiveFocus());
    }

    function dismiss() {
        open = false;
        closed();
    }

    function clampCursor() {
        if (totalRows <= 0) cursor = 0;
        else cursor = Math.max(0, Math.min(totalRows - 1, cursor));
    }

    function activateRow(idx) {
        if (saveQueueMode) {
            if (!filterText.length)
                return;
            if (typeof Tmus.queueSave === "function")
                Tmus.queueSave(filterText);
            dismiss();
            return;
        }
        if (idx >= 0 && idx < filteredPlaylists.length) {
            const pl = filteredPlaylists[idx];
            if (typeof Tmus.addToPlaylist === "function")
                Tmus.addToPlaylist(Tmus.keyOf(pl.id), targetTrack, pl.title || "Playlist");
            dismiss();
            return;
        }
        if (showCreateRow && idx === filteredPlaylists.length && filterText.length > 0) {
            if (typeof Tmus.createPlaylistAndAdd === "function")
                Tmus.createPlaylistAndAdd(filterText, targetTrack);
            dismiss();
        }
    }

    onTotalRowsChanged: clampCursor()

    anchors.fill: parent
    visible: opacity > 0.01
    opacity: open ? 1 : 0
    z: 30
    Behavior on opacity {
        NumberAnimation { duration: root.reducedMotion ? 70 : 150; easing.type: Easing.OutCubic }
    }

    // Dimmed backdrop inside card
    Rectangle {
        anchors.fill: parent
        radius: Theme.radius + 8
        color: Qt.alpha("#000000", 0.48)

        MouseArea {
            anchors.fill: parent
            onClicked: root.dismiss()
        }
    }

    // Centered sheet
    Rectangle {
        id: sheet

        anchors.centerIn: parent
        width: Math.min(350, parent.width - 28)
        height: sheetCol.implicitHeight + 22
        radius: Theme.radius + 2
        color: Qt.alpha(Theme.surface, 0.98)
        border.width: 1
        border.color: Qt.alpha(Theme.accent, 0.36)
        scale: root.open || root.reducedMotion ? 1 : 0.95
        Behavior on scale {
            enabled: !root.reducedMotion
            NumberAnimation { duration: 160; easing.type: Easing.OutCubic }
        }

        MouseArea { anchors.fill: parent }

        Column {
            id: sheetCol

            x: 12
            y: 11
            width: parent.width - 24
            spacing: 8

            // Header
            Item {
                width: parent.width
                height: 28

                Column {
                    anchors.left: parent.left
                    anchors.right: closeSheetBtn.left
                    anchors.rightMargin: 8
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 1

                    Label {
                        width: parent.width
                        text: root.saveQueueMode ? "Save Queue as Playlist" : "Add to Playlist"
                        font.pixelSize: 13
                        font.weight: Font.DemiBold
                        color: Theme.text
                        elide: Text.ElideRight
                    }

                    Label {
                        visible: text.length > 0
                        width: parent.width
                        text: root.saveQueueMode
                            ? ((Tmus.queue ? Tmus.queue.length : 0) + " tracks in queue")
                            : (root.targetTrack?.title ?? "")
                        font.pixelSize: 11
                        font.weight: Font.Normal
                        color: Theme.subtext
                        elide: Text.ElideRight
                    }
                }

                Rectangle {
                    id: closeSheetBtn
                    width: 24
                    height: 24
                    radius: 6
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    color: Qt.alpha(Theme.text, closeSheetMouse.containsMouse ? 0.14 : 0.06)

                    Icon {
                        anchors.centerIn: parent
                        text: "close"
                        font.pixelSize: 14
                        color: Theme.subtext
                    }

                    MouseArea {
                        id: closeSheetMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.dismiss()
                    }
                }
            }

            // Filter / Name input
            Rectangle {
                width: parent.width
                height: 34
                radius: 8
                color: Qt.alpha(Theme.bg, 0.78)
                border.width: 1
                border.color: filterInput.activeFocus ? Qt.alpha(Theme.accent, 0.65) : Qt.alpha(Theme.text, 0.10)

                Icon {
                    id: fIcon
                    x: 9
                    anchors.verticalCenter: parent.verticalCenter
                    text: root.saveQueueMode ? "playlist_add" : "search"
                    font.pixelSize: 16
                    color: Theme.accent
                }

                TextInput {
                    id: filterInput

                    anchors.left: fIcon.right
                    anchors.leftMargin: 7
                    anchors.right: parent.right
                    anchors.rightMargin: 9
                    anchors.verticalCenter: parent.verticalCenter
                    height: parent.height
                    verticalAlignment: TextInput.AlignVCenter
                    color: Theme.text
                    font.family: Theme.font
                    font.pixelSize: 13
                    selectByMouse: true
                    clip: true

                    Keys.onPressed: event => {
                        const ctrl = !!(event.modifiers & Qt.ControlModifier);
                        const scan = event.nativeScanCode;
                        const ch = (event.text || "").toLowerCase();

                        if (event.key === Qt.Key_Escape || (ctrl && (event.key === Qt.Key_H || scan === 43 || ch === "р"))) {
                            if (!event.isAutoRepeat)
                                root.dismiss();
                            event.accepted = true;
                            return;
                        }
                        if (event.key === Qt.Key_Down || (ctrl && (event.key === Qt.Key_J || scan === 44 || ch === "о" || event.key === Qt.Key_N || scan === 57))) {
                            if (root.totalRows > 0)
                                root.cursor = (root.cursor + 1) % root.totalRows;
                            event.accepted = true;
                            return;
                        }
                        if (event.key === Qt.Key_Up || (ctrl && (event.key === Qt.Key_K || scan === 45 || ch === "л" || event.key === Qt.Key_P || scan === 33))) {
                            if (root.totalRows > 0)
                                root.cursor = (root.cursor - 1 + root.totalRows) % root.totalRows;
                            event.accepted = true;
                            return;
                        }
                        if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter || (ctrl && (event.key === Qt.Key_L || scan === 46 || ch === "д"))) {
                            if (!event.isAutoRepeat)
                                root.activateRow(root.cursor);
                            event.accepted = true;
                            return;
                        }
                    }

                    Label {
                        anchors.verticalCenter: parent.verticalCenter
                        visible: !filterInput.text.length
                        text: root.saveQueueMode ? "New playlist name…" : "Filter or create playlist…"
                        font.pixelSize: 12
                        font.weight: Font.Normal
                        color: Qt.alpha(Theme.subtext, 0.72)
                    }
                }
            }

            // Playlist list (Add-to-Playlist mode)
            Item {
                visible: !root.saveQueueMode
                width: parent.width
                height: Math.min(204, Math.max(36, root.filteredPlaylists.length * 34))

                Label {
                    anchors.centerIn: parent
                    visible: root.filteredPlaylists.length === 0 && !root.showCreateRow
                    text: Tmus.userPlaylistsLoading ? "Loading playlists…" : "Type a name to create a playlist"
                    font.pixelSize: 12
                    color: Theme.subtext
                }

                ListView {
                    id: plList

                    anchors.fill: parent
                    clip: true
                    spacing: 2
                    boundsBehavior: Flickable.StopAtBounds
                    model: root.filteredPlaylists.length

                    delegate: Rectangle {
                        required property int index
                        readonly property var pl: root.filteredPlaylists[index] ?? ({})
                        readonly property bool selected: index === root.cursor

                        width: plList.width
                        height: 32
                        radius: 7
                        color: selected ? Qt.alpha(Theme.accent, 0.16) : (plMouse.containsMouse ? Qt.alpha(Theme.text, 0.07) : "transparent")
                        border.width: selected ? 1 : 0
                        border.color: Qt.alpha(Theme.accent, 0.35)

                        Icon {
                            id: plIcon
                            x: 8
                            anchors.verticalCenter: parent.verticalCenter
                            text: "queue_music"
                            font.pixelSize: 16
                            color: selected ? Theme.accent : Theme.subtext
                        }

                        Label {
                            anchors.left: plIcon.right
                            anchors.leftMargin: 8
                            anchors.right: plCount.left
                            anchors.rightMargin: 8
                            anchors.verticalCenter: parent.verticalCenter
                            text: pl.title ?? ""
                            font.pixelSize: 12
                            font.weight: selected ? Font.DemiBold : Font.Medium
                            color: selected ? Theme.accent : Theme.text
                            elide: Text.ElideRight
                        }

                        Label {
                            id: plCount
                            anchors.right: parent.right
                            anchors.rightMargin: 9
                            anchors.verticalCenter: parent.verticalCenter
                            text: pl.track_count !== undefined && pl.track_count !== null ? String(pl.track_count) : ""
                            font.pixelSize: 11
                            color: Theme.subtext
                        }

                        MouseArea {
                            id: plMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onEntered: root.cursor = index
                            onClicked: {
                                Sfx.tap("click");
                                root.activateRow(index);
                            }
                        }
                    }
                }
            }

            // "+ Create playlist" CTA row
            Rectangle {
                visible: root.showCreateRow
                width: parent.width
                height: 34
                radius: 8
                readonly property bool selected: root.cursor === root.filteredPlaylists.length
                color: selected ? Theme.accent : Qt.alpha(Theme.accent, createMouse.containsMouse ? 0.22 : 0.14)
                border.width: 1
                border.color: Qt.alpha(Theme.accent, 0.45)

                Row {
                    anchors.verticalCenter: parent.verticalCenter
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.leftMargin: 10
                    anchors.rightMargin: 10
                    spacing: 6

                    Icon {
                        anchors.verticalCenter: parent.verticalCenter
                        text: "add"
                        font.pixelSize: 16
                        color: parent.parent.selected ? Theme.bg : Theme.accent
                    }

                    Label {
                        anchors.verticalCenter: parent.verticalCenter
                        width: parent.width - 24
                        text: root.saveQueueMode
                            ? ("Save as \"" + root.filterText + "\"")
                            : ("Create \"" + root.filterText + "\" & add")
                        font.pixelSize: 12
                        font.weight: Font.DemiBold
                        color: parent.parent.selected ? Theme.bg : Theme.accent
                        elide: Text.ElideRight
                    }
                }

                MouseArea {
                    id: createMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onEntered: root.cursor = root.filteredPlaylists.length
                    onClicked: {
                        Sfx.tap("click");
                        root.activateRow(root.filteredPlaylists.length);
                    }
                }
            }
        }
    }
}
