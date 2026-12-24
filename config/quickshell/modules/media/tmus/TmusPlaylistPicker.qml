import QtQuick
import QtQuick.Controls as QQC
import qs.config
import qs.components
import qs.services

// Inline centered glass modal sheet for Add-to-Playlist (`p`), Save-Queue, New Playlist, and Rename Playlist
Item {
    id: root

    property bool open: false
    property bool compact: false
    property bool saveQueueMode: false
    property bool createOnlyMode: false
    property bool renameMode: false
    property string renamePlaylistId: ""
    property string renameInitialTitle: ""
    property var targetTrack: null
    property bool reducedMotion: false
    property int cursor: 0
    property string validationHint: ""
    property point lastPointer: Qt.point(-1, -1)

    signal opened()
    signal closed()

    readonly property bool isInputOnlyMode: saveQueueMode || createOnlyMode || renameMode
    readonly property bool queueIsEmpty: (Tmus.queue ? Tmus.queue.length : 0) === 0

    // Writable, deduplicated playlists only (excludes local:liked and read-only YTM mixes)
    readonly property var allPlaylists: {
        const raw = Tmus.userPlaylists ?? [];
        const out = [];
        const seen = {};
        for (let i = 0; i < raw.length; ++i) {
            const p = raw[i];
            if (!p)
                continue;
            const k = Tmus.keyOf(p.id);
            if (k && seen[k])
                continue;
            if (k)
                seen[k] = true;
            const writable = typeof Tmus.isWritablePlaylist === "function"
                ? Tmus.isWritablePlaylist(p)
                : !(k === "local:liked" || /^(SS|RDEM|RDCLAK|OLAK5uy_)/.test(String(typeof Tmus.rawIdOf === "function" ? Tmus.rawIdOf(p.id) : (p.id?.id ?? ""))));
            if (writable)
                out.push(p);
        }
        return out;
    }

    readonly property string filterText: filterInput.text.trim()
    readonly property var filteredPlaylists: {
        if (isInputOnlyMode)
            return [];
        const q = filterText.toLowerCase();
        if (!q.length)
            return allPlaylists;
        return allPlaylists.filter(p => String(p.title || "").toLowerCase().includes(q));
    }
    readonly property bool hasExactMatch: {
        const q = filterText.toLowerCase();
        if (!q.length)
            return true;
        return allPlaylists.some(p => String(p.title || "").toLowerCase() === q);
    }
    readonly property bool canSubmitInputOnly: {
        if (saveQueueMode)
            return filterText.length > 0 && !queueIsEmpty;
        if (createOnlyMode)
            return filterText.length > 0;
        if (renameMode)
            return filterText.length > 0 && filterText !== renameInitialTitle;
        return false;
    }
    readonly property bool showCreateRow: isInputOnlyMode
        ? true
        : (filterText.length > 0 && !hasExactMatch)
    readonly property int totalRows: isInputOnlyMode
        ? (canSubmitInputOnly ? 1 : 0)
        : (filteredPlaylists.length + (showCreateRow ? 1 : 0))

    function resetModes() {
        saveQueueMode = false;
        createOnlyMode = false;
        renameMode = false;
        renamePlaylistId = "";
        renameInitialTitle = "";
        validationHint = "";
        lastPointer = Qt.point(-1, -1);
    }

    function openForTrack(track) {
        resetModes();
        targetTrack = track;
        filterInput.text = "";
        cursor = 0;
        open = true;
        if (typeof Tmus.refreshUserPlaylists === "function")
            Tmus.refreshUserPlaylists();
        opened();
        Qt.callLater(() => { if (root.open) filterInput.forceActiveFocus(); });
    }

    function openForQueueSave() {
        resetModes();
        saveQueueMode = true;
        targetTrack = null;
        filterInput.text = "";
        cursor = 0;
        if (queueIsEmpty)
            validationHint = "Queue is empty";
        open = true;
        opened();
        Qt.callLater(() => { if (root.open) filterInput.forceActiveFocus(); });
    }

    function openForNewPlaylist() {
        resetModes();
        createOnlyMode = true;
        targetTrack = null;
        filterInput.text = "";
        cursor = 0;
        open = true;
        opened();
        Qt.callLater(() => { if (root.open) filterInput.forceActiveFocus(); });
    }

    function openForRename(playlistId, currentTitle) {
        resetModes();
        renameMode = true;
        renamePlaylistId = Tmus.keyOf(playlistId) || String(playlistId || "");
        renameInitialTitle = String(currentTitle || "").trim();
        targetTrack = null;
        filterInput.text = renameInitialTitle;
        cursor = 0;
        open = true;
        opened();
        Qt.callLater(() => {
            if (root.open) {
                filterInput.forceActiveFocus();
                filterInput.selectAll();
            }
        });
    }

    function dismiss() {
        if (!open)
            return;
        open = false;
        validationHint = "";
        closed();
    }

    function clampCursor() {
        if (totalRows <= 0)
            cursor = 0;
        else
            cursor = Math.max(0, Math.min(totalRows - 1, cursor));
    }

    function activateRow(idx) {
        if (saveQueueMode) {
            if (queueIsEmpty) {
                validationHint = "Queue is empty";
                return;
            }
            if (!filterText.length) {
                validationHint = "Enter a playlist name";
                return;
            }
            if (typeof Tmus.queueSave === "function")
                Tmus.queueSave(filterText);
            dismiss();
            return;
        }
        if (createOnlyMode) {
            if (!filterText.length) {
                validationHint = "Enter a playlist name";
                return;
            }
            if (typeof Tmus.createPlaylist === "function")
                Tmus.createPlaylist(filterText);
            else if (typeof Tmus.createPlaylistAndAdd === "function")
                Tmus.createPlaylistAndAdd(filterText, null);
            dismiss();
            return;
        }
        if (renameMode) {
            if (!filterText.length) {
                validationHint = "Enter a new playlist name";
                return;
            }
            if (filterText === renameInitialTitle) {
                validationHint = "Enter a different name";
                return;
            }
            if (renamePlaylistId && typeof Tmus.renamePlaylist === "function")
                Tmus.renamePlaylist(renamePlaylistId, filterText);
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

    function handleKeyEvent(event) {
        const ctrl = !!(event.modifiers & Qt.ControlModifier);
        const shift = !!(event.modifiers & Qt.ShiftModifier);
        const alt = !!(event.modifiers & Qt.AltModifier);
        const meta = !!(event.modifiers & Qt.MetaModifier);
        const scan = event.nativeScanCode;
        const ch = (event.text || "").toLowerCase();

        // Allowlist: Ctrl+Up / Ctrl+Down bubbles to MediaShade volume control
        if (ctrl && !alt && !meta && (event.key === Qt.Key_Up || event.key === Qt.Key_Down)) {
            event.accepted = false;
            return false;
        }

        // Escape or Ctrl+H: dismiss sheet
        if (event.key === Qt.Key_Escape || (ctrl && !alt && !meta && !shift && (event.key === Qt.Key_H || scan === 43 || ch === "р"))) {
            if (!event.isAutoRepeat)
                root.dismiss();
            event.accepted = true;
            return true;
        }

        // Ctrl+U: clear filter / name input
        if (ctrl && !alt && !meta && !shift && (event.key === Qt.Key_U || scan === 30 || ch === "г")) {
            if (!event.isAutoRepeat) {
                filterInput.text = "";
                root.validationHint = "";
            }
            event.accepted = true;
            return true;
        }

        // Next row: Down / Tab / Ctrl+J / Ctrl+N
        if ((event.key === Qt.Key_Down && !ctrl && !alt && !meta && !shift) ||
            (event.key === Qt.Key_Tab && !ctrl && !alt && !meta && !shift) ||
            (ctrl && !alt && !meta && !shift && (event.key === Qt.Key_J || scan === 44 || ch === "о" || event.key === Qt.Key_N || scan === 57 || ch === "т"))) {
            if (root.totalRows > 0)
                root.cursor = (root.cursor + 1) % root.totalRows;
            event.accepted = true;
            return true;
        }

        // Previous row: Up / Backtab / Shift+Tab / Ctrl+K / Ctrl+P
        if ((event.key === Qt.Key_Up && !ctrl && !alt && !meta && !shift) ||
            event.key === Qt.Key_Backtab ||
            (event.key === Qt.Key_Tab && shift && !ctrl && !alt && !meta) ||
            (ctrl && !alt && !meta && !shift && (event.key === Qt.Key_K || scan === 45 || ch === "л" || event.key === Qt.Key_P || scan === 33 || ch === "з"))) {
            if (root.totalRows > 0)
                root.cursor = (root.cursor - 1 + root.totalRows) % root.totalRows;
            event.accepted = true;
            return true;
        }

        // Confirm: Enter / Return / Ctrl+L
        if (((event.key === Qt.Key_Return || event.key === Qt.Key_Enter) && !alt && !meta) ||
            (ctrl && !alt && !meta && !shift && (event.key === Qt.Key_L || scan === 46 || ch === "д"))) {
            if (!event.isAutoRepeat)
                root.activateRow(root.cursor);
            event.accepted = true;
            return true;
        }

        return false;
    }

    // Fallback router called by TmusView.handleKey if filterInput lost focus while sheet is open
    function handleExternalKey(event) {
        if (!open)
            return false;
        if (handleKeyEvent(event))
            return true;
        const ctrl = !!(event.modifiers & Qt.ControlModifier);
        const alt = !!(event.modifiers & Qt.AltModifier);
        const meta = !!(event.modifiers & Qt.MetaModifier);
        if (ctrl && !alt && !meta && (event.key === Qt.Key_Up || event.key === Qt.Key_Down)) {
            event.accepted = false;
            return false;
        }
        filterInput.forceActiveFocus();
        event.accepted = true;
        return true;
    }

    onTotalRowsChanged: clampCursor()
    onCursorChanged: {
        if (!isInputOnlyMode && cursor >= 0 && cursor < filteredPlaylists.length)
            plList.positionViewAtIndex(cursor, ListView.Contain);
    }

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
        radius: root.compact ? 0 : (Theme.radius + 8)
        color: Qt.alpha("#000000", 0.48)

        MouseArea {
            anchors.fill: parent
            enabled: root.open
            acceptedButtons: Qt.AllButtons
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

        MouseArea {
            anchors.fill: parent
            enabled: root.open
            acceptedButtons: Qt.AllButtons
            onClicked: filterInput.forceActiveFocus()
        }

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
                        text: root.saveQueueMode
                            ? "Save Queue as Playlist"
                            : root.createOnlyMode
                                ? "New Playlist"
                                : root.renameMode
                                    ? "Rename Playlist"
                                    : "Add to Playlist"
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
                            : root.createOnlyMode
                                ? "Creates a local playlist"
                                : root.renameMode
                                    ? root.renameInitialTitle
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
                        enabled: root.open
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
                border.color: root.validationHint.length > 0
                    ? Qt.alpha(Theme.urgent, 0.65)
                    : (filterInput.activeFocus ? Qt.alpha(Theme.accent, 0.65) : Qt.alpha(Theme.text, 0.10))

                Icon {
                    id: fIcon
                    x: 9
                    anchors.verticalCenter: parent.verticalCenter
                    text: root.renameMode ? "edit" : (root.isInputOnlyMode ? "playlist_add" : "search")
                    font.pixelSize: 16
                    color: root.validationHint.length > 0 ? Theme.urgent : Theme.accent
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

                    onTextEdited: root.validationHint = ""
                    Keys.onPressed: event => root.handleKeyEvent(event)

                    Label {
                        anchors.verticalCenter: parent.verticalCenter
                        width: parent.width
                        visible: !filterInput.text.length
                        text: root.renameMode
                            ? "New playlist name…"
                            : root.isInputOnlyMode
                                ? "New playlist name…"
                                : "Filter or create playlist…"
                        font.pixelSize: 12
                        font.weight: Font.Normal
                        color: Qt.alpha(Theme.subtext, 0.72)
                        elide: Text.ElideRight
                    }
                }
            }

            // Validation hint (empty name / empty queue feedback)
            Label {
                visible: root.validationHint.length > 0
                width: parent.width
                text: root.validationHint
                font.pixelSize: 11
                color: Theme.urgent
                elide: Text.ElideRight
            }

            // Playlist list (Add-to-Playlist mode)
            Item {
                visible: !root.isInputOnlyMode && (root.filteredPlaylists.length > 0 || !root.showCreateRow)
                width: parent.width
                height: Math.min(root.compact ? 124 : 204, Math.max(36, root.filteredPlaylists.length * 34))

                Label {
                    anchors.centerIn: parent
                    width: parent.width - 16
                    horizontalAlignment: Text.AlignHCenter
                    wrapMode: Text.WordWrap
                    visible: root.filteredPlaylists.length === 0 && !root.showCreateRow
                    text: Tmus.userPlaylistsLoading
                        ? "Loading playlists…"
                        : ((Tmus.userPlaylistsError && Tmus.userPlaylistsError.length > 0)
                            ? Tmus.userPlaylistsError
                            : "Type a name to create a playlist")
                    font.pixelSize: 12
                    color: (Tmus.userPlaylistsError && Tmus.userPlaylistsError.length > 0 && !Tmus.userPlaylistsLoading)
                        ? Theme.urgent
                        : Theme.subtext
                }

                ListView {
                    id: plList

                    anchors.fill: parent
                    anchors.rightMargin: plBar.policy === QQC.ScrollBar.AlwaysOn ? 8 : 0
                    clip: true
                    spacing: 2
                    boundsBehavior: Flickable.StopAtBounds
                    model: root.filteredPlaylists.length

                    QQC.ScrollBar.vertical: QQC.ScrollBar {
                        id: plBar
                        parent: plList.parent
                        z: 2
                        x: plList.parent.width - width
                        y: 2
                        height: plList.height - 4
                        width: 6
                        policy: plList.contentHeight > plList.height ? QQC.ScrollBar.AlwaysOn : QQC.ScrollBar.AlwaysOff
                        opacity: hovered || pressed || plList.moving ? 0.75 : 0.35
                        Behavior on opacity { NumberAnimation { duration: 150 } }
                        background: null
                        contentItem: Rectangle {
                            implicitWidth: 4
                            radius: 2
                            color: plBar.pressed ? Theme.accent : Qt.alpha(Theme.subtext, plBar.hovered ? 0.75 : 0.48)
                        }
                    }

                    delegate: Rectangle {
                        required property int index
                        readonly property var pl: root.filteredPlaylists[index] ?? ({})
                        readonly property bool selected: index === root.cursor
                        readonly property string prov: Tmus.providerOf(pl.id)
                        readonly property string provTag: prov === "ytmusic" ? "YTM" : prov === "soundcloud" ? "SC" : prov === "local" ? "LOC" : ""
                        readonly property color provColor: prov === "ytmusic"
                            ? (Theme.light ? "#c62828" : "#ff5c5c")
                            : prov === "soundcloud"
                                ? (Theme.light ? "#c65102" : "#ff8533")
                                : Theme.accent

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
                            text: prov === "local" ? "folder_special" : "queue_music"
                            font.pixelSize: 16
                            color: selected ? Theme.accent : Theme.subtext
                        }

                        Label {
                            anchors.left: plIcon.right
                            anchors.leftMargin: 8
                            anchors.right: plMetaRow.left
                            anchors.rightMargin: 8
                            anchors.verticalCenter: parent.verticalCenter
                            text: pl.title ?? ""
                            font.pixelSize: 12
                            font.weight: selected ? Font.DemiBold : Font.Medium
                            color: selected ? Theme.accent : Theme.text
                            elide: Text.ElideRight
                        }

                        Row {
                            id: plMetaRow
                            anchors.right: parent.right
                            anchors.rightMargin: 8
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: 6

                            Rectangle {
                                visible: provTag.length > 0
                                anchors.verticalCenter: parent.verticalCenter
                                height: 15
                                width: provLbl.implicitWidth + 8
                                radius: 4
                                color: Qt.alpha(provColor, 0.15)

                                Label {
                                    id: provLbl
                                    anchors.centerIn: parent
                                    text: provTag
                                    font.pixelSize: 9
                                    font.weight: Font.DemiBold
                                    color: provColor
                                }
                            }

                            Label {
                                visible: pl.track_count !== undefined && pl.track_count !== null
                                anchors.verticalCenter: parent.verticalCenter
                                text: pl.track_count !== undefined && pl.track_count !== null ? String(pl.track_count) : ""
                                font.pixelSize: 11
                                color: Theme.subtext
                            }
                        }

                        MouseArea {
                            id: plMouse
                            anchors.fill: parent
                            enabled: root.open
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onPositionChanged: mouse => {
                                const p = mapToGlobal(mouse.x, mouse.y);
                                if (root.lastPointer.x < 0) {
                                    root.lastPointer = p;
                                    return;
                                }
                                const dx = p.x - root.lastPointer.x;
                                const dy = p.y - root.lastPointer.y;
                                if (dx * dx + dy * dy < 9)
                                    return;
                                root.lastPointer = p;
                                if (root.cursor !== index) {
                                    root.cursor = index;
                                    Sfx.play("hover");
                                }
                            }
                            onClicked: {
                                Sfx.tap("click");
                                root.activateRow(index);
                            }
                        }
                    }
                }
            }

            // "+ Create / Save / Rename" CTA row
            Rectangle {
                id: ctaRow

                readonly property bool ctaEnabled: root.isInputOnlyMode ? root.canSubmitInputOnly : (root.filterText.length > 0)
                readonly property bool selected: ctaEnabled && (root.isInputOnlyMode ? (root.cursor === 0) : (root.cursor === root.filteredPlaylists.length))

                visible: root.showCreateRow
                width: parent.width
                height: 34
                radius: 8
                opacity: ctaEnabled ? 1 : 0.45
                color: selected ? Theme.accent : Qt.alpha(Theme.accent, (ctaEnabled && createMouse.containsMouse) ? 0.22 : 0.14)
                border.width: 1
                border.color: Qt.alpha(Theme.accent, ctaEnabled ? 0.45 : 0.22)

                Row {
                    anchors.verticalCenter: parent.verticalCenter
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.leftMargin: 10
                    anchors.rightMargin: 10
                    spacing: 6

                    Icon {
                        anchors.verticalCenter: parent.verticalCenter
                        text: root.renameMode ? "check" : "add"
                        font.pixelSize: 16
                        color: ctaRow.selected ? Theme.bg : Theme.accent
                    }

                    Label {
                        anchors.verticalCenter: parent.verticalCenter
                        width: parent.width - 24
                        text: {
                            if (root.saveQueueMode)
                                return root.queueIsEmpty
                                    ? "Queue is empty"
                                    : (root.filterText.length > 0 ? ("Save as \"" + root.filterText + "\"") : "Type a playlist name…");
                            if (root.createOnlyMode)
                                return root.filterText.length > 0 ? ("Create \"" + root.filterText + "\"") : "Type a playlist name…";
                            if (root.renameMode)
                                return root.filterText.length > 0 ? ("Rename to \"" + root.filterText + "\"") : "Type a new name…";
                            return "Create \"" + root.filterText + "\" & add";
                        }
                        font.pixelSize: 12
                        font.weight: Font.DemiBold
                        color: ctaRow.selected ? Theme.bg : Theme.accent
                        elide: Text.ElideRight
                    }
                }

                MouseArea {
                    id: createMouse
                    anchors.fill: parent
                    enabled: root.open
                    hoverEnabled: true
                    cursorShape: ctaRow.ctaEnabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                    onPositionChanged: mouse => {
                        if (!ctaRow.ctaEnabled)
                            return;
                        const p = mapToGlobal(mouse.x, mouse.y);
                        if (root.lastPointer.x < 0) {
                            root.lastPointer = p;
                            return;
                        }
                        const dx = p.x - root.lastPointer.x;
                        const dy = p.y - root.lastPointer.y;
                        if (dx * dx + dy * dy < 9)
                            return;
                        root.lastPointer = p;
                        const targetIdx = root.isInputOnlyMode ? 0 : root.filteredPlaylists.length;
                        if (root.cursor !== targetIdx) {
                            root.cursor = targetIdx;
                            Sfx.play("hover");
                        }
                    }
                    onClicked: {
                        Sfx.tap("click");
                        root.activateRow(root.isInputOnlyMode ? 0 : root.filteredPlaylists.length);
                    }
                }
            }
        }
    }
}
