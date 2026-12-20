pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io

// Живое состояние музыкального демона tmus. Источник — его NDJSON-стрим
// `tmus events` (state_changed / position / track_changed / queue_changed),
// поэтому без поллинга: каждое событие обновляет свойства.
// Списки (очередь, библиотека, поиск) — одноразовые `tmus … --json`.
Singleton {
    id: root

    // --- состояние трека (MPRIS-эквивалент, но напрямую из демона) ---
    property var track: null
    property real position: 0
    property real duration: 0
    property bool playing: false
    property int queueIndex: -1
    property int queueLen: 0
    property real volume: 0
    property string loopMode: "none"
    property bool shuffle: false
    property string lastError: ""
    // Абсолютный путь: после перезагрузки оболочку стартует Hyprland, в его PATH
    // нет ~/.cargo/bin, и `tmus` из Process не находился вовсе
    readonly property string bin: Quickshell.env("TMUS_BIN") || ((Quickshell.env("HOME") || "") + "/.cargo/bin/tmus")
    // Вкладка списка в шторке: "queue" | "library" | "tracks"
    property string tab: "queue"
    // Фильтр провайдера каталога: "" (все, YTM первым) | "ytmusic" | "soundcloud"
    property string source: ""
    readonly property string sourceLabel: source === "ytmusic" ? "YTM" : source === "soundcloud" ? "SC" : "ALL"
    property bool streaming: false

    // --- данные для панели ---
    property var queue: []
    property var library: []
    property var results: []
    property string resultsKind: "tracks"
    property string query: ""
    property int ratingsVersion: 0
    property int libraryVersion: 0

    readonly property string title: track && track.title ? track.title : ""
    readonly property string artists: track && track.artists ? track.artists.join(", ") : ""
    readonly property string album: track && track.album ? track.album : ""
    readonly property string artUrl: track && track.art_url ? track.art_url : ""
    readonly property string trackId: track && track.id ? (track.id.provider + ":" + track.id.id) : ""
    readonly property string trackProvider: track && track.id && track.id.provider ? track.id.provider : ""
    readonly property string trackProviderTag: trackProvider === "ytmusic" ? "YTM" : trackProvider === "soundcloud" ? "SC" : ""

    function isTmusPlayer(p) {
        return !!p && (p.desktopEntry === "tmus"
            || p.identity === "tmus"
            || p.dbusName === "org.mpris.MediaPlayer2.tmus");
    }

    function send(args) { Quickshell.execDetached([root.bin].concat(args)); }
    function trackLabel(t) { return t ? (t.artists && t.artists.length ? t.artists.join(", ") : "") + (t.title ? (t.artists && t.artists.length ? " — " : "") + t.title : "") : ""; }
    function secs(d) { return d ? (d.secs || 0) + (d.nanos || 0) / 1000000000 : 0; }

    function applyState(s) {
        if (!s)
            return;
        root.track = s.track ?? null;
        root.position = root.secs(s.position);
        root.duration = root.secs(s.duration) || root.secs(s.track ? s.track.duration : null);
        root.playing = s.status === "playing";
        if (s.queue_index !== undefined && s.queue_index !== null) root.queueIndex = s.queue_index;
        else if (!s.track) root.queueIndex = -1;
        if (s.queue_len !== undefined && s.queue_len !== null) root.queueLen = s.queue_len;
        if (s.volume !== undefined && s.volume !== null) root.volume = s.volume;
        if (s.loop_mode) root.loopMode = s.loop_mode;
        if (s.shuffle !== undefined && s.shuffle !== null) root.shuffle = !!s.shuffle;
        root.lastError = s.last_error || "";
    }

    function applyEvent(line) {
        let e = null;
        try { e = JSON.parse(line); } catch (err) { return; }
        if (!e || !e.event)
            return;
        if (e.event === "state_changed") {
            root.streaming = true;
            root.applyState(e.state);
        } else if (e.event === "position") {
            root.position = root.secs(e.position);
            if (e.duration) root.duration = root.secs(e.duration);
        } else if (e.event === "track_changed") {
            root.track = e.track ?? null;
            if (e.queue_index !== undefined && e.queue_index !== null) root.queueIndex = e.queue_index;
            else if (!e.track) root.queueIndex = -1;
        } else if (e.event === "queue_changed") {
            if (e.len !== undefined && e.len !== null) root.queueLen = e.len;
            if (e.index !== undefined && e.index !== null) root.queueIndex = e.index;
            else if (e.len === 0) root.queueIndex = -1;
        } else if (e.event === "rating_changed") {
            const k = root.keyOf(e.track);
            if (k) {
                const map = Object.assign({}, root.ratings);
                if (!e.rating || e.rating === "none")
                    delete map[k];
                else
                    map[k] = e.rating;
                root.ratings = map;
            }
            root.ratingsVersion++;
        } else if (e.event === "playlists_changed") {
            root.libraryVersion++;
        }
    }

    // --- стрим событий (автоперезапуск, если демон перезапустился) ---
    Process {
        id: events
        command: [root.bin, "events"]
        running: true
        stdout: SplitParser { onRead: line => root.applyEvent(line) }
        onExited: restart.restart()
    }
    Timer { id: restart; interval: 2000; repeat: false; onTriggered: events.running = true }

    // --- одноразовые запросы ---
    // Один запрос за раз, как у поиска: перезапуск процесса на лету отдавал
    // обрезанный JSON (library идёт ~4 с). Повторная просьба ждёт завершения.
    property bool queuePending: false
    property bool libraryPending: false
    property bool sourcePending: false
    function refreshSource() {
        if (sourceProc.running) { root.sourcePending = true; return; }
        sourceProc.command = [root.bin, "source", "--json"];
        sourceProc.running = true;
    }
    function setSource(next) {
        const normalized = (next === "ytmusic" || next === "soundcloud") ? next : "";
        if (root.source === normalized)
            return;
        root.source = normalized;
        root.send(["source", normalized || "all"]);
    }
    // ALL -> YTM -> SC -> ALL (порядок как в tmus-tui `c`, YTM первым)
    function cycleSource() {
        const next = root.source === "" ? "ytmusic"
            : root.source === "ytmusic" ? "soundcloud"
            : "";
        root.setSource(next);
    }
    function refreshQueue() {
        if (queueProc.running) { root.queuePending = true; return; }
        queueProc.command = [root.bin, "queue", "--json"];
        queueProc.running = true;
    }
    function refreshLibrary() {
        if (libraryProc.running) { root.libraryPending = true; return; }
        libraryProc.command = [root.bin, "library", "--provider", root.source || "all", "--json"];
        libraryProc.running = true;
    }
    // Один запрос за раз: поиск в tmus идёт секундами, а перезапуск процесса на
    // лету отдавал обрезанный JSON. Новая строка запроса ждёт завершения текущей.
    property var pendingSearch: null
    function search(text, kind) {
        const trimmed = (text || "").trim();
        root.query = trimmed;
        root.resultsKind = kind || root.resultsKind || "tracks";
        if (!trimmed.length) {
            root.pendingSearch = null;
            root.results = [];
            return;
        }
        const args = [root.bin, "search", "--json", "--kind", root.resultsKind, "--provider", root.source || "all", trimmed];
        if (searchProc.running) {
            root.pendingSearch = args;
            return;
        }
        searchProc.command = args;
        searchProc.running = true;
    }

    function sameTrackList(a, b) {
        if (!a || !b || a.length !== b.length)
            return false;
        for (let i = 0; i < a.length; ++i) {
            const ta = a[i]?.track || a[i];
            const tb = b[i]?.track || b[i];
            if (root.keyOf(ta?.id) !== root.keyOf(tb?.id))
                return false;
            if ((ta?.title ?? "") !== (tb?.title ?? ""))
                return false;
        }
        return true;
    }

    Process {
        id: sourceProc
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const v = JSON.parse(text);
                    const p = v && typeof v.provider === "string" ? v.provider : "";
                    root.source = (p === "ytmusic" || p === "soundcloud") ? p : "";
                } catch (e) {}
            }
        }
        onExited: if (root.sourcePending) { root.sourcePending = false; root.refreshSource(); }
    }

    Process {
        id: queueProc
        command: [root.bin, "queue", "--json"]
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const v = JSON.parse(text);
                    const nextTracks = v.tracks || [];
                    if (!root.sameTrackList(root.queue, nextTracks))
                        root.queue = nextTracks;
                    if (v.index !== undefined && v.index !== null) root.queueIndex = v.index;
                } catch (e) { root.lastError = "queue: " + e; }
            }
        }
        onExited: if (root.queuePending) { root.queuePending = false; root.refreshQueue(); }
    }

    Process {
        id: libraryProc
        command: [root.bin, "library", "--json"]
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const nextLib = JSON.parse(text) || [];
                    if (!root.sameTrackList(root.library, nextLib))
                        root.library = nextLib;
                    root.lastError = "";
                } catch (e) { root.lastError = "library: " + e; }
            }
        }
        onExited: if (root.libraryPending) { root.libraryPending = false; root.refreshLibrary(); }
    }

    Process {
        id: searchProc
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const v = JSON.parse(text);
                    root.results = Array.isArray(v) ? v : [];
                    root.lastError = "";
                } catch (e) {
                    // Обрезанный/пустой ответ не должен стирать предыдущие результаты
                    root.lastError = "search: " + e;
                }
            }
        }
        onExited: {
            if (root.pendingSearch) {
                const args = root.pendingSearch;
                root.pendingSearch = null;
                searchProc.command = args;
                searchProc.running = true;
            }
        }
    }
    // --- оценки и состав плейлистов ---
    property var ratings: ({})           // "prov:id" -> liked | disliked
    property bool ratingsPending: false
    property string playlistId: ""
    property string playlistTitle: ""
    property var playlistTracks: []
    property bool playlistNext: true
    property int playlistEmptyPages: 0
    readonly property bool playlistLoading: tracksProc.running
    readonly property bool playlistLoadingMore: tracksProc.running && tracksProc.more
    // "" | "reset" | "more": "reset" приоритетнее "more", чтобы смена плейлиста не терялась
    property string tracksPending: ""

    function keyOf(id) {
        if (!id)
            return "";
        if (typeof id === "string")
            return id;
        return id.provider + ":" + id.id;
    }
    function ratingOf(id) {
        return root.ratings[root.keyOf(id)] || "none";
    }
    function refreshRatings() {
        if (ratingsProc.running) { root.ratingsPending = true; return; }
        ratingsProc.command = [root.bin, "ratings", "--json"];
        ratingsProc.running = true;
    }
    function rate(id, kind) {
        const k = root.keyOf(id);
        if (!k)
            return;
        // CLI принимает like|dislike|none, а wire-протокол и UI хранят liked|disliked|none
        const stored = (kind === "like" || kind === "liked") ? "liked"
            : (kind === "dislike" || kind === "disliked") ? "disliked"
            : "none";
        const cliKind = stored === "liked" ? "like"
            : stored === "disliked" ? "dislike"
            : "none";
        root.send(["rate", k, cliKind]);
        // Оптимистично: событие rating_changed придёт следом, но интерфейс не ждёт
        const map = Object.assign({}, root.ratings);
        if (stored === "none")
            delete map[k];
        else
            map[k] = stored;
        root.ratings = map;
    }
    function toggleLike(id) {
        root.rate(id, root.ratingOf(id) === "liked" ? "none" : "like");
    }
    function toggleDislike(id) {
        root.rate(id, root.ratingOf(id) === "disliked" ? "none" : "dislike");
    }
    // like -> dislike -> none
    function cycleRate(id) {
        const cur = root.ratingOf(id);
        root.rate(id, cur === "liked" ? "dislike" : cur === "disliked" ? "none" : "like");
    }
    function openPlaylist(entry) {
        const nextId = root.keyOf(entry?.id);
        const same = nextId && nextId === root.playlistId && root.playlistTracks.length > 0;
        root.playlistId = nextId;
        root.playlistTitle = entry?.title || root.playlistTitle;
        if (same) {
            root.tab = "tracks";
            return;
        }
        root.playlistTracks = [];
        root.playlistNext = true;
        root.playlistEmptyPages = 0;
        root.tab = "tracks";
        root.loadPlaylist(false);
    }
    function loadPlaylist(more) {
        if (!root.playlistId)
            return;
        if (tracksProc.running) {
            if (!more || root.tracksPending !== "reset")
                root.tracksPending = more ? "more" : "reset";
            return;
        }
        if (more && !root.playlistNext)
            return;
        tracksProc.more = more;
        tracksProc.targetPlaylistId = root.playlistId;
        tracksProc.command = more
            ? [root.bin, "library-tracks-more", root.playlistId, "--json"]
            : [root.bin, "library-tracks", root.playlistId, "--json"];
        tracksProc.running = true;
    }

    Process {
        id: ratingsProc
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const pairs = JSON.parse(text) || [];
                    const map = {};
                    for (const pair of pairs)
                        map[root.keyOf(pair[0])] = pair[1];
                    root.ratings = map;
                } catch (e) { root.lastError = "ratings: " + e; }
            }
        }
        onExited: if (root.ratingsPending) { root.ratingsPending = false; root.refreshRatings(); }
    }

    Process {
        id: tracksProc
        property bool more: false
        property string targetPlaylistId: ""
        stdout: StdioCollector {
            onStreamFinished: {
                if (tracksProc.targetPlaylistId !== root.playlistId)
                    return;
                try {
                    const v = JSON.parse(text);
                    if (tracksProc.more) {
                        const list = Array.isArray(v.tracks) ? v.tracks : [];
                        if (list.length > 0) {
                            root.playlistTracks = root.playlistTracks.concat(list);
                            root.playlistEmptyPages = 0;
                            root.playlistNext = !!v.next;
                        } else if (v.next && root.playlistEmptyPages < 2) {
                            // Пустая нетерминальная страница с живым курсором: сразу запрашиваем следующую
                            root.playlistEmptyPages++;
                            root.playlistNext = true;
                            if (root.tracksPending !== "reset")
                                root.tracksPending = "more";
                        } else {
                            root.playlistEmptyPages = 0;
                            root.playlistNext = false;
                        }
                    } else {
                        root.playlistTracks = Array.isArray(v) ? v : (v.tracks || []);
                        root.playlistEmptyPages = 0;
                        root.playlistNext = Array.isArray(v) ? true : !!v.next;
                    }
                    root.lastError = "";
                } catch (e) { root.lastError = "tracks: " + e; }
            }
        }
        onExited: {
            if (root.tracksPending.length > 0) {
                const pending = root.tracksPending;
                root.tracksPending = "";
                root.loadPlaylist(pending === "more");
            }
        }
    }
}
