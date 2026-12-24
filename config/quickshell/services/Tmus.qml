pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io

// Живое состояние музыкального демона tmus. Источник — его NDJSON-стрим
// `tmus events` (state_changed / position / track_changed / queue_changed),
// поэтому без поллинга: каждое событие обновляет свойства.
// Списки (очередь, библиотека, поиск, артисты, релизы, рекомендации, лента) — одноразовые `tmus … --json`.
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
    // Вкладка списка в шторке: "foryou" | "queue" | "library" | "tracks"
    property string tab: "queue"
    // Фильтр провайдера каталога: "" (все, YTM первым) | "ytmusic" | "soundcloud"
    property string source: ""
    readonly property string sourceLabel: source === "ytmusic" ? "YTM" : source === "soundcloud" ? "SC" : "ALL"
    property bool streaming: false

    // --- данные для панели ---
    property var queue: []
    property var library: []
    property var results: []
    property var searchArtists: []
    property var searchTracks: []
    property var searchAlbums: []
    property var searchPlaylists: []
    property string resultsKind: "all"
    property string query: ""
    property string lastSearchSource: ""
    property int queueVersion: 0
    property int ratingsVersion: 0
    property int libraryVersion: 0

    // Автодополнение поиска (tmus suggest)
    property var suggestQueries: []
    property var suggestItems: []

    // Раздельные флаги загрузки и ошибок по поверхностям
    property bool searchLoading: false
    property string searchError: ""
    property bool libraryLoading: false
    property string libraryError: ""
    property string playlistError: ""

    // --- For You: локальный Taste Engine (tmus recommend) + лента YTM/SC Home ---
    property var recommendFeed: null
    property bool recommendLoading: false
    property string recommendError: ""
    property string recommendSource: ""

    property var homeShelves: []
    property string homeNext: ""
    property bool homeLoading: false
    property bool homeMoreLoading: false
    property string homeError: ""
    property string homeSource: ""

    // --- профиль артиста + SC Reposts/Likes ---
    property var artistProfile: null
    property string artistKey: ""
    property bool artistLoading: false
    property bool artistMoreLoading: false
    property string artistError: ""
    property bool artistResolving: false
    property var artistCache: ({}) // key -> { profile, ts }

    property var artistFeedTracks: []
    property string artistFeedKey: ""
    property string artistFeedKind: "reposts"
    property bool artistFeedLoading: false
    property string artistFeedError: ""
    property var artistFeedCache: ({}) // "key:kind" -> { tracks, ts }

    // --- детали релиза (альбом / EP / сингл / плейлист из профиля артиста) ---
    property var releaseMeta: null
    property var releaseTracks: []
    property string releaseId: ""
    property bool releaseNext: false
    property bool releaseLoading: false
    property bool releaseMoreLoading: false
    property string releaseError: ""

    // --- пользовательские плейлисты (Add-to-Playlist CRUD) ---
    property var userPlaylists: []
    property bool userPlaylistsLoading: false

    // --- кросс-провайдерный поиск альтернативы (tmus find-alt) ---
    property var altTracks: []
    property bool altLoading: false

    // --- история недавних поисков и артистов (FileView ~/.local/state/quickshell/tmus-history.json) ---
    property var recentSearches: []
    property var recentArtists: []

    // --- сохранённое состояние UI (переживает скрытие и выгрузку LazyLoader шторки) ---
    property string savedSearchText: ""
    property var savedViewStack: []
    property string savedSearchZone: "tracks"
    property int savedRootCursor: 0
    property real savedRootScroll: 0

    signal openArtistRequested(string provider, string artistId, string name)
    signal artistOpened(string artistKey)
    signal toastRequested(string text, string icon)
    signal altFound(var track, var matches)

    readonly property string title: track && track.title ? track.title : ""
    readonly property string artists: track && track.artists ? track.artists.join(", ") : ""
    readonly property string album: track && track.album ? track.album : ""
    readonly property string artUrl: track && track.art_url ? track.art_url : ""
    readonly property string trackId: root.keyOf(track)
    readonly property string trackProvider: root.providerOf(track)
    readonly property string trackProviderTag: trackProvider === "ytmusic" ? "YTM" : trackProvider === "soundcloud" ? "SC" : ""
    readonly property string pageUrl: {
        void queue;
        void queueIndex;
        if (track && typeof track.page_url === "string" && track.page_url.length > 0)
            return track.page_url;
        if (queueIndex >= 0 && queue && queueIndex < queue.length) {
            const qt = queue[queueIndex]?.track || queue[queueIndex];
            if (qt && root.keyOf(qt) === trackId && typeof qt.page_url === "string" && qt.page_url.length > 0)
                return qt.page_url;
        }
        return track ? root.shareUrlFor(track, "track") : "";
    }

    function isTmusPlayer(p) {
        return !!p && (p.desktopEntry === "tmus"
            || p.identity === "tmus"
            || p.dbusName === "org.mpris.MediaPlayer2.tmus");
    }

    function toast(text, icon) {
        if (!text)
            return;
        root.toastRequested(String(text), icon || "info");
    }

    function send(args) { Quickshell.execDetached([root.bin].concat(args)); }
    function trackLabel(t) { return t ? (t.artists && t.artists.length ? t.artists.join(", ") : "") + (t.title ? (t.artists && t.artists.length ? " — " : "") + t.title : "") : ""; }
    function secs(d) { return d ? (d.secs || 0) + (d.nanos || 0) / 1000000000 : 0; }

    function keyOf(id) {
        if (!id)
            return "";
        if (typeof id === "string")
            return id.trim();
        if (id.track)
            return root.keyOf(id.track);
        if (id.id && typeof id.id === "object")
            return root.keyOf(id.id);
        if (typeof id.provider === "string" && id.provider.length > 0
                && id.id !== undefined && id.id !== null && String(id.id).length > 0)
            return id.provider + ":" + String(id.id);
        return "";
    }

    function providerOf(id) {
        if (!id)
            return "";
        if (typeof id === "string") {
            const idx = id.indexOf(":");
            return idx > 0 ? id.slice(0, idx) : "";
        }
        if (id.track)
            return root.providerOf(id.track);
        if (id.id && typeof id.id === "object")
            return root.providerOf(id.id);
        return typeof id.provider === "string" ? id.provider : "";
    }

    function rawIdOf(id) {
        if (!id)
            return "";
        if (typeof id === "string") {
            const idx = id.indexOf(":");
            return idx >= 0 ? id.slice(idx + 1) : id;
        }
        if (id.track)
            return root.rawIdOf(id.track);
        if (id.id && typeof id.id === "object")
            return root.rawIdOf(id.id);
        return id.id !== undefined && id.id !== null ? String(id.id) : "";
    }

    function shareUrlFor(item, fallbackKind) {
        if (!item)
            return "";
        const obj = item.track || item;
        if (typeof obj === "object") {
            if (typeof obj.page_url === "string" && obj.page_url.trim().length > 0)
                return obj.page_url.trim();
            if (typeof obj.permalink_url === "string" && obj.permalink_url.trim().length > 0)
                return obj.permalink_url.trim();
        }
        const k = root.keyOf(obj);
        if (k && k === root.trackId) {
            if (root.track && typeof root.track.page_url === "string" && root.track.page_url.trim().length > 0)
                return root.track.page_url.trim();
            if (root.queueIndex >= 0 && root.queue && root.queueIndex < root.queue.length) {
                const qt = root.queue[root.queueIndex]?.track || root.queue[root.queueIndex];
                if (qt && typeof qt.page_url === "string" && qt.page_url.trim().length > 0)
                    return qt.page_url.trim();
            }
        }
        if (k && k === root.artistKey && root.artistProfile && typeof root.artistProfile.page_url === "string" && root.artistProfile.page_url.trim().length > 0)
            return root.artistProfile.page_url.trim();

        const prov = root.providerOf(obj);
        const rid = root.rawIdOf(obj);
        const kind = (fallbackKind || (typeof obj === "object" ? obj.kind : "") || "").toLowerCase();

        if (prov === "ytmusic" && rid) {
            if (kind === "artist" || rid.startsWith("UC"))
                return "https://music.youtube.com/channel/" + rid;
            if (kind === "release" || kind === "album" || kind === "playlist"
                    || rid.startsWith("MPREb_") || rid.startsWith("OLAK5uy_")
                    || rid.startsWith("PL") || rid.startsWith("VL") || rid.startsWith("RDCLAK")) {
                if (rid.startsWith("MPREb_"))
                    return "https://music.youtube.com/browse/" + rid;
                return "https://music.youtube.com/playlist?list=" + rid.replace(/^VL/, "");
            }
            return "https://music.youtube.com/watch?v=" + rid;
        }
        if (prov === "soundcloud") {
            const q = (typeof obj === "object" ? (obj.name || root.trackLabel(obj) || obj.title) : "") || "";
            if (q.trim().length > 0)
                return "https://soundcloud.com/search?q=" + encodeURIComponent(q.trim());
        }
        return "";
    }

    function copyToClipboard(text, label) {
        if (!text)
            return;
        Quickshell.execDetached(["wl-copy", "--", String(text)]);
        root.toast("Copied " + (label || "to clipboard"), "content_copy");
    }

    function copyShareLink(item, fallbackKind) {
        if (!item)
            return false;
        const obj = item.track || item;
        const url = root.shareUrlFor(obj, fallbackKind);
        if (url) {
            const prov = root.providerOf(obj);
            const label = prov === "soundcloud" ? "SoundCloud link"
                : prov === "ytmusic" ? "YTM link" : "link";
            root.copyToClipboard(url, label);
            return true;
        }
        const fallbackText = typeof obj === "object" ? (obj.name || root.trackLabel(obj) || obj.title || "") : String(obj);
        if (fallbackText) {
            root.copyToClipboard(fallbackText, "title");
            return true;
        }
        return false;
    }

    function openExternal(url) {
        const u = (url || "").trim();
        if (!u)
            return;
        Quickshell.execDetached(["xdg-open", u]);
        root.toast("Opened in browser", "open_in_new");
    }

    function stderrMessage(errText, code, fallback) {
        const cleaned = (errText || "").trim();
        if (cleaned.length > 0) {
            const lines = cleaned.split(/\r?\n/).map(l => l.trim()).filter(l => l.length > 0);
            if (lines.length > 0)
                return lines[lines.length - 1];
        }
        return code !== 0 ? (fallback + " (exit " + code + ")") : fallback;
    }

    function artistsKey(list) {
        if (!list)
            return "";
        if (typeof list === "string")
            return list;
        if (list.length === undefined)
            return String(list);
        const out = [];
        for (let i = 0; i < list.length; ++i)
            out.push(String(list[i] ?? ""));
        return out.join("\u001f");
    }

    function sameTrackList(a, b) {
        if (!a || !b || a.length !== b.length)
            return false;
        for (let i = 0; i < a.length; ++i) {
            const ta = a[i]?.track || a[i];
            const tb = b[i]?.track || b[i];
            if (root.keyOf(ta) !== root.keyOf(tb))
                return false;
            if ((ta?.title ?? "") !== (tb?.title ?? ""))
                return false;
            if ((ta?.album ?? "") !== (tb?.album ?? ""))
                return false;
            if ((ta?.art_url ?? "") !== (tb?.art_url ?? ""))
                return false;
            if ((ta?.artist_id ?? "") !== (tb?.artist_id ?? ""))
                return false;
            if ((ta?.page_url ?? "") !== (tb?.page_url ?? ""))
                return false;
            if (Math.round(root.secs(ta?.duration)) !== Math.round(root.secs(tb?.duration)))
                return false;
            if (root.artistsKey(ta?.artists) !== root.artistsKey(tb?.artists))
                return false;
            if ((ta?.track_count ?? -1) !== (tb?.track_count ?? -1))
                return false;
        }
        return true;
    }

    // --- история недавних поисков и артистов (дисковый кэш) ---
    function syncHistoryFromAdapter() {
        const s = [];
        if (historyAdapter.searches) {
            for (let i = 0; i < historyAdapter.searches.length && i < 8; ++i) {
                const v = String(historyAdapter.searches[i] ?? "").trim();
                if (v) s.push(v);
            }
        }
        root.recentSearches = s;
        try {
            const parsed = JSON.parse(historyAdapter.artistsJson || "[]");
            root.recentArtists = Array.isArray(parsed) ? parsed.slice(0, 8) : [];
        } catch (e) {
            root.recentArtists = [];
        }
    }

    function recordSearch(q) {
        const trimmed = (q || "").trim();
        if (trimmed.length < 2)
            return;
        const lower = trimmed.toLowerCase();
        const next = [trimmed];
        for (let i = 0; i < root.recentSearches.length; ++i) {
            if (String(root.recentSearches[i]).toLowerCase() !== lower)
                next.push(root.recentSearches[i]);
            if (next.length >= 8)
                break;
        }
        root.recentSearches = next;
        historyAdapter.searches = next;
    }

    function removeRecentSearch(q) {
        const lower = (q || "").trim().toLowerCase();
        const next = root.recentSearches.filter(x => String(x).toLowerCase() !== lower);
        root.recentSearches = next;
        historyAdapter.searches = next;
    }

    function recordArtist(summary) {
        if (!summary)
            return;
        const prov = root.providerOf(summary);
        const aid = root.rawIdOf(summary);
        const name = summary.name || "";
        if (!prov || !aid || !name)
            return;
        const k = prov + ":" + aid;
        const entry = {
            provider: prov,
            id: aid,
            name: name,
            art_url: summary.art_url || summary.avatar_url || "",
            subtitle: summary.subtitle || "",
            page_url: summary.page_url || ""
        };
        const next = [entry];
        for (let i = 0; i < root.recentArtists.length; ++i) {
            const cur = root.recentArtists[i];
            if ((cur.provider + ":" + cur.id) !== k)
                next.push(cur);
            if (next.length >= 8)
                break;
        }
        root.recentArtists = next;
        historyAdapter.artistsJson = JSON.stringify(next);
    }

    FileView {
        id: historyFile
        path: Quickshell.statePath("tmus-history.json")
        blockLoading: true
        onLoaded: root.syncHistoryFromAdapter()
        onAdapterUpdated: writeAdapter()
        onLoadFailed: err => {
            if (err === FileViewError.FileNotFound)
                writeAdapter();
        }

        JsonAdapter {
            id: historyAdapter
            property list<string> searches: []
            property string artistsJson: "[]"
        }
    }

    Component.onCompleted: syncHistoryFromAdapter()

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
        if (e.event === "state_changed" || e.event === "snapshot") {
            const wasStreaming = root.streaming;
            root.streaming = true;
            root.applyState(e.state || e);
            if (!wasStreaming) {
                root.refreshSource();
                root.refreshQueue();
                root.refreshRatings();
            }
        } else if (e.event === "position") {
            root.position = root.secs(e.position);
            if (e.duration) root.duration = root.secs(e.duration);
        } else if (e.event === "track_changed") {
            root.track = e.track ?? null;
            root.position = 0;
            root.duration = root.secs(e.track ? e.track.duration : null);
            if (e.queue_index !== undefined && e.queue_index !== null) root.queueIndex = e.queue_index;
            else if (!e.track) root.queueIndex = -1;
        } else if (e.event === "queue_changed") {
            if (e.len !== undefined && e.len !== null) root.queueLen = e.len;
            if (e.index !== undefined && e.index !== null) root.queueIndex = e.index;
            else if (e.len === 0) root.queueIndex = -1;
            root.queueVersion++;
        } else if (e.event === "rating_changed") {
            const k = root.keyOf(e.track);
            if (k) {
                delete root.recentRatings[k];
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
        onExited: {
            root.streaming = false;
            restart.restart();
        }
    }
    Timer { id: restart; interval: 2000; repeat: false; onTriggered: events.running = true }

    // --- источник каталога (поколение + сериализация setSource) ---
    property int sourceGen: 0
    property bool sourcePending: false
    property string pendingSetSource: ""
    property bool hasPendingSetSource: false

    function refreshSource() {
        if (sourceProc.running) { root.sourcePending = true; return; }
        sourceProc.gen = root.sourceGen;
        sourceProc.command = [root.bin, "source", "--json"];
        sourceProc.running = true;
    }

    function setSource(next) {
        const normalized = (next === "ytmusic" || next === "soundcloud") ? next : "";
        if (root.source === normalized)
            return;
        root.sourceGen++;
        root.source = normalized;
        const arg = normalized || "all";
        if (setSourceProc.running) {
            root.pendingSetSource = arg;
            root.hasPendingSetSource = true;
            return;
        }
        setSourceProc.command = [root.bin, "source", arg];
        setSourceProc.running = true;
    }

    // ALL -> YTM -> SC -> ALL (порядок как в tmus-tui `c`, YTM первым)
    function cycleSource() {
        const next = root.source === "" ? "ytmusic"
            : root.source === "ytmusic" ? "soundcloud"
            : "";
        root.setSource(next);
    }

    Process {
        id: sourceProc
        property int gen: 0
        stdout: StdioCollector {
            onStreamFinished: {
                if (sourceProc.gen !== root.sourceGen)
                    return;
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
        id: setSourceProc
        onExited: {
            if (root.hasPendingSetSource) {
                const arg = root.pendingSetSource;
                root.hasPendingSetSource = false;
                root.pendingSetSource = "";
                setSourceProc.command = [root.bin, "source", arg];
                setSourceProc.running = true;
            }
        }
    }

    // --- очередь + Queue Power Ops ---
    property bool queuePending: false

    function refreshQueue() {
        if (queueProc.running) { root.queuePending = true; return; }
        queueProc.outDone = false;
        queueProc.exited = false;
        queueProc.exitCode = 0;
        queueProc.outText = "";
        queueProc.errText = "";
        queueProc.command = [root.bin, "queue", "--json"];
        queueProc.running = true;
    }

    function queueNext(trackOrKey, title) {
        const k = root.keyOf(trackOrKey);
        if (!k)
            return;
        root.send(["queue-next", k]);
        const name = title || (typeof trackOrKey === "object" ? trackOrKey.title : "") || "track";
        root.toast("Playing next: " + name, "queue_play_next");
    }

    function queueAppend(trackOrKey, title) {
        const k = root.keyOf(trackOrKey);
        if (!k)
            return;
        root.send(["queue-append", k]);
        const name = title || (typeof trackOrKey === "object" ? trackOrKey.title : "") || "track";
        root.toast("Added to queue: " + name, "add_to_queue");
    }

    function queueRemove(index) {
        if (index === undefined || index === null || index < 0)
            return;
        root.send(["queue-rm", String(index)]);
    }

    function queueMove(from, to) {
        if (from === undefined || to === undefined || from < 0 || to < 0 || from === to)
            return;
        root.send(["queue-move", String(from), String(to)]);
    }

    function queueClear() {
        root.send(["queue-clear"]);
        root.toast("Queue cleared", "delete_sweep");
    }

    function queueSave(title) {
        const t = (title || "").trim();
        if (!t)
            return;
        queueSaveComp.createObject(root, { playlistTitle: t });
    }

    function toggleShuffle() {
        const next = !root.shuffle;
        root.shuffle = next;
        root.send(["shuffle", next ? "on" : "off"]);
        root.toast(next ? "Shuffle on" : "Shuffle off", "shuffle");
    }

    function cycleLoop() {
        const cur = (root.loopMode || "none").toLowerCase();
        const next = (cur === "none" || cur === "off") ? "queue"
            : (cur === "queue" || cur === "all") ? "track"
            : "none";
        root.loopMode = next;
        root.send(["loop", next]);
        const label = next === "queue" ? "Loop queue" : next === "track" ? "Loop track" : "Loop off";
        root.toast(label, next === "track" ? "repeat_one" : "repeat");
    }

    Component {
        id: queueSaveComp
        Process {
            id: job
            required property string playlistTitle
            property string errText: ""
            command: [root.bin, "queue-save", playlistTitle]
            running: true
            stderr: StdioCollector { onStreamFinished: job.errText = text }
            onExited: code => {
                if (code === 0) {
                    root.libraryVersion++;
                    root.refreshLibrary();
                    root.refreshUserPlaylists();
                    root.toast("Saved playlist: " + playlistTitle, "playlist_add_check");
                } else {
                    root.toast(root.stderrMessage(errText, code, "Failed to save queue"), "error_outline");
                }
                job.destroy();
            }
        }
    }

    Process {
        id: queueProc
        property bool outDone: false
        property bool exited: false
        property int exitCode: 0
        property string outText: ""
        property string errText: ""

        function finish() {
            if (!outDone || !exited)
                return;
            if (exitCode !== 0) {
                root.lastError = root.stderrMessage(errText, exitCode, "Queue refresh failed");
                return;
            }
            try {
                const v = JSON.parse(outText);
                const nextTracks = v.tracks || [];
                if (!root.sameTrackList(root.queue, nextTracks))
                    root.queue = nextTracks;
                if (v.index !== undefined && v.index !== null) root.queueIndex = v.index;
            } catch (e) {
                root.lastError = "queue: " + e;
            }
        }

        command: [root.bin, "queue", "--json"]
        stdout: StdioCollector {
            onStreamFinished: {
                queueProc.outText = text;
                queueProc.outDone = true;
                queueProc.finish();
            }
        }
        stderr: StdioCollector {
            onStreamFinished: queueProc.errText = text
        }
        onExited: code => {
            queueProc.exitCode = code;
            queueProc.exited = true;
            queueProc.finish();
            if (root.queuePending) { root.queuePending = false; root.refreshQueue(); }
        }
    }

    // --- библиотека ---
    property int libraryGen: 0
    property bool libraryPending: false

    function startLibraryProc(gen, src) {
        libraryProc.gen = gen;
        libraryProc.targetSource = src;
        libraryProc.outDone = false;
        libraryProc.exited = false;
        libraryProc.exitCode = 0;
        libraryProc.outText = "";
        libraryProc.errText = "";
        libraryProc.command = [root.bin, "library", "--provider", src || "all", "--json"];
        libraryProc.running = true;
    }

    function refreshLibrary() {
        const gen = ++root.libraryGen;
        const src = root.source;
        root.libraryLoading = true;
        root.libraryError = "";
        if (libraryProc.running) {
            root.libraryPending = true;
            libraryProc.running = false;
            return;
        }
        root.startLibraryProc(gen, src);
    }

    Process {
        id: libraryProc
        property int gen: 0
        property string targetSource: ""
        property bool outDone: false
        property bool exited: false
        property int exitCode: 0
        property string outText: ""
        property string errText: ""

        function finish() {
            if (!outDone || !exited)
                return;
            if (gen !== root.libraryGen || targetSource !== root.source)
                return;
            root.libraryLoading = false;
            if (exitCode !== 0) {
                root.libraryError = root.stderrMessage(errText, exitCode, "Failed to load library");
                return;
            }
            try {
                const nextLib = JSON.parse(outText) || [];
                if (!root.sameTrackList(root.library, nextLib))
                    root.library = nextLib;
                root.libraryError = "";
            } catch (e) {
                root.libraryError = "library: " + e;
            }
        }

        stdout: StdioCollector {
            onStreamFinished: {
                libraryProc.outText = text;
                libraryProc.outDone = true;
                libraryProc.finish();
            }
        }
        stderr: StdioCollector {
            onStreamFinished: {
                libraryProc.errText = text;
                if (libraryProc.exited && libraryProc.exitCode !== 0)
                    libraryProc.finish();
            }
        }
        onExited: code => {
            libraryProc.exitCode = code;
            libraryProc.exited = true;
            libraryProc.finish();
            if (root.libraryPending) {
                root.libraryPending = false;
                root.startLibraryProc(root.libraryGen, root.source);
            }
        }
    }

    // --- Add-to-Playlist CRUD ---
    property bool userPlaylistsPending: false

    function refreshUserPlaylists() {
        if (userPlaylistsProc.running) { root.userPlaylistsPending = true; return; }
        root.userPlaylistsLoading = true;
        userPlaylistsProc.outDone = false;
        userPlaylistsProc.exited = false;
        userPlaylistsProc.exitCode = 0;
        userPlaylistsProc.outText = "";
        userPlaylistsProc.command = [root.bin, "pl", "ls", "--json"];
        userPlaylistsProc.running = true;
    }

    function addToPlaylist(playlistIdKey, trackOrKey, playlistTitle) {
        const pl = root.keyOf(playlistIdKey);
        const tk = root.keyOf(trackOrKey);
        if (!pl || !tk)
            return;
        plAddComp.createObject(root, {
            plKey: pl,
            trackKey: tk,
            plTitle: playlistTitle || "playlist"
        });
    }

    function createPlaylistAndAdd(title, trackOrKey) {
        const t = (title || "").trim();
        if (!t)
            return;
        plNewComp.createObject(root, {
            plTitle: t,
            trackKey: root.keyOf(trackOrKey)
        });
    }

    Component {
        id: plAddComp
        Process {
            id: job
            required property string plKey
            required property string trackKey
            required property string plTitle
            property string errText: ""
            command: [root.bin, "pl", "add", plKey, trackKey]
            running: true
            stderr: StdioCollector { onStreamFinished: job.errText = text }
            onExited: code => {
                if (code === 0) {
                    root.libraryVersion++;
                    root.toast("Added to " + plTitle, "playlist_add_check");
                } else {
                    root.toast(root.stderrMessage(errText, code, "Failed to add to playlist"), "error_outline");
                }
                job.destroy();
            }
        }
    }

    Component {
        id: plNewComp
        Process {
            id: job
            required property string plTitle
            required property string trackKey
            property string outText: ""
            property string errText: ""
            property bool outDone: false
            property bool exited: false
            property int exitCode: 0
            command: [root.bin, "pl", "new", plTitle, "--json"]
            running: true
            function finish() {
                if (!outDone || !exited)
                    return;
                if (exitCode === 0) {
                    let createdKey = "";
                    try {
                        const v = JSON.parse(outText);
                        createdKey = root.keyOf(v?.id || v?.playlist || v);
                    } catch (e) {}
                    root.libraryVersion++;
                    root.refreshLibrary();
                    root.refreshUserPlaylists();
                    if (createdKey && trackKey) {
                        root.addToPlaylist(createdKey, trackKey, plTitle);
                    } else {
                        root.toast("Created playlist: " + plTitle, "playlist_add");
                    }
                } else {
                    root.toast(root.stderrMessage(errText, exitCode, "Failed to create playlist"), "error_outline");
                }
                job.destroy();
            }
            stdout: StdioCollector {
                onStreamFinished: {
                    job.outText = text;
                    job.outDone = true;
                    job.finish();
                }
            }
            stderr: StdioCollector { onStreamFinished: job.errText = text }
            onExited: code => {
                job.exitCode = code;
                job.exited = true;
                job.finish();
            }
        }
    }

    Process {
        id: userPlaylistsProc
        property bool outDone: false
        property bool exited: false
        property int exitCode: 0
        property string outText: ""

        function finish() {
            if (!outDone || !exited)
                return;
            root.userPlaylistsLoading = false;
            if (exitCode !== 0)
                return;
            try {
                const v = JSON.parse(outText);
                root.userPlaylists = Array.isArray(v) ? v : (Array.isArray(v?.playlists) ? v.playlists : []);
            } catch (e) {}
        }

        stdout: StdioCollector {
            onStreamFinished: {
                userPlaylistsProc.outText = text;
                userPlaylistsProc.outDone = true;
                userPlaylistsProc.finish();
            }
        }
        onExited: code => {
            userPlaylistsProc.exitCode = code;
            userPlaylistsProc.exited = true;
            userPlaylistsProc.finish();
            if (root.userPlaylistsPending) { root.userPlaylistsPending = false; root.refreshUserPlaylists(); }
        }
    }

    // --- поиск (поколения, отмена устаревших запросов, разделение artists/tracks/albums/playlists) ---
    property int searchGen: 0
    property var pendingSearch: null

    function clearSearch() {
        root.searchGen++;
        root.pendingSearch = null;
        if (searchProc.running)
            searchProc.running = false;
        root.suggestGen++;
        if (suggestProc.running)
            suggestProc.running = false;
        root.query = "";
        root.lastSearchSource = "";
        root.savedSearchText = "";
        root.searchArtists = [];
        root.searchTracks = [];
        root.searchAlbums = [];
        root.searchPlaylists = [];
        root.results = [];
        root.suggestQueries = [];
        root.suggestItems = [];
        root.searchLoading = false;
        root.searchError = "";
    }

    function startSearchProc(req) {
        searchProc.gen = req.gen;
        searchProc.targetSource = req.source;
        searchProc.targetQuery = req.query;
        searchProc.outDone = false;
        searchProc.exited = false;
        searchProc.exitCode = 0;
        searchProc.outText = "";
        searchProc.errText = "";
        searchProc.command = req.args;
        searchProc.running = true;
    }

    function search(text, kind) {
        const trimmed = (text || "").trim();
        if (!trimmed.length) {
            root.clearSearch();
            return;
        }
        const effectiveKind = kind || "all";
        const src = root.source;
        // Bug R6 fix: immediately clear stale results when starting a different query or provider
        if (trimmed !== root.query || src !== root.lastSearchSource) {
            root.searchArtists = [];
            root.searchTracks = [];
            root.searchAlbums = [];
            root.searchPlaylists = [];
            root.results = [];
        }
        const gen = ++root.searchGen;
        root.query = trimmed;
        root.lastSearchSource = src;
        root.savedSearchText = trimmed;
        root.resultsKind = effectiveKind;
        root.searchLoading = true;
        root.searchError = "";
        const req = {
            gen: gen,
            source: src,
            query: trimmed,
            kind: effectiveKind,
            args: [root.bin, "search", "--json", "--kind", effectiveKind, "--provider", src || "all", trimmed]
        };
        if (searchProc.running) {
            root.pendingSearch = req;
            searchProc.running = false;
            return;
        }
        root.pendingSearch = null;
        root.startSearchProc(req);
    }

    Process {
        id: searchProc
        property int gen: 0
        property string targetSource: ""
        property string targetQuery: ""
        property bool outDone: false
        property bool exited: false
        property int exitCode: 0
        property string outText: ""
        property string errText: ""

        function finish() {
            if (!outDone || !exited)
                return;
            if (gen !== root.searchGen || targetSource !== root.source || targetQuery !== root.query)
                return;
            root.searchLoading = false;
            if (exitCode !== 0) {
                root.searchError = root.stderrMessage(errText, exitCode, "Search failed");
                return;
            }
            const trimmedOut = (outText || "").trim();
            if (!trimmedOut.length) {
                root.searchArtists = [];
                root.searchTracks = [];
                root.searchAlbums = [];
                root.searchPlaylists = [];
                root.results = [];
                root.searchError = "";
                return;
            }
            try {
                const v = JSON.parse(trimmedOut);
                const arr = Array.isArray(v) ? v : [];
                const artists = [];
                const seenArtists = {};
                const tracks = [];
                const seenTracks = {};
                const albums = [];
                const seenAlbums = {};
                const playlists = [];
                const seenPlaylists = {};
                for (let i = 0; i < arr.length; ++i) {
                    const item = arr[i];
                    if (!item)
                        continue;
                    if (item.kind === "artist") {
                        const prov = item.provider || item.id?.provider || "";
                        const aid = typeof item.id === "string" ? item.id : (item.id?.id || "");
                        const k = prov + ":" + aid;
                        if (prov && aid && !seenArtists[k]) {
                            seenArtists[k] = true;
                            artists.push({
                                provider: prov,
                                id: aid,
                                name: item.name || "",
                                art_url: item.art_url || "",
                                subtitle: item.subtitle || "",
                                page_url: item.page_url || ""
                            });
                        }
                    } else if (item.kind === "album") {
                        const ak = root.keyOf(item);
                        if (!ak || !seenAlbums[ak]) {
                            if (ak) seenAlbums[ak] = true;
                            albums.push(item);
                        }
                    } else if (item.kind === "playlist") {
                        const pk = root.keyOf(item);
                        const rawId = root.rawIdOf(item);
                        const sub = String(item.subtitle ?? "");
                        const isAlbum = rawId.startsWith("OLAK5uy_") || rawId.startsWith("MPREb_")
                            || /^(album|single|ep)\b/i.test(sub)
                            || /\b(album|single|ep)\s*[•·]/i.test(sub);
                        if (isAlbum) {
                            if (!pk || !seenAlbums[pk]) {
                                if (pk) seenAlbums[pk] = true;
                                albums.push(item);
                            }
                        } else {
                            if (!pk || !seenPlaylists[pk]) {
                                if (pk) seenPlaylists[pk] = true;
                                playlists.push(item);
                            }
                        }
                    } else if (item.kind === "track" || item.track || (!item.kind && item.title !== undefined)) {
                        const tr = item.track || item;
                        const tk = root.keyOf(tr);
                        if (!tk || !seenTracks[tk]) {
                            if (tk) seenTracks[tk] = true;
                            tracks.push(tr);
                        }
                    }
                }
                root.searchArtists = artists;
                root.searchTracks = tracks;
                root.searchAlbums = albums;
                root.searchPlaylists = playlists;
                root.results = tracks;
                root.searchError = "";
                if (tracks.length > 0 || artists.length > 0 || albums.length > 0 || playlists.length > 0)
                    root.recordSearch(targetQuery);
            } catch (e) {
                root.searchError = "search: " + e;
            }
        }

        stdout: StdioCollector {
            onStreamFinished: {
                searchProc.outText = text;
                searchProc.outDone = true;
                searchProc.finish();
            }
        }
        stderr: StdioCollector {
            onStreamFinished: {
                searchProc.errText = text;
                if (searchProc.exited && searchProc.exitCode !== 0)
                    searchProc.finish();
            }
        }
        onExited: code => {
            searchProc.exitCode = code;
            searchProc.exited = true;
            searchProc.finish();
            if (root.pendingSearch) {
                const req = root.pendingSearch;
                root.pendingSearch = null;
                if (req.gen === root.searchGen)
                    root.startSearchProc(req);
            }
        }
    }

    // --- автодополнение поиска (tmus suggest) ---
    property int suggestGen: 0
    property var pendingSuggestReq: null

    function startSuggestProc(req) {
        suggestProc.gen = req.gen;
        suggestProc.targetSource = req.source;
        suggestProc.outDone = false;
        suggestProc.exited = false;
        suggestProc.exitCode = 0;
        suggestProc.outText = "";
        suggestProc.command = req.args;
        suggestProc.running = true;
    }

    function requestSuggest(q) {
        const trimmed = (q || "").trim();
        if (trimmed.length < 2) {
            root.suggestGen++;
            root.pendingSuggestReq = null;
            if (suggestProc.running)
                suggestProc.running = false;
            root.suggestQueries = [];
            root.suggestItems = [];
            return;
        }
        const gen = ++root.suggestGen;
        const src = root.source;
        const req = {
            gen: gen,
            source: src,
            args: [root.bin, "suggest", "--provider", src || "all", "--json", trimmed]
        };
        if (suggestProc.running) {
            root.pendingSuggestReq = req;
            suggestProc.running = false;
            return;
        }
        root.pendingSuggestReq = null;
        root.startSuggestProc(req);
    }

    Process {
        id: suggestProc
        property int gen: 0
        property string targetSource: ""
        property bool outDone: false
        property bool exited: false
        property int exitCode: 0
        property string outText: ""

        function finish() {
            if (!outDone || !exited)
                return;
            if (gen !== root.suggestGen || targetSource !== root.source)
                return;
            if (exitCode !== 0)
                return;
            try {
                const v = JSON.parse(outText);
                if (Array.isArray(v)) {
                    root.suggestQueries = v.map(x => String(x ?? "")).filter(x => x.length > 0);
                    root.suggestItems = [];
                } else if (v && typeof v === "object") {
                    root.suggestQueries = Array.isArray(v.queries) ? v.queries : [];
                    root.suggestItems = Array.isArray(v.items) ? v.items : [];
                }
            } catch (e) {}
        }

        stdout: StdioCollector {
            onStreamFinished: {
                suggestProc.outText = text;
                suggestProc.outDone = true;
                suggestProc.finish();
            }
        }
        onExited: code => {
            suggestProc.exitCode = code;
            suggestProc.exited = true;
            suggestProc.finish();
            if (root.pendingSuggestReq) {
                const req = root.pendingSuggestReq;
                root.pendingSuggestReq = null;
                if (req.gen === root.suggestGen)
                    root.startSuggestProc(req);
            }
        }
    }

    // --- For You: локальный Taste Engine (tmus recommend) ---
    property int recommendGen: 0
    property var pendingRecommendReq: null

    function startRecommendProc(req) {
        recommendProc.gen = req.gen;
        recommendProc.targetSource = req.source;
        recommendProc.outDone = false;
        recommendProc.exited = false;
        recommendProc.exitCode = 0;
        recommendProc.outText = "";
        recommendProc.errText = "";
        recommendProc.command = req.args;
        recommendProc.running = true;
    }

    function refreshRecommend(force) {
        const src = root.source;
        if (!force && root.recommendFeed && root.recommendSource === src && !root.recommendError)
            return;
        const gen = ++root.recommendGen;
        root.recommendLoading = true;
        root.recommendError = "";
        const args = [root.bin, "recommend", "--provider", src || "all", "--json"];
        if (force)
            args.push("--refresh");
        const req = { gen: gen, source: src, args: args };
        if (recommendProc.running) {
            root.pendingRecommendReq = req;
            recommendProc.running = false;
            return;
        }
        root.pendingRecommendReq = null;
        root.startRecommendProc(req);
    }

    Process {
        id: recommendProc
        property int gen: 0
        property string targetSource: ""
        property bool outDone: false
        property bool exited: false
        property int exitCode: 0
        property string outText: ""
        property string errText: ""

        function finish() {
            if (!outDone || !exited)
                return;
            if (gen !== root.recommendGen)
                return;
            root.recommendLoading = false;
            if (exitCode !== 0) {
                root.recommendError = root.stderrMessage(errText, exitCode, "Failed to load recommendations");
                return;
            }
            try {
                const v = JSON.parse(outText);
                if (v && typeof v === "object") {
                    root.recommendFeed = {
                        summary: v.summary || {},
                        personal_mix: Array.isArray(v.personal_mix) ? v.personal_mix : [],
                        discover_unheard: Array.isArray(v.discover_unheard) ? v.discover_unheard : [],
                        forgotten_gems: Array.isArray(v.forgotten_gems) ? v.forgotten_gems : [],
                        artists_for_you: Array.isArray(v.artists_for_you) ? v.artists_for_you : []
                    };
                    root.recommendSource = targetSource;
                    root.recommendError = "";
                } else {
                    root.recommendError = "Invalid recommendations payload";
                }
            } catch (e) {
                root.recommendError = "recommend: " + e;
            }
        }

        stdout: StdioCollector {
            onStreamFinished: {
                recommendProc.outText = text;
                recommendProc.outDone = true;
                recommendProc.finish();
            }
        }
        stderr: StdioCollector {
            onStreamFinished: {
                recommendProc.errText = text;
                if (recommendProc.exited && recommendProc.exitCode !== 0)
                    recommendProc.finish();
            }
        }
        onExited: code => {
            recommendProc.exitCode = code;
            recommendProc.exited = true;
            recommendProc.finish();
            if (root.pendingRecommendReq) {
                const req = root.pendingRecommendReq;
                root.pendingRecommendReq = null;
                if (req.gen === root.recommendGen)
                    root.startRecommendProc(req);
            }
        }
    }

    // --- For You: YTM/SC Home Shelves (tmus home / home-more) ---
    property int homeGen: 0
    property var pendingHomeReq: null

    function startHomeProc(req) {
        homeProc.gen = req.gen;
        homeProc.targetSource = req.source;
        homeProc.more = req.more;
        homeProc.outDone = false;
        homeProc.exited = false;
        homeProc.exitCode = 0;
        homeProc.outText = "";
        homeProc.errText = "";
        homeProc.command = req.args;
        homeProc.running = true;
    }

    function refreshHome(force) {
        const src = root.source;
        if (!force && root.homeShelves.length > 0 && root.homeSource === src && !root.homeError)
            return;
        const gen = ++root.homeGen;
        root.homeLoading = true;
        root.homeMoreLoading = false;
        root.homeError = "";
        const args = [root.bin, "home", "--provider", src || "all", "--json"];
        if (force)
            args.push("--refresh");
        const req = { gen: gen, source: src, more: false, args: args };
        if (homeProc.running) {
            root.pendingHomeReq = req;
            homeProc.running = false;
            return;
        }
        root.pendingHomeReq = null;
        root.startHomeProc(req);
    }

    function loadMoreHome() {
        if (!root.homeNext || root.homeLoading || root.homeMoreLoading || homeProc.running)
            return;
        root.homeMoreLoading = true;
        root.homeError = "";
        root.startHomeProc({
            gen: root.homeGen,
            source: root.homeSource,
            more: true,
            args: [root.bin, "home-more", root.homeNext, "--json"]
        });
    }

    Process {
        id: homeProc
        property int gen: 0
        property string targetSource: ""
        property bool more: false
        property bool outDone: false
        property bool exited: false
        property int exitCode: 0
        property string outText: ""
        property string errText: ""

        function finish() {
            if (!outDone || !exited)
                return;
            if (gen !== root.homeGen)
                return;
            if (more) root.homeMoreLoading = false;
            else root.homeLoading = false;
            if (exitCode !== 0) {
                root.homeError = root.stderrMessage(errText, exitCode, "Failed to load Home feed");
                return;
            }
            try {
                const v = JSON.parse(outText);
                const shelves = Array.isArray(v) ? v : (Array.isArray(v?.shelves) ? v.shelves : []);
                if (more) {
                    if (shelves.length > 0)
                        root.homeShelves = root.homeShelves.concat(shelves);
                } else {
                    root.homeShelves = shelves;
                    root.homeSource = targetSource;
                }
                root.homeNext = (v && typeof v.next === "string") ? v.next : "";
                root.homeError = "";
            } catch (e) {
                root.homeError = "home: " + e;
            }
        }

        stdout: StdioCollector {
            onStreamFinished: {
                homeProc.outText = text;
                homeProc.outDone = true;
                homeProc.finish();
            }
        }
        stderr: StdioCollector {
            onStreamFinished: {
                homeProc.errText = text;
                if (homeProc.exited && homeProc.exitCode !== 0)
                    homeProc.finish();
            }
        }
        onExited: code => {
            homeProc.exitCode = code;
            homeProc.exited = true;
            homeProc.finish();
            if (root.pendingHomeReq) {
                const req = root.pendingHomeReq;
                root.pendingHomeReq = null;
                if (req.gen === root.homeGen)
                    root.startHomeProc(req);
            }
        }
    }

    // --- оценки (с защитой оптимистичного состояния от устаревшего refreshRatings и откатом при ошибке) ---
    property var ratings: ({})           // "prov:id" -> liked | disliked
    property var recentRatings: ({})     // "prov:id" -> { rating, ts }
    property bool ratingsPending: false

    function ratingOf(id) {
        const k = root.keyOf(id);
        return k ? (root.ratings[k] || "none") : "none";
    }

    function refreshRatings() {
        if (ratingsProc.running) { root.ratingsPending = true; return; }
        ratingsProc.outDone = false;
        ratingsProc.exited = false;
        ratingsProc.exitCode = 0;
        ratingsProc.outText = "";
        ratingsProc.errText = "";
        ratingsProc.command = [root.bin, "ratings", "--json"];
        ratingsProc.running = true;
    }

    function applyLocalRating(k, stored) {
        const map = Object.assign({}, root.ratings);
        if (!stored || stored === "none")
            delete map[k];
        else
            map[k] = stored;
        root.ratings = map;
        root.ratingsVersion++;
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
        const prev = root.ratings[k] || "none";
        const stamp = Date.now();
        root.recentRatings[k] = { rating: stored, ts: stamp };
        root.applyLocalRating(k, stored);
        rateJobComp.createObject(root, {
            trackKey: k,
            cliKind: cliKind,
            prevRating: prev,
            stamp: stamp
        });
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

    Component {
        id: rateJobComp
        Process {
            id: job
            required property string trackKey
            required property string cliKind
            required property string prevRating
            required property real stamp
            command: [root.bin, "rate", trackKey, cliKind]
            running: true
            onExited: code => {
                if (code !== 0) {
                    const rec = root.recentRatings[trackKey];
                    if (rec && rec.ts === stamp) {
                        delete root.recentRatings[trackKey];
                        root.applyLocalRating(trackKey, prevRating);
                    }
                }
                job.destroy();
            }
        }
    }

    Process {
        id: ratingsProc
        property bool outDone: false
        property bool exited: false
        property int exitCode: 0
        property string outText: ""
        property string errText: ""

        function finish() {
            if (!outDone || !exited)
                return;
            if (exitCode !== 0)
                return;
            try {
                const pairs = JSON.parse(outText) || [];
                const map = {};
                for (const pair of pairs) {
                    const k = root.keyOf(pair[0]);
                    if (k)
                        map[k] = pair[1];
                }
                const now = Date.now();
                for (const k in root.recentRatings) {
                    const rec = root.recentRatings[k];
                    if (rec && (now - rec.ts) < 5000) {
                        if (rec.rating === "none")
                            delete map[k];
                        else
                            map[k] = rec.rating;
                    } else {
                        delete root.recentRatings[k];
                    }
                }
                root.ratings = map;
                root.ratingsVersion++;
            } catch (e) {}
        }

        stdout: StdioCollector {
            onStreamFinished: {
                ratingsProc.outText = text;
                ratingsProc.outDone = true;
                ratingsProc.finish();
            }
        }
        stderr: StdioCollector {
            onStreamFinished: ratingsProc.errText = text
        }
        onExited: code => {
            ratingsProc.exitCode = code;
            ratingsProc.exited = true;
            ratingsProc.finish();
            if (root.ratingsPending) { root.ratingsPending = false; root.refreshRatings(); }
        }
    }

    // --- состав плейлистов библиотеки ---
    property string playlistId: ""
    property string playlistTitle: ""
    property var playlistTracks: []
    property bool playlistNext: false
    property int playlistEmptyPages: 0
    property int playlistLibraryVersion: -1
    property int playlistGen: 0
    readonly property bool playlistLoading: tracksProc.running
    readonly property bool playlistLoadingMore: tracksProc.running && tracksProc.more
    // "" | "reset" | "more": "reset" приоритетнее "more", чтобы смена плейлиста не терялась
    property string tracksPending: ""

    function openPlaylist(entry) {
        const nextId = root.keyOf(entry);
        if (!nextId)
            return;
        const same = nextId === root.playlistId
            && root.playlistTracks.length > 0
            && root.playlistLibraryVersion === root.libraryVersion;
        root.playlistId = nextId;
        root.playlistTitle = entry?.title || root.playlistTitle;
        root.playlistError = "";
        if (same) {
            root.tab = "tracks";
            return;
        }
        root.playlistTracks = [];
        root.playlistNext = false;
        root.playlistEmptyPages = 0;
        root.tab = "tracks";
        root.loadPlaylist(false);
    }

    function loadMorePlaylist() {
        root.loadPlaylist(true);
    }

    function loadPlaylist(more) {
        if (!root.playlistId)
            return;
        if (tracksProc.running) {
            if (!more) {
                root.playlistGen++;
                root.tracksPending = "reset";
                tracksProc.running = false;
            } else if (root.tracksPending !== "reset") {
                root.tracksPending = "more";
            }
            return;
        }
        if (more && !root.playlistNext)
            return;
        if (!more)
            root.playlistGen++;
        root.playlistError = "";
        tracksProc.gen = root.playlistGen;
        tracksProc.more = more;
        tracksProc.targetPlaylistId = root.playlistId;
        tracksProc.outDone = false;
        tracksProc.exited = false;
        tracksProc.exitCode = 0;
        tracksProc.outText = "";
        tracksProc.errText = "";
        tracksProc.command = more
            ? [root.bin, "library-tracks-more", root.playlistId, "--json"]
            : [root.bin, "library-tracks", root.playlistId, "--json"];
        tracksProc.running = true;
    }

    Process {
        id: tracksProc
        property int gen: 0
        property bool more: false
        property string targetPlaylistId: ""
        property bool outDone: false
        property bool exited: false
        property int exitCode: 0
        property string outText: ""
        property string errText: ""

        function finish() {
            if (!outDone || !exited)
                return;
            if (gen !== root.playlistGen || targetPlaylistId !== root.playlistId)
                return;
            if (exitCode !== 0) {
                root.playlistError = root.stderrMessage(errText, exitCode, "Failed to load playlist");
                return;
            }
            try {
                const v = JSON.parse(outText);
                if (more) {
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
                    const list = Array.isArray(v) ? v : (v.tracks || []);
                    root.playlistTracks = list;
                    root.playlistEmptyPages = 0;
                    root.playlistNext = Array.isArray(v) ? (list.length > 0) : !!v.next;
                    root.playlistLibraryVersion = root.libraryVersion;
                }
                root.playlistError = "";
            } catch (e) {
                root.playlistError = "tracks: " + e;
            }
        }

        stdout: StdioCollector {
            onStreamFinished: {
                tracksProc.outText = text;
                tracksProc.outDone = true;
                tracksProc.finish();
            }
        }
        stderr: StdioCollector {
            onStreamFinished: {
                tracksProc.errText = text;
                if (tracksProc.exited && tracksProc.exitCode !== 0)
                    tracksProc.finish();
            }
        }
        onExited: code => {
            tracksProc.exitCode = code;
            tracksProc.exited = true;
            tracksProc.finish();
            if (root.tracksPending.length > 0) {
                const pending = root.tracksPending;
                root.tracksPending = "";
                root.loadPlaylist(pending === "more");
            }
        }
    }

    // --- профиль артиста + пагинация + резолв по треку + кросс-провайдер ---
    property int artistGen: 0
    property var pendingArtistReq: null
    property int artistResolveGen: 0
    property var pendingResolveReq: null
    readonly property int artistCacheTtlMs: 600000

    function putArtistCache(key, profile) {
        const next = Object.assign({}, root.artistCache);
        next[key] = { profile: profile, ts: Date.now() };
        const keys = Object.keys(next);
        if (keys.length > 32) {
            keys.sort((a, b) => (next[a].ts || 0) - (next[b].ts || 0));
            for (let i = 0; i < keys.length - 32; ++i)
                delete next[keys[i]];
        }
        root.artistCache = next;
    }

    function normalizeArtistProfile(v, prov, aid, fallbackName) {
        if (!v || typeof v !== "object")
            return null;
        return {
            id: v.id || { provider: prov, id: aid },
            name: v.name || fallbackName || "",
            avatar_url: v.avatar_url || v.art_url || "",
            banner_url: v.banner_url || "",
            subtitle: v.subtitle || "",
            description: v.description || "",
            page_url: v.page_url || "",
            top_tracks: Array.isArray(v.top_tracks) ? v.top_tracks : [],
            releases: Array.isArray(v.releases) ? v.releases : [],
            related_artists: Array.isArray(v.related_artists) ? v.related_artists : [],
            all_tracks_playlist: v.all_tracks_playlist || null,
            tracks_next: v.tracks_next || null,
            radio_seed: v.radio_seed || null
        };
    }

    function startArtistProc(req) {
        artistProc.gen = req.gen;
        artistProc.targetKey = req.key;
        artistProc.prov = req.prov;
        artistProc.aid = req.aid;
        artistProc.fallbackName = req.fallbackName;
        artistProc.outDone = false;
        artistProc.exited = false;
        artistProc.exitCode = 0;
        artistProc.outText = "";
        artistProc.errText = "";
        artistProc.command = req.args;
        artistProc.running = true;
    }

    function openArtist(provider, artistId, fallbackName, forceRefresh) {
        let prov = provider || "";
        let aid = artistId || "";
        if (!aid && prov.indexOf(":") > 0) {
            const idx = prov.indexOf(":");
            aid = prov.slice(idx + 1);
            prov = prov.slice(0, idx);
        }
        if (!prov || !aid)
            return;
        const key = prov + ":" + aid;
        const gen = ++root.artistGen;
        const sameKey = root.artistKey === key;
        root.artistKey = key;
        root.artistError = "";
        root.artistMoreLoading = false;
        if (artistMoreProc.running)
            artistMoreProc.running = false;
        root.artistOpened(key);

        const cached = root.artistCache[key];
        if (!forceRefresh && cached && (Date.now() - cached.ts) < root.artistCacheTtlMs) {
            if (artistProc.running) {
                root.pendingArtistReq = null;
                artistProc.running = false;
            }
            root.artistProfile = cached.profile;
            root.artistLoading = false;
            root.recordArtist(cached.profile);
            return;
        }

        if (!sameKey)
            root.artistProfile = null;
        root.artistLoading = true;
        const args = [root.bin, "artist", key, "--json"];
        if (forceRefresh)
            args.push("--refresh");
        const req = { gen: gen, key: key, prov: prov, aid: aid, fallbackName: fallbackName || "", args: args };
        if (artistProc.running) {
            root.pendingArtistReq = req;
            artistProc.running = false;
            return;
        }
        root.pendingArtistReq = null;
        root.startArtistProc(req);
    }

    function startResolveProc(req) {
        artistResolveProc.gen = req.gen;
        artistResolveProc.fallbackName = req.fallbackName;
        artistResolveProc.fallbackProv = req.fallbackProv;
        artistResolveProc.bridgeLabel = req.bridgeLabel || "";
        artistResolveProc.outDone = false;
        artistResolveProc.exited = false;
        artistResolveProc.exitCode = 0;
        artistResolveProc.outText = "";
        artistResolveProc.errText = "";
        artistResolveProc.command = req.args;
        artistResolveProc.running = true;
    }

    function openArtistForTrack(trackOrEntry) {
        const t = trackOrEntry?.track || trackOrEntry;
        if (!t)
            return false;
        const prov = root.providerOf(t) || root.trackProvider || "";
        const ref0 = (t.artist_refs && t.artist_refs.length > 0) ? t.artist_refs[0] : null;
        const directId = (typeof t.artist_id === "string" && t.artist_id.length > 0)
            ? t.artist_id
            : (ref0 && typeof ref0.id === "string" && ref0.id.length > 0 ? ref0.id : "");
        let name = (ref0 && ref0.name) ? String(ref0.name) : "";
        if (!name && t.artists) {
            if (typeof t.artists === "string")
                name = t.artists.split(",")[0].trim();
            else if (t.artists.length > 0)
                name = String(t.artists[0] ?? "").trim();
        }

        if (prov && directId) {
            root.artistResolveGen++;
            root.pendingResolveReq = null;
            if (artistResolveProc.running)
                artistResolveProc.running = false;
            root.artistResolving = false;
            root.openArtist(prov, directId, name, false);
            root.openArtistRequested(prov, directId, name);
            return true;
        }

        const tk = root.keyOf(t);
        const args = [root.bin, "artist-resolve", "--json"];
        if (tk) {
            args.push("--track", tk);
        } else if (name) {
            args.push("--name", name);
            if (prov)
                args.push("--provider", prov);
        } else {
            return false;
        }

        const rgen = ++root.artistResolveGen;
        root.artistResolving = true;
        root.artistError = "";
        const req = { gen: rgen, args: args, fallbackName: name, fallbackProv: prov, bridgeLabel: "" };
        if (artistResolveProc.running) {
            root.pendingResolveReq = req;
            artistResolveProc.running = false;
            return true;
        }
        root.pendingResolveReq = null;
        root.startResolveProc(req);
        return true;
    }

    function openArtistOnOtherProvider(artistName, currentProvider) {
        const name = (artistName || "").trim();
        if (!name)
            return false;
        const other = currentProvider === "ytmusic" ? "soundcloud" : "ytmusic";
        const otherLabel = other === "soundcloud" ? "SoundCloud" : "YouTube Music";
        root.toast("Opening on " + otherLabel + "…", "travel_explore");
        const rgen = ++root.artistResolveGen;
        root.artistResolving = true;
        const req = {
            gen: rgen,
            args: [root.bin, "artist-resolve", "--name", name, "--provider", other, "--json"],
            fallbackName: name,
            fallbackProv: other,
            bridgeLabel: otherLabel
        };
        if (artistResolveProc.running) {
            root.pendingResolveReq = req;
            artistResolveProc.running = false;
            return true;
        }
        root.pendingResolveReq = null;
        root.startResolveProc(req);
        return true;
    }

    function loadMoreArtistTracks() {
        if (!root.artistKey || !root.artistProfile || !root.artistProfile.tracks_next)
            return;
        if (root.artistLoading || root.artistMoreLoading || artistMoreProc.running)
            return;
        root.artistMoreLoading = true;
        artistMoreProc.gen = root.artistGen;
        artistMoreProc.targetKey = root.artistKey;
        artistMoreProc.outDone = false;
        artistMoreProc.exited = false;
        artistMoreProc.exitCode = 0;
        artistMoreProc.outText = "";
        artistMoreProc.errText = "";
        artistMoreProc.command = [root.bin, "artist-tracks-more", root.artistKey, "--json"];
        artistMoreProc.running = true;
    }

    function playArtistAll(shuffleMode) {
        const prof = root.artistProfile;
        if (!prof)
            return;
        const plKey = root.keyOf(prof.all_tracks_playlist);
        if (plKey) {
            if (shuffleMode) {
                Quickshell.execDetached(["sh", "-c", '"$1" shuffle on && "$1" play-playlist "$2"', "sh", root.bin, plKey]);
            } else {
                root.send(["play-playlist", plKey]);
            }
            return;
        }
        const tracks = prof.top_tracks || [];
        const ids = [];
        for (let i = 0; i < tracks.length; ++i) {
            const k = root.keyOf(tracks[i]);
            if (k)
                ids.push(k);
        }
        if (!ids.length)
            return;
        const start = shuffleMode ? Math.floor(Math.random() * ids.length) : 0;
        if (shuffleMode) {
            Quickshell.execDetached(["sh", "-c", '"$1" shuffle on && "$1" play-context "$2" --start "$3"', "sh", root.bin, ids.join(","), String(start)]);
        } else {
            root.send(["play-context", ids.join(","), "--start", String(start)]);
        }
    }

    function startRadio(trackOrKey) {
        const k = root.keyOf(trackOrKey);
        if (!k)
            return;
        root.send(["radio", k]);
        const title = (typeof trackOrKey === "object" && trackOrKey.title) ? (": " + trackOrKey.title) : "";
        root.toast("Radio started" + title, "radio");
    }

    Process {
        id: artistProc
        property int gen: 0
        property string targetKey: ""
        property string prov: ""
        property string aid: ""
        property string fallbackName: ""
        property bool outDone: false
        property bool exited: false
        property int exitCode: 0
        property string outText: ""
        property string errText: ""

        function finish() {
            if (!outDone || !exited)
                return;
            if (gen !== root.artistGen || targetKey !== root.artistKey)
                return;
            root.artistLoading = false;
            if (exitCode !== 0) {
                root.artistError = root.stderrMessage(errText, exitCode, "Failed to load artist");
                return;
            }
            try {
                const v = JSON.parse(outText);
                const prof = root.normalizeArtistProfile(v, prov, aid, fallbackName);
                if (prof) {
                    root.artistProfile = prof;
                    root.putArtistCache(targetKey, prof);
                    root.recordArtist(prof);
                    root.artistError = "";
                } else {
                    root.artistError = "Invalid artist profile";
                }
            } catch (e) {
                root.artistError = "artist: " + e;
            }
        }

        stdout: StdioCollector {
            onStreamFinished: {
                artistProc.outText = text;
                artistProc.outDone = true;
                artistProc.finish();
            }
        }
        stderr: StdioCollector {
            onStreamFinished: {
                artistProc.errText = text;
                if (artistProc.exited && artistProc.exitCode !== 0)
                    artistProc.finish();
            }
        }
        onExited: code => {
            artistProc.exitCode = code;
            artistProc.exited = true;
            artistProc.finish();
            if (root.pendingArtistReq) {
                const req = root.pendingArtistReq;
                root.pendingArtistReq = null;
                if (req.gen === root.artistGen)
                    root.startArtistProc(req);
            }
        }
    }

    Process {
        id: artistResolveProc
        property int gen: 0
        property string fallbackName: ""
        property string fallbackProv: ""
        property string bridgeLabel: ""
        property bool outDone: false
        property bool exited: false
        property int exitCode: 0
        property string outText: ""
        property string errText: ""

        function finish() {
            if (!outDone || !exited)
                return;
            if (gen !== root.artistResolveGen)
                return;
            root.artistResolving = false;
            if (exitCode !== 0) {
                if (bridgeLabel)
                    root.toast("Not found on " + bridgeLabel, "search_off");
                else
                    root.artistError = root.stderrMessage(errText, exitCode, "Could not resolve artist");
                return;
            }
            try {
                const v = JSON.parse(outText);
                const summary = v?.artist || (Array.isArray(v) ? v[0] : v);
                const rProv = root.providerOf(summary) || fallbackProv;
                const rId = root.rawIdOf(summary);
                const rName = summary?.name || fallbackName || "";
                if (rProv && rId) {
                    root.openArtist(rProv, rId, rName, false);
                    root.openArtistRequested(rProv, rId, rName);
                } else if (bridgeLabel) {
                    root.toast("Not found on " + bridgeLabel, "search_off");
                } else {
                    root.artistError = "Artist not found";
                }
            } catch (e) {
                if (bridgeLabel)
                    root.toast("Not found on " + bridgeLabel, "search_off");
                else
                    root.artistError = "artist-resolve: " + e;
            }
        }

        stdout: StdioCollector {
            onStreamFinished: {
                artistResolveProc.outText = text;
                artistResolveProc.outDone = true;
                artistResolveProc.finish();
            }
        }
        stderr: StdioCollector {
            onStreamFinished: {
                artistResolveProc.errText = text;
                if (artistResolveProc.exited && artistResolveProc.exitCode !== 0)
                    artistResolveProc.finish();
            }
        }
        onExited: code => {
            artistResolveProc.exitCode = code;
            artistResolveProc.exited = true;
            artistResolveProc.finish();
            if (root.pendingResolveReq) {
                const req = root.pendingResolveReq;
                root.pendingResolveReq = null;
                if (req.gen === root.artistResolveGen)
                    root.startResolveProc(req);
            }
        }
    }

    Process {
        id: artistMoreProc
        property int gen: 0
        property string targetKey: ""
        property bool outDone: false
        property bool exited: false
        property int exitCode: 0
        property string outText: ""
        property string errText: ""

        function finish() {
            if (!outDone || !exited)
                return;
            if (gen !== root.artistGen || targetKey !== root.artistKey)
                return;
            root.artistMoreLoading = false;
            if (exitCode !== 0 || !root.artistProfile) {
                if (exitCode !== 0)
                    root.artistError = root.stderrMessage(errText, exitCode, "Failed to load more tracks");
                return;
            }
            try {
                const v = JSON.parse(outText);
                const incoming = Array.isArray(v) ? v : (Array.isArray(v.tracks) ? v.tracks : []);
                const existing = root.artistProfile.top_tracks || [];
                const seen = {};
                const merged = [];
                for (let i = 0; i < existing.length; ++i) {
                    const k = root.keyOf(existing[i]);
                    if (k) seen[k] = true;
                    merged.push(existing[i]);
                }
                for (let i = 0; i < incoming.length; ++i) {
                    const k = root.keyOf(incoming[i]);
                    if (k && seen[k])
                        continue;
                    if (k) seen[k] = true;
                    merged.push(incoming[i]);
                }
                const nextCursor = Array.isArray(v) ? null : (v.next || null);
                const updated = Object.assign({}, root.artistProfile, {
                    top_tracks: merged,
                    tracks_next: nextCursor
                });
                root.artistProfile = updated;
                root.putArtistCache(targetKey, updated);
            } catch (e) {
                root.artistError = "artist-tracks-more: " + e;
            }
        }

        stdout: StdioCollector {
            onStreamFinished: {
                artistMoreProc.outText = text;
                artistMoreProc.outDone = true;
                artistMoreProc.finish();
            }
        }
        stderr: StdioCollector {
            onStreamFinished: {
                artistMoreProc.errText = text;
                if (artistMoreProc.exited && artistMoreProc.exitCode !== 0)
                    artistMoreProc.finish();
            }
        }
        onExited: code => {
            artistMoreProc.exitCode = code;
            artistMoreProc.exited = true;
            artistMoreProc.finish();
        }
    }

    // --- SoundCloud Artist Reposts & Likes (tmus artist-feed) ---
    property int artistFeedGen: 0
    property var pendingArtistFeedReq: null

    function putArtistFeedCache(cacheKey, tracks) {
        const next = Object.assign({}, root.artistFeedCache);
        next[cacheKey] = { tracks: tracks, ts: Date.now() };
        const keys = Object.keys(next);
        if (keys.length > 24) {
            keys.sort((a, b) => (next[a].ts || 0) - (next[b].ts || 0));
            for (let i = 0; i < keys.length - 24; ++i)
                delete next[keys[i]];
        }
        root.artistFeedCache = next;
    }

    function startArtistFeedProc(req) {
        artistFeedProc.gen = req.gen;
        artistFeedProc.cacheKey = req.cacheKey;
        artistFeedProc.outDone = false;
        artistFeedProc.exited = false;
        artistFeedProc.exitCode = 0;
        artistFeedProc.outText = "";
        artistFeedProc.errText = "";
        artistFeedProc.command = req.args;
        artistFeedProc.running = true;
    }

    function loadArtistFeed(artistKeyArg, kind, force) {
        const k = (artistKeyArg || root.artistKey || "").trim();
        if (!k)
            return;
        const feedKind = kind === "likes" ? "likes" : "reposts";
        const cacheKey = k + ":" + feedKind;
        const gen = ++root.artistFeedGen;
        root.artistFeedKey = k;
        root.artistFeedKind = feedKind;
        root.artistFeedError = "";

        const cached = root.artistFeedCache[cacheKey];
        if (!force && cached && (Date.now() - cached.ts) < root.artistCacheTtlMs) {
            if (artistFeedProc.running) {
                root.pendingArtistFeedReq = null;
                artistFeedProc.running = false;
            }
            root.artistFeedTracks = cached.tracks;
            root.artistFeedLoading = false;
            return;
        }

        root.artistFeedTracks = [];
        root.artistFeedLoading = true;
        const req = {
            gen: gen,
            cacheKey: cacheKey,
            args: [root.bin, "artist-feed", k, "--kind", feedKind, "--json"]
        };
        if (artistFeedProc.running) {
            root.pendingArtistFeedReq = req;
            artistFeedProc.running = false;
            return;
        }
        root.pendingArtistFeedReq = null;
        root.startArtistFeedProc(req);
    }

    Process {
        id: artistFeedProc
        property int gen: 0
        property string cacheKey: ""
        property bool outDone: false
        property bool exited: false
        property int exitCode: 0
        property string outText: ""
        property string errText: ""

        function finish() {
            if (!outDone || !exited)
                return;
            if (gen !== root.artistFeedGen)
                return;
            root.artistFeedLoading = false;
            if (exitCode !== 0) {
                root.artistFeedError = root.stderrMessage(errText, exitCode, "Failed to load artist feed");
                return;
            }
            try {
                const v = JSON.parse(outText);
                const list = Array.isArray(v) ? v : (Array.isArray(v?.tracks) ? v.tracks : []);
                root.artistFeedTracks = list;
                root.putArtistFeedCache(cacheKey, list);
                root.artistFeedError = "";
            } catch (e) {
                root.artistFeedError = "artist-feed: " + e;
            }
        }

        stdout: StdioCollector {
            onStreamFinished: {
                artistFeedProc.outText = text;
                artistFeedProc.outDone = true;
                artistFeedProc.finish();
            }
        }
        stderr: StdioCollector {
            onStreamFinished: {
                artistFeedProc.errText = text;
                if (artistFeedProc.exited && artistFeedProc.exitCode !== 0)
                    artistFeedProc.finish();
            }
        }
        onExited: code => {
            artistFeedProc.exitCode = code;
            artistFeedProc.exited = true;
            artistFeedProc.finish();
            if (root.pendingArtistFeedReq) {
                const req = root.pendingArtistFeedReq;
                root.pendingArtistFeedReq = null;
                if (req.gen === root.artistFeedGen)
                    root.startArtistFeedProc(req);
            }
        }
    }

    // --- кросс-провайдерный поиск альтернативного трека (tmus find-alt) ---
    property int altGen: 0
    property var pendingAltReq: null

    function startAltProc(req) {
        altProc.gen = req.gen;
        altProc.sourceTrack = req.track;
        altProc.otherLabel = req.otherLabel;
        altProc.outDone = false;
        altProc.exited = false;
        altProc.exitCode = 0;
        altProc.outText = "";
        altProc.errText = "";
        altProc.command = req.args;
        altProc.running = true;
    }

    function findAltOnOtherProvider(track) {
        const t = track?.track || track;
        const tk = root.keyOf(t);
        if (!tk)
            return false;
        const prov = root.providerOf(t);
        const otherLabel = prov === "ytmusic" ? "SoundCloud" : "YouTube Music";
        const gen = ++root.altGen;
        root.altTracks = [];
        root.altLoading = true;
        root.toast("Finding on " + otherLabel + "…", "swap_horiz");
        const req = {
            gen: gen,
            track: t,
            otherLabel: otherLabel,
            args: [root.bin, "find-alt", tk, "--json"]
        };
        if (altProc.running) {
            root.pendingAltReq = req;
            altProc.running = false;
            return true;
        }
        root.pendingAltReq = null;
        root.startAltProc(req);
        return true;
    }

    Process {
        id: altProc
        property int gen: 0
        property var sourceTrack: null
        property string otherLabel: ""
        property bool outDone: false
        property bool exited: false
        property int exitCode: 0
        property string outText: ""
        property string errText: ""

        function finish() {
            if (!outDone || !exited)
                return;
            if (gen !== root.altGen)
                return;
            root.altLoading = false;
            if (exitCode !== 0) {
                root.toast("No match on " + otherLabel, "search_off");
                return;
            }
            try {
                const v = JSON.parse(outText);
                const list = Array.isArray(v) ? v : (Array.isArray(v?.tracks) ? v.tracks : []);
                root.altTracks = list;
                if (list.length === 0)
                    root.toast("No match on " + otherLabel, "search_off");
                root.altFound(sourceTrack, list);
            } catch (e) {
                root.toast("No match on " + otherLabel, "search_off");
            }
        }

        stdout: StdioCollector {
            onStreamFinished: {
                altProc.outText = text;
                altProc.outDone = true;
                altProc.finish();
            }
        }
        stderr: StdioCollector { onStreamFinished: altProc.errText = text }
        onExited: code => {
            altProc.exitCode = code;
            altProc.exited = true;
            altProc.finish();
            if (root.pendingAltReq) {
                const req = root.pendingAltReq;
                root.pendingAltReq = null;
                if (req.gen === root.altGen)
                    root.startAltProc(req);
            }
        }
    }

    // --- детали релиза (альбом / EP / сингл / плейлист) ---
    property int releaseGen: 0
    property var pendingReleaseReq: null

    function startReleaseProc(req) {
        releaseProc.gen = req.gen;
        releaseProc.targetId = req.id;
        releaseProc.more = req.more;
        releaseProc.outDone = false;
        releaseProc.exited = false;
        releaseProc.exitCode = 0;
        releaseProc.outText = "";
        releaseProc.errText = "";
        releaseProc.command = req.args;
        releaseProc.running = true;
    }

    function openRelease(release) {
        const nextId = root.keyOf(release);
        if (!nextId)
            return;
        const gen = ++root.releaseGen;
        root.releaseMeta = release;
        root.releaseId = nextId;
        root.releaseTracks = [];
        root.releaseNext = false;
        root.releaseLoading = true;
        root.releaseMoreLoading = false;
        root.releaseError = "";
        const req = {
            gen: gen,
            id: nextId,
            more: false,
            args: [root.bin, "library-tracks", nextId, "--json"]
        };
        if (releaseProc.running) {
            root.pendingReleaseReq = req;
            releaseProc.running = false;
            return;
        }
        root.pendingReleaseReq = null;
        root.startReleaseProc(req);
    }

    function loadMoreReleaseTracks() {
        if (!root.releaseId || !root.releaseNext || root.releaseLoading || root.releaseMoreLoading || releaseProc.running)
            return;
        root.releaseMoreLoading = true;
        root.releaseError = "";
        root.startReleaseProc({
            gen: root.releaseGen,
            id: root.releaseId,
            more: true,
            args: [root.bin, "library-tracks-more", root.releaseId, "--json"]
        });
    }

    function playRelease(startTrackId) {
        if (!root.releaseId)
            return;
        const tk = root.keyOf(startTrackId);
        if (tk)
            root.send(["play-playlist", root.releaseId, "--track", tk]);
        else
            root.send(["play-playlist", root.releaseId]);
    }

    Process {
        id: releaseProc
        property int gen: 0
        property string targetId: ""
        property bool more: false
        property bool outDone: false
        property bool exited: false
        property int exitCode: 0
        property string outText: ""
        property string errText: ""

        function finish() {
            if (!outDone || !exited)
                return;
            if (gen !== root.releaseGen || targetId !== root.releaseId)
                return;
            if (more)
                root.releaseMoreLoading = false;
            else
                root.releaseLoading = false;
            if (exitCode !== 0) {
                root.releaseError = root.stderrMessage(errText, exitCode, "Failed to load release");
                return;
            }
            try {
                const v = JSON.parse(outText);
                const list = Array.isArray(v) ? v : (Array.isArray(v.tracks) ? v.tracks : []);
                if (more) {
                    if (list.length > 0)
                        root.releaseTracks = root.releaseTracks.concat(list);
                    root.releaseNext = Array.isArray(v) ? (list.length >= 20) : !!v.next;
                } else {
                    root.releaseTracks = list;
                    root.releaseNext = Array.isArray(v) ? (list.length >= 20) : !!v.next;
                }
                root.releaseError = "";
            } catch (e) {
                root.releaseError = "release: " + e;
            }
        }

        stdout: StdioCollector {
            onStreamFinished: {
                releaseProc.outText = text;
                releaseProc.outDone = true;
                releaseProc.finish();
            }
        }
        stderr: StdioCollector {
            onStreamFinished: {
                releaseProc.errText = text;
                if (releaseProc.exited && releaseProc.exitCode !== 0)
                    releaseProc.finish();
            }
        }
        onExited: code => {
            releaseProc.exitCode = code;
            releaseProc.exited = true;
            releaseProc.finish();
            if (root.pendingReleaseReq) {
                const req = root.pendingReleaseReq;
                root.pendingReleaseReq = null;
                if (req.gen === root.releaseGen)
                    root.startReleaseProc(req);
            }
        }
    }
}
