pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io

// Живое состояние музыкального демона tmus. Источник — его NDJSON-стрим
// `tmus events` (state_changed / position / track_changed / queue_changed),
// поэтому без поллинга: каждое событие обновляет свойства.
// Списки (очередь, библиотека, поиск, артисты, релизы) — одноразовые `tmus … --json`.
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
    property var searchArtists: []
    property var searchTracks: []
    property string resultsKind: "all"
    property string query: ""
    property int queueVersion: 0
    property int ratingsVersion: 0
    property int libraryVersion: 0

    // Раздельные флаги загрузки и ошибок по поверхностям
    property bool searchLoading: false
    property string searchError: ""
    property bool libraryLoading: false
    property string libraryError: ""
    property string playlistError: ""

    // --- профиль артиста ---
    property var artistProfile: null
    property string artistKey: ""
    property bool artistLoading: false
    property bool artistMoreLoading: false
    property string artistError: ""
    property bool artistResolving: false
    property var artistCache: ({}) // key -> { profile, ts }

    // --- детали релиза (альбом / EP / сингл / плейлист из профиля артиста) ---
    property var releaseMeta: null
    property var releaseTracks: []
    property string releaseId: ""
    property bool releaseNext: false
    property bool releaseLoading: false
    property bool releaseMoreLoading: false
    property string releaseError: ""

    // --- сохранённое состояние UI (переживает скрытие и выгрузку LazyLoader шторки) ---
    property string savedSearchText: ""
    property var savedViewStack: []
    property string savedSearchZone: "tracks"
    property int savedRootCursor: 0

    signal openArtistRequested(string provider, string artistId, string name)
    signal artistOpened(string artistKey)

    readonly property string title: track && track.title ? track.title : ""
    readonly property string artists: track && track.artists ? track.artists.join(", ") : ""
    readonly property string album: track && track.album ? track.album : ""
    readonly property string artUrl: track && track.art_url ? track.art_url : ""
    readonly property string trackId: root.keyOf(track)
    readonly property string trackProvider: root.providerOf(track)
    readonly property string trackProviderTag: trackProvider === "ytmusic" ? "YTM" : trackProvider === "soundcloud" ? "SC" : ""

    function isTmusPlayer(p) {
        return !!p && (p.desktopEntry === "tmus"
            || p.identity === "tmus"
            || p.dbusName === "org.mpris.MediaPlayer2.tmus");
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
            if (Math.round(root.secs(ta?.duration)) !== Math.round(root.secs(tb?.duration)))
                return false;
            if (root.artistsKey(ta?.artists) !== root.artistsKey(tb?.artists))
                return false;
            if ((ta?.track_count ?? -1) !== (tb?.track_count ?? -1))
                return false;
        }
        return true;
    }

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
            const wasStreaming = root.streaming;
            root.streaming = true;
            root.applyState(e.state);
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

    // --- очередь ---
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

    // --- поиск (поколения, отмена устаревших запросов, разделение artists/tracks) ---
    property int searchGen: 0
    property var pendingSearch: null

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

    function clearSearch() {
        root.searchGen++;
        root.pendingSearch = null;
        if (searchProc.running)
            searchProc.running = false;
        root.query = "";
        root.savedSearchText = "";
        root.searchArtists = [];
        root.searchTracks = [];
        root.results = [];
        root.searchLoading = false;
        root.searchError = "";
    }

    function search(text, kind) {
        const trimmed = (text || "").trim();
        if (!trimmed.length) {
            root.clearSearch();
            return;
        }
        const effectiveKind = kind || "all";
        const gen = ++root.searchGen;
        const src = root.source;
        root.query = trimmed;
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
                                subtitle: item.subtitle || ""
                            });
                        }
                    } else if (item.kind === "track" || item.track || (!item.kind && item.title !== undefined)) {
                        tracks.push(item.track || item);
                    }
                }
                root.searchArtists = artists;
                root.searchTracks = tracks;
                root.results = tracks;
                root.searchError = "";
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

    // --- профиль артиста + пагинация + резолв по треку ---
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
        const req = { gen: rgen, args: args, fallbackName: name, fallbackProv: prov };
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
                } else {
                    root.artistError = "Artist not found";
                }
            } catch (e) {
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
