import QtQuick
import QtQuick.Controls as QQC
import Quickshell.Widgets
import qs.config
import qs.components
import qs.services

// Очередь, поиск и библиотека tmus внутри попапа плеера: тот же язык, что у
// QueueView — шапка с поиском, строки 48 px с номером, обложкой 36 px и двумя
// подписями. Отдельного оверлея нет: это режим Super+M, а не второй экран.
Item {
    id: root

    property bool active: false
    // Компактный режим для превью-попапа в баре (MediaPopout); false — полная шторка (MediaShade)
    property bool compact: false
    signal back
    // Поле поиска просит клавиатуру у панели
    signal typing

    implicitHeight: column.implicitHeight

    readonly property string query: search.text.trim()
    readonly property bool searching: query.length > 0
    readonly property bool inPlaylist: Tmus.tab === "tracks"
    readonly property bool rateable: searching || Tmus.tab !== "library"
    readonly property int visibleRows: compact ? 5 : 7
    readonly property var rows: searching ? Tmus.results
        : Tmus.tab === "library" ? Tmus.library
        : inPlaylist ? Tmus.playlistTracks
        : Tmus.queue
    readonly property int rowHeight: 48
    readonly property int numberWidth: Math.max(20, String(Math.max(1, rows.length)).length * 9 + 2)
    property int cursor: 0
    // Наведение мыши перехватывает курсор только после реального движения указателя,
    // а не когда список открывается, меняется или скроллится под неподвижной мышью;
    // клавиатурная навигация (j/k, стрелки) всегда имеет приоритет.
    property bool mouseActive: false
    property point lastCursor: Qt.point(-1, -1)

    function resetMouseTracking() {
        mouseActive = false;
        lastCursor = Qt.point(-1, -1);
        keyboardLock.stop();
    }

    function noteKeyboardNav() {
        mouseActive = false;
        keyboardLock.restart();
    }

    function cursorMoved(item, x, y) {
        const p = item.mapToGlobal(x, y);
        if (lastCursor.x < 0) {
            lastCursor = p;
            return false;
        }
        const dx = p.x - lastCursor.x;
        const dy = p.y - lastCursor.y;
        if (dx * dx + dy * dy < 16)
            return false;
        lastCursor = p;
        if (keyboardLock.running)
            return false;
        mouseActive = true;
        return true;
    }

    function hoverRow(item, x, y, index) {
        if (!cursorMoved(item, x, y))
            return;
        if (index !== cursor && index >= 0 && index < rows.length) {
            cursor = index;
            Sfx.play("hoverPop");
        }
    }

    function clampCursor() {
        if (!rows || !rows.length) {
            cursor = 0;
            return;
        }
        if (cursor < 0)
            cursor = 0;
        else if (cursor >= rows.length)
            cursor = rows.length - 1;
    }

    function moveCursor(delta) {
        noteKeyboardNav();
        if (!rows || !rows.length)
            return;
        const next = Math.max(0, Math.min(rows.length - 1, cursor + delta));
        if (next !== cursor) {
            cursor = next;
            list.noteUserScroll();
            list.positionViewAtIndex(cursor, ListView.Contain);
        }
        if (inPlaylist && Tmus.playlistNext && delta > 0 && cursor >= rows.length - 3)
            Tmus.loadPlaylist(true);
    }

    function switchTab() {
        noteKeyboardNav();
        if (search.text.length > 0)
            search.text = "";
        Tmus.tab = Tmus.tab === "library" ? "queue" : "library";
    }

    function handleKey(event) {
        const ctrl = !!(event.modifiers & Qt.ControlModifier);
        const ch = (event.text || "").toLowerCase();

        // Ctrl+Up/Down отдаём родителю (громкость в MediaShade)
        if (ctrl && (event.key === Qt.Key_Up || event.key === Qt.Key_Down))
            return;

        if (event.key === Qt.Key_Escape) {
            if (root.searching)
                search.text = "";
            else if (root.inPlaylist)
                Tmus.tab = "library";
            else
                root.back();
        } else if (event.key === Qt.Key_Down || (!ctrl && (event.key === Qt.Key_J || event.key === 0x041e || ch === "о"))) {
            root.moveCursor(1);
        } else if (event.key === Qt.Key_Up || (!ctrl && (event.key === Qt.Key_K || event.key === 0x041b || ch === "л"))) {
            root.moveCursor(-1);
        } else if (event.key === Qt.Key_PageDown) {
            root.moveCursor(root.visibleRows);
        } else if (event.key === Qt.Key_PageUp) {
            root.moveCursor(-root.visibleRows);
        } else if (event.key === Qt.Key_Home) {
            root.moveCursor(-root.cursor);
        } else if (event.key === Qt.Key_End) {
            root.moveCursor((root.rows ? root.rows.length : 1) - 1 - root.cursor);
            if (root.inPlaylist && Tmus.playlistNext)
                Tmus.loadPlaylist(true);
        } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
            root.play(root.cursor);
        } else if (event.key === Qt.Key_Backspace && root.inPlaylist) {
            Tmus.tab = "library";
        } else if (event.key === Qt.Key_Tab || event.key === Qt.Key_Backtab) {
            root.switchTab();
        } else if (!ctrl && (event.key === Qt.Key_C || event.key === 0x0421 || ch === "с")) {
            Tmus.cycleSource();
        } else if (!ctrl && (event.key === Qt.Key_L || event.key === 0x0414 || ch === "д")) {
            root.toggleCursorLike();
        } else if (!ctrl && (event.key === Qt.Key_D || event.key === 0x0412 || ch === "в")) {
            root.toggleCursorDislike();
        } else if (event.key === Qt.Key_Slash || (ctrl && (event.key === Qt.Key_F || event.key === 0x0410 || ch === "а"))) {
            root.focusSearch();
        } else if (!ctrl && (event.key === Qt.Key_G || event.key === 0x041f || ch === "п")) {
            if (root.canJumpPlaying)
                root.jumpToPlaying();
        } else if (event.key === Qt.Key_Space && Players.current?.canTogglePlaying) {
            Players.current.togglePlaying();
        } else {
            return;
        }
        event.accepted = true;
    }

    Keys.onPressed: event => root.handleKey(event)

    onRowsChanged: clampCursor()

    // Память скролла по вкладкам/плейлистам ("queue", "library", "tracks:<id>")
    property var scrollMemory: ({})
    property bool queueScrollManual: false
    property string queueManualTrackKey: ""
    readonly property string playingTrackKey: Tmus.queueIndex + ":" + Tmus.trackId
    readonly property bool canJumpPlaying: Tmus.queueIndex >= 0 && Tmus.queue.length > 0
    readonly property real scrollOffset: list.scrollOffset
    readonly property bool playingInView: {
        if (root.searching || Tmus.tab !== "queue" || !canJumpPlaying || list.height <= 0)
            return false;
        const top = list.scrollOffset;
        const rowTop = Tmus.queueIndex * root.rowHeight;
        const rowBottom = rowTop + root.rowHeight;
        return rowTop >= top - 2 && rowBottom <= top + list.height + 2;
    }
    readonly property string countText: {
        if (root.searching)
            return root.rows.length > 0 ? String(root.rows.length) : "";
        if (Tmus.tab === "queue") {
            if (!Tmus.queue.length)
                return "";
            return Tmus.queueIndex >= 0
                ? (Tmus.queueIndex + 1) + " / " + Tmus.queue.length
                : String(Tmus.queue.length);
        }
        if (Tmus.tab === "library")
            return Tmus.library.length > 0 ? String(Tmus.library.length) : "";
        if (root.inPlaylist)
            return Tmus.playlistTracks.length > 0
                ? Tmus.playlistTracks.length + (Tmus.playlistLoadingMore ? "…" : (Tmus.playlistNext ? "+" : ""))
                : "";
        return "";
    }

    function viewKey() {
        if (searching)
            return "";
        if (Tmus.tab === "tracks")
            return Tmus.playlistId ? ("tracks:" + Tmus.playlistId) : "";
        return Tmus.tab;
    }

    function shouldCenterPlaying() {
        if (searching || Tmus.tab !== "queue" || Tmus.queueIndex < 0)
            return false;
        if (!queueScrollManual)
            return true;
        return queueManualTrackKey !== playingTrackKey;
    }

    function jumpToPlaying() {
        if (Tmus.queueIndex < 0)
            return;
        noteKeyboardNav();
        queueScrollManual = false;
        queueManualTrackKey = playingTrackKey;
        if (search.text.length > 0)
            search.text = "";
        if (Tmus.tab !== "queue")
            Tmus.tab = "queue";
        list.scheduleRestore();
    }

    onPlayingTrackKeyChanged: {
        if (queueScrollManual && queueManualTrackKey !== playingTrackKey)
            queueScrollManual = false;
        if (root.active && !root.searching && Tmus.tab === "queue" && !list.isUserScrolling())
            list.scheduleRestore();
    }

    onActiveChanged: {
        resetMouseTracking();
        if (!active) {
            search.text = "";
            list.pendingIndex = -1;
            list.pendingOffset = -1;
            return;
        }
        if (queueScrollManual && queueManualTrackKey !== playingTrackKey)
            queueScrollManual = false;
        Tmus.refreshRatings();
        Tmus.refreshSource();
        if (Tmus.tab === "library")
            Tmus.refreshLibrary();
        else if (Tmus.tab !== "tracks")
            Tmus.refreshQueue();
        list.scheduleRestore();
    }
    onSearchingChanged: {
        cursor = 0;
        noteKeyboardNav();
        if (active)
            list.scheduleRestore();
    }

    // Переключение вкладки уже открытого списка тоже подгружает данные
    Connections {
        target: Tmus
        function onTabChanged() {
            root.cursor = 0;
            root.noteKeyboardNav();
            search.text = "";
            if (root.active) {
                root.refresh();
                list.scheduleRestore();
            }
        }
        function onSourceChanged() {
            if (!root.active)
                return;
            root.cursor = 0;
            root.noteKeyboardNav();
            if (root.searching || Tmus.tab === "library")
                root.refresh();
        }
        function onQueueLenChanged() {
            if (root.active && !root.searching && Tmus.tab === "queue" && Tmus.queueLen !== Tmus.queue.length)
                Tmus.refreshQueue();
        }
        function onLibraryVersionChanged() {
            if (root.active && Tmus.tab === "library")
                Tmus.refreshLibrary();
        }
        function onPlaylistLoadingChanged() {
            if (!Tmus.playlistLoading && !Tmus.lastError && root.active && root.inPlaylist)
                list.maybeLoadMorePlaylist(false);
        }
    }

    // "/" из попапа: клавиатура уходит в поле поиска
    function focusSearch() {
        root.typing();
        search.forceActiveFocus();
    }
    function refresh() {
        if (searching)
            Tmus.search(query, "tracks");
        else if (Tmus.tab === "library")
            Tmus.refreshLibrary();
        else if (Tmus.tab !== "tracks")
            Tmus.refreshQueue();
    }
    function idOf(entry) {
        if (!entry)
            return "";
        const t = entry.track || entry;
        const id = t.id;
        if (typeof id === "string")
            return id;
        if (id && id.provider !== undefined)
            return id.provider + ":" + id.id;
        return "";
    }
    function trackOf(entry) {
        return entry && entry.track ? entry.track : entry;
    }
    function providerIdOf(entry) {
        const t = trackOf(entry);
        const id = t ? t.id : null;
        if (!id)
            return "";
        return typeof id === "string" ? id.split(":")[0] : (id.provider ?? "");
    }
    function providerTag(entry) {
        const p = providerIdOf(entry);
        if (p === "ytmusic")
            return "YTM";
        if (p === "soundcloud")
            return "SC";
        if (p === "local")
            return "LOC";
        return "";
    }
    function providerColor(p) {
        if (p === "ytmusic")
            return "#ff5252";
        if (p === "soundcloud")
            return "#ff7a29";
        return Theme.subtext;
    }
    function subtitleText(entry) {
        if (Tmus.tab === "library" && !root.searching)
            return "Playlist";
        return artistText(trackOf(entry));
    }
    // Подписи артистов. Не Array.isArray: объекты из JSON.parse после ListView
    // приходят как QVariantList, и Array.isArray для них false — ветка падала
    // на `?? ""` и Text получал список, рисуя только первый символ.
    function artistText(track) {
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
    // Контекст поиска: очередь — вся видимая выдача, старт — активная строка.
    // `play-context` без `--start` CLI отвергает, а <id> без --start раньше
    // тихо ничего не играл.
    function playSearchContext(index) {
        const ids = [];
        let start = -1;
        for (let i = 0; i < rows.length; ++i) {
            const id = idOf(rows[i]);
            if (!id)
                continue;
            if (i === index)
                start = ids.length;
            ids.push(id);
        }
        if (!ids.length)
            return;
        if (start < 0)
            start = Math.min(index, ids.length - 1);
        Tmus.send(["play-context", ids.join(","), "--start", String(start)]);
    }
    function play(index) {
        const entry = rows[index];
        if (!entry)
            return;
        if (searching)
            playSearchContext(index);
        else if (Tmus.tab === "library")
            Tmus.openPlaylist(entry);                  // плейлист раскрывается, а не играет целиком
        else if (inPlaylist)
            Tmus.send(["play-playlist", Tmus.playlistId, "--track", idOf(entry)]);
        else
            Tmus.send(["queue-goto", String(index)]);
    }
    function rateCursor(kind) {
        if (!root.rateable)
            return;
        const entry = rows[cursor];
        if (!entry)
            return;
        Tmus.rate(trackOf(entry).id, kind);
    }
    function toggleCursorLike() {
        if (!root.rateable)
            return;
        const entry = rows[cursor];
        if (!entry)
            return;
        Tmus.toggleLike(trackOf(entry).id);
    }
    function toggleCursorDislike() {
        if (!root.rateable)
            return;
        const entry = rows[cursor];
        if (!entry)
            return;
        Tmus.toggleDislike(trackOf(entry).id);
    }

    Column {
        id: column

        width: parent.width
        spacing: 8

        // Шапка: библиотека, поиск, назад к обложке
        Item {
            width: parent.width
            height: 32

            Rectangle {
                id: heading
                x: -6
                width: 32
                height: 32
                radius: 16
                anchors.verticalCenter: parent.verticalCenter
                color: Tmus.tab === "library" || root.searching ? Theme.accent : Qt.alpha(Theme.text, headingMouse.containsMouse ? 0.14 : 0.07)
                Behavior on color { ColorAnimation { duration: Theme.anim } }

                Icon {
                    anchors.centerIn: parent
                    text: root.inPlaylist ? "arrow_back" : Tmus.tab === "library" ? "favorite" : "queue_music"
                    font.pixelSize: 18
                    color: Tmus.tab === "library" || root.searching ? Theme.bg : Theme.text
                }
                MouseArea {
                    id: headingMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        search.text = "";
                        if (root.inPlaylist)
                            Tmus.tab = "library";
                        else
                            Tmus.tab = Tmus.tab === "library" ? "queue" : "library";
                    }
                }
            }

            Item {
                anchors.left: heading.right
                anchors.leftMargin: 4
                anchors.right: actions.left
                anchors.rightMargin: 6
                anchors.verticalCenter: parent.verticalCenter
                height: 32

                Icon {
                    id: searchIcon
                    x: 8
                    anchors.verticalCenter: parent.verticalCenter
                    text: "search"
                    font.pixelSize: 15
                    color: Theme.subtext
                }

                TextInput {
                    id: search

                    anchors.fill: parent
                    anchors.leftMargin: 32
                    verticalAlignment: TextInput.AlignVCenter
                    color: Theme.text
                    font.family: Theme.font
                    font.pixelSize: 14
                    selectByMouse: true
                    focus: false
                    clip: true
                    onTextChanged: searchDebounce.restart()
                    onActiveFocusChanged: if (activeFocus) root.typing()
                    Keys.onPressed: event => {
                        if (event.key === Qt.Key_Escape) {
                            if (search.text.length > 0)
                                search.text = "";
                            else
                                root.forceActiveFocus();
                            event.accepted = true;
                        } else if (event.key === Qt.Key_Down) {
                            root.moveCursor(1);
                            event.accepted = true;
                        } else if (event.key === Qt.Key_Up) {
                            root.moveCursor(-1);
                            event.accepted = true;
                        } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                            if (root.rows.length > 0) {
                                root.play(Math.max(0, Math.min(root.cursor, root.rows.length - 1)));
                                root.forceActiveFocus();
                            } else if (root.searching) {
                                searchDebounce.stop();
                                root.refresh();
                            }
                            event.accepted = true;
                        } else if (event.key === Qt.Key_Tab || event.key === Qt.Key_Backtab) {
                            root.forceActiveFocus();
                            root.switchTab();
                            event.accepted = true;
                        }
                    }

                    Label {
                        anchors.verticalCenter: parent.verticalCenter
                        visible: !search.text.length
                        text: root.inPlaylist && Tmus.playlistTitle ? Tmus.playlistTitle : "Search tmus"
                        font.pixelSize: 14
                        color: Theme.subtext
                    }
                }
            }

            Row {
                id: actions

                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                spacing: 4

                // Фильтр источника каталога (ALL -> YTM -> SC), дублирует клавишу C
                Rectangle {
                    id: sourcePill

                    readonly property color accentColor: Tmus.source === "ytmusic"
                        ? "#ff5252"
                        : Tmus.source === "soundcloud"
                            ? "#ff7a29"
                            : Theme.text

                    anchors.verticalCenter: parent.verticalCenter
                    width: sourceLabel.implicitWidth + 14
                    height: 24
                    radius: 12
                    color: Tmus.source !== ""
                        ? Qt.alpha(accentColor, sourceMouse.containsMouse ? 0.28 : 0.18)
                        : Qt.alpha(Theme.text, sourceMouse.containsMouse ? 0.14 : 0.07)
                    Behavior on color { ColorAnimation { duration: Theme.anim } }

                    Label {
                        id: sourceLabel
                        anchors.centerIn: parent
                        text: Tmus.sourceLabel
                        font.pixelSize: 11
                        font.weight: Font.DemiBold
                        color: Tmus.source !== "" ? sourcePill.accentColor : Theme.subtext
                    }

                    MouseArea {
                        id: sourceMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: Tmus.cycleSource()
                    }
                }

                Label {
                    anchors.verticalCenter: parent.verticalCenter
                    visible: root.countText.length > 0 && (root.searching || Tmus.tab !== "queue")
                    text: root.countText
                    font.pixelSize: 12
                    color: Theme.subtext
                    leftPadding: 4
                    rightPadding: 4
                }

                Rectangle {
                    id: jumpPlaying

                    readonly property bool showCounter: !root.searching && Tmus.tab === "queue" && root.countText.length > 0
                    readonly property bool accented: !root.playingInView

                    visible: root.canJumpPlaying
                    width: showCounter ? jumpRow.implicitWidth + 18 : 32
                    height: 32
                    radius: 16
                    anchors.verticalCenter: parent.verticalCenter
                    color: accented
                        ? Qt.alpha(Theme.accent, jumpMouse.containsMouse ? 0.24 : 0.14)
                        : Qt.alpha(Theme.text, jumpMouse.containsMouse ? 0.14 : 0.06)
                    Behavior on color { ColorAnimation { duration: Theme.anim } }

                    Row {
                        id: jumpRow

                        anchors.centerIn: parent
                        spacing: 5

                        Icon {
                            anchors.verticalCenter: parent.verticalCenter
                            text: "my_location"
                            font.pixelSize: jumpPlaying.showCounter ? 15 : 17
                            color: jumpPlaying.accented ? Theme.accent : (jumpMouse.containsMouse ? Theme.text : Theme.subtext)
                        }

                        Label {
                            anchors.verticalCenter: parent.verticalCenter
                            visible: jumpPlaying.showCounter
                            text: root.countText
                            font.pixelSize: 12
                            color: jumpPlaying.accented ? Theme.accent : (jumpMouse.containsMouse ? Theme.text : Theme.subtext)
                        }
                    }

                    MouseArea {
                        id: jumpMouse

                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.jumpToPlaying()
                    }
                }

                Rectangle {
                    id: dismiss
                    width: 32
                    height: 32
                    radius: 16
                    anchors.verticalCenter: parent.verticalCenter
                    color: Qt.alpha(Theme.text, dismissMouse.containsMouse ? 0.14 : 0)

                    Icon {
                        anchors.centerIn: parent
                        text: "arrow_back"
                        font.pixelSize: 18
                        color: Theme.subtext
                    }
                    MouseArea {
                        id: dismissMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.back()
                    }
                }
            }
        }

        // Список: очередь | библиотека | результаты поиска
        Item {
            width: parent.width
            height: root.rowHeight * Math.min(root.visibleRows, Math.max(1, root.rows.length))

            Label {
                anchors.centerIn: parent
                visible: !root.rows.length
                text: root.searching ? (Tmus.lastError ? "Search failed" : "Searching…")
                    : Tmus.tab === "library" ? "Library is loading…"
                    : root.inPlaylist ? (Tmus.playlistLoading ? "Playlist is loading…" : (Tmus.lastError ? "Failed to load playlist" : "Playlist is empty"))
                    : "Queue is empty"
                font.pixelSize: 13
                color: Theme.subtext
            }

            ListView {
                id: list

                readonly property var tracks: root.rows
                property string trackedKey: root.viewKey()
                property bool restoring: false
                property bool hadUserScroll: false
                property int pendingIndex: -1
                property real pendingOffset: -1
                property int settledCount: 0

                // Точное смещение от начала списка, независимое от originY ListView
                function currentScrollOffset() {
                    const cy = contentY;
                    const oy = originY;
                    if (count <= 0)
                        return 0;
                    const idx = indexAt(1, cy + 1);
                    if (idx >= 0) {
                        const item = itemAtIndex(idx);
                        if (item)
                            return Math.max(0, idx * root.rowHeight + (cy - item.y));
                    }
                    return Math.max(0, cy - oy);
                }

                readonly property real scrollOffset: {
                    void contentY;
                    void originY;
                    void count;
                    return currentScrollOffset();
                }

                function isUserScrolling() {
                    return moving || dragging || flicking || vbar.pressed || userScrollWindow.running;
                }

                function noteUserScroll() {
                    if (!root.active || !visible || restoring)
                        return;
                    pendingIndex = -1;
                    pendingOffset = -1;
                    hadUserScroll = true;
                    userScrollWindow.restart();
                }

                function saveCurrentScroll() {
                    if (!root.active || !visible || restoring)
                        return;
                    if (root.rows !== tracks || root.viewKey() !== trackedKey || count !== settledCount)
                        return;
                    const key = trackedKey;
                    if (!key)
                        return;
                    root.scrollMemory[key] = currentScrollOffset();
                    if (key === "queue") {
                        root.queueScrollManual = true;
                        root.queueManualTrackKey = root.playingTrackKey;
                    }
                }

                function recordScroll() {
                    if (isUserScrolling())
                        saveCurrentScroll();
                    maybeLoadMorePlaylist(false);
                }

                function maybeLoadMorePlaylist(force) {
                    if (!root.active || !visible || !root.inPlaylist || !Tmus.playlistNext)
                        return;
                    if (restoring || count <= 0 || height <= 0 || Tmus.playlistLoading)
                        return;
                    const totalHeight = count * root.rowHeight;
                    const bottom = currentScrollOffset() + height;
                    // Не полагаемся только на edge-сигнал atYEnd (у ListView дрейфует originY,
                    // а короткая страница или повторная прокрутка у края не меняют atYEnd).
                    const nearEnd = force
                        || atYEnd
                        || totalHeight <= height
                        || bottom >= totalHeight - root.rowHeight * 3;
                    if (nearEnd)
                        Tmus.loadPlaylist(true);
                }

                function flushUserScroll() {
                    if (!hadUserScroll)
                        return;
                    saveCurrentScroll();
                    if (!moving && !vbar.pressed && !userScrollWindow.running)
                        hadUserScroll = false;
                }

                function scheduleRestore() {
                    if (!root.active)
                        return;
                    trackedKey = root.viewKey();
                    hadUserScroll = false;
                    userScrollWindow.stop();
                    if (root.searching) {
                        pendingIndex = -1;
                        pendingOffset = 0;
                    } else if (root.shouldCenterPlaying()) {
                        pendingIndex = Tmus.queueIndex;
                        pendingOffset = -1;
                        root.cursor = Tmus.queueIndex;
                    } else {
                        pendingIndex = -1;
                        const key = trackedKey;
                        pendingOffset = key && root.scrollMemory[key] !== undefined ? root.scrollMemory[key] : 0;
                    }
                    applyPending();
                    Qt.callLater(applyPending);
                }

                function applyPending() {
                    if (!root.active || !visible || height <= 0 || count <= 0 || count !== tracks.length)
                        return;
                    if (pendingIndex < 0 && pendingOffset < 0)
                        return;
                    restoring = true;
                    try {
                        if (pendingIndex >= 0) {
                            if (pendingIndex >= count)
                                return;
                            positionViewAtIndex(pendingIndex, ListView.Center);
                            pendingIndex = -1;
                        } else if (pendingOffset >= 0) {
                            const maxOffset = Math.max(0, count * root.rowHeight - height);
                            const clamped = Math.max(0, Math.min(pendingOffset, maxOffset));
                            const topIdx = Math.min(count - 1, Math.floor(clamped / root.rowHeight));
                            const remainder = clamped - topIdx * root.rowHeight;
                            positionViewAtIndex(topIdx, ListView.Beginning);
                            if (remainder > 0.5)
                                contentY = contentY + remainder;
                            pendingOffset = -1;
                        }
                        settledCount = count;
                    } finally {
                        restoring = false;
                    }
                    maybeLoadMorePlaylist(false);
                }

                anchors.fill: parent
                visible: tracks.length > 0
                // Avoid converting the whole queue to QVariantList. Equal-sized replacements still need a restore.
                model: root.active || root.visible ? tracks.length : 0
                clip: true
                currentIndex: root.cursor
                highlightFollowsCurrentItem: false
                boundsBehavior: Flickable.StopAtBounds
                onTracksChanged: if (root.active) scheduleRestore()
                onCountChanged: if (root.active) applyPending()
                onHeightChanged: if (root.active) applyPending()
                onVisibleChanged: if (visible && root.active) applyPending()
                onContentYChanged: recordScroll()
                onMovementStarted: noteUserScroll()
                onMovementEnded: {
                    flushUserScroll();
                    maybeLoadMorePlaylist(false);
                }
                // Ленивая догрузка состава: последняя страница плейлиста
                onAtYEndChanged: if (atYEnd) maybeLoadMorePlaylist(true)

                Timer {
                    id: userScrollWindow
                    interval: 400
                    onTriggered: list.flushUserScroll()
                }

                WheelHandler {
                    target: null
                    onWheel: event => {
                        list.noteUserScroll();
                        if (event.angleDelta.y < 0)
                            list.maybeLoadMorePlaylist(list.atYEnd);
                        event.accepted = false;
                    }
                }

                HoverHandler {
                    id: listHover
                }

                // Тонкий перетаскиваемый скроллбар у правого края, как в QueueView / SettingsWindow
                QQC.ScrollBar.vertical: QQC.ScrollBar {
                    id: vbar

                    readonly property bool near: listHover.hovered && listHover.point.position.x > list.width - 56

                    parent: list.parent
                    z: 2
                    x: list.x + list.width - width + 4
                    y: list.y + 4
                    height: list.height - 8
                    width: 8
                    padding: 0
                    minimumSize: 0.08
                    policy: list.contentHeight > list.height ? QQC.ScrollBar.AlwaysOn : QQC.ScrollBar.AlwaysOff
                    opacity: near || hovered || pressed || list.moving ? 1 : 0
                    Behavior on opacity {
                        NumberAnimation { duration: 150 }
                    }
                    onPressedChanged: {
                        if (pressed)
                            list.noteUserScroll();
                        else
                            list.flushUserScroll();
                    }
                    onPositionChanged: {
                        if (pressed) {
                            list.noteUserScroll();
                            list.maybeLoadMorePlaylist(false);
                        }
                    }
                    background: null
                    contentItem: Rectangle {
                        implicitWidth: 4
                        radius: width / 2
                        x: (vbar.width - width) / 2
                        width: vbar.hovered || vbar.pressed ? 6 : 4
                        color: vbar.pressed ? Theme.accent : Qt.alpha(Theme.subtext, vbar.hovered ? 0.7 : 0.4)
                        Behavior on width {
                            NumberAnimation { duration: 120 }
                        }
                    }
                }

                delegate: Item {
                    id: row

                    required property int index

                    readonly property var entry: list.tracks[index] ?? ({})
                    readonly property var track: root.trackOf(entry)
                    readonly property string artUrl: track.art_url ?? track.art ?? ""
                    readonly property bool playing: !root.searching && Tmus.tab === "queue" && index === Tmus.queueIndex
                    readonly property bool selected: index === root.cursor

                    width: list.width
                    height: root.rowHeight

                    Component.onCompleted: if (artUrl) Art.fetch(artUrl)
                    onArtUrlChanged: if (artUrl) Art.fetch(artUrl)

                    Rectangle {
                        anchors.fill: parent
                        radius: 10
                        color: row.playing
                            ? Qt.alpha(Theme.accent, rowMouse.pressed ? 0.24 : (row.selected ? 0.20 : 0.14))
                            : Qt.alpha(Theme.text, rowMouse.pressed ? 0.12 : 0.07)
                        opacity: row.playing || row.selected || rowMouse.pressed ? 1 : 0
                        Behavior on opacity { NumberAnimation { duration: Theme.anim } }
                    }

                    MouseArea {
                        id: rowMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onPositionChanged: mouse => root.hoverRow(rowMouse, mouse.x, mouse.y, index)
                        onClicked: {
                            root.cursor = index;
                            root.play(index);
                        }
                    }

                    Label {
                        id: number
                        x: 6
                        width: root.numberWidth
                        anchors.verticalCenter: parent.verticalCenter
                        horizontalAlignment: Text.AlignRight
                        visible: !row.playing && !row.selected
                        text: index + 1
                        font.pixelSize: 12
                        color: Theme.subtext
                    }

                    Icon {
                        anchors.centerIn: number
                        visible: row.playing || row.selected
                        text: row.playing ? "graphic_eq" : "play_arrow"
                        font.pixelSize: 18
                        color: Theme.accent
                    }

                    ClippingRectangle {
                        id: art
                        anchors.left: number.right
                        anchors.leftMargin: 8
                        anchors.verticalCenter: parent.verticalCenter
                        width: 36
                        height: 36
                        radius: 6
                        color: Theme.surface

                        Image {
                            anchors.fill: parent
                            source: Art.local(row.artUrl)
                            sourceSize.width: 96
                            sourceSize.height: 96
                            fillMode: Image.PreserveAspectCrop
                            opacity: status === Image.Ready ? 1 : 0
                            Behavior on opacity { NumberAnimation { duration: Theme.anim } }
                        }
                    }

                    Column {
                        anchors.left: art.right
                        anchors.leftMargin: 12
                        anchors.right: heart.visible ? heart.left : parent.right
                        anchors.rightMargin: heart.visible ? 4 : 14
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: 1

                        Label {
                            width: parent.width
                            text: row.track.title ?? row.entry.title ?? ""
                            font.pixelSize: 14
                            color: row.playing ? Theme.accent : Theme.text
                            elide: Text.ElideRight
                        }

                        Row {
                            width: parent.width
                            spacing: 6

                            Rectangle {
                                id: provBadge
                                readonly property string provId: root.providerIdOf(row.entry)
                                readonly property string tag: root.providerTag(row.entry)
                                readonly property color badgeColor: root.providerColor(provId)

                                visible: tag.length > 0
                                anchors.verticalCenter: parent.verticalCenter
                                width: badgeLabel.implicitWidth + 8
                                height: 15
                                radius: 4
                                color: Qt.alpha(badgeColor, provId === "local" ? 0.12 : 0.18)

                                Label {
                                    id: badgeLabel
                                    anchors.centerIn: parent
                                    text: provBadge.tag
                                    font.pixelSize: 9
                                    font.weight: Font.DemiBold
                                    color: provBadge.badgeColor
                                }
                            }

                            Label {
                                anchors.verticalCenter: parent.verticalCenter
                                width: Math.max(0, parent.width - (provBadge.visible ? provBadge.width + parent.spacing : 0))
                                text: root.subtitleText(row.entry)
                                font.pixelSize: 12
                                color: Theme.subtext
                                elide: Text.ElideRight
                            }
                        }
                    }

                    // Оценка: heart — like, heart_broken — dislike, снова — none
                    Item {
                        id: heart
                        z: 2
                        width: 32
                        height: 32
                        anchors.right: parent.right
                        anchors.rightMargin: 4
                        anchors.verticalCenter: parent.verticalCenter
                        visible: root.rateable

                        readonly property string rating: Tmus.ratingOf(row.track.id)
                        readonly property bool shown: root.rateable && (rating !== "none" || row.selected)

                        Icon {
                            anchors.centerIn: parent
                            text: heart.rating === "disliked" ? "heart_broken" : "favorite"
                            font.pixelSize: 18
                            fill: heart.rating === "liked" ? 1 : 0
                            color: heart.rating === "liked" ? Theme.accent : Theme.subtext
                            opacity: heart.shown ? 1 : 0
                            Behavior on opacity { NumberAnimation { duration: Theme.anim } }
                        }

                        MouseArea {
                            id: heartMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onPositionChanged: mouse => root.hoverRow(heartMouse, mouse.x, mouse.y, index)
                            onClicked: {
                                root.cursor = index;
                                Tmus.cycleRate(row.track.id);
                            }
                        }
                    }
                }
            }
        }

        Label {
            width: parent.width
            visible: !root.compact || root.activeFocus
            horizontalAlignment: Text.AlignHCenter
            text: root.inPlaylist && Tmus.playlistLoadingMore
                ? "Loading next tracks…"
                : "↑↓/JK select · Enter play · / search · C source · L/D rate · Tab switch · Esc back"
            font.pixelSize: 11
            color: Qt.alpha(Theme.subtext, 0.75)
        }
    }

    // Короткий приоритет клавиатуры после j/k/стрелок, чтобы лёгкий сдвиг мыши при скролле не уводил курсор
    Timer {
        id: keyboardLock
        interval: 200
    }

    // Поиск: пауза после ввода, затем один запрос в tmus
    Timer {
        id: searchDebounce
        interval: 400
        onTriggered: root.refresh()
    }
}
