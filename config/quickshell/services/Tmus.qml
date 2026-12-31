pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io

// Живое состояние музыкального демона tmus. Источник — его NDJSON-стрим
// `tmus events` (state_changed / position / track_changed / queue_changed /
// rating_changed / playlists_changed), поэтому без поллинга.
// Одноразовые запросы запускаются через изолированные per-request Process-объекты
// (`oneshotProcComp`), что исключает баг 0.0.12 со «залипшим» running=true и гонки
// отмены/переиспользования stdout/stderr.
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
    property int _loopGen: 0
    property int _loopSettledGen: 0
    property bool shuffle: false
    property string lastError: ""
    // Абсолютный путь: после перезагрузки оболочку стартует Hyprland, в его PATH
    // нет ~/.cargo/bin, и `tmus` из Process не находился вовсе
    readonly property string bin: Quickshell.env("TMUS_BIN") || ((Quickshell.env("HOME") || "") + "/.cargo/bin/tmus")
    // Вкладка списка в шторке: строго "foryou" | "queue" | "library"
    property string tab: "queue"
    // Фильтр провайдера каталога: "" (все, YTM первым) | "ytmusic" | "soundcloud"
    property string source: ""
    readonly property string sourceLabel: source === "ytmusic" ? "YTM" : source === "soundcloud" ? "SC" : "ALL"
    property bool sourceInitialized: false
    property bool streaming: false

    // --- данные для панели ---
    property var queue: []
    property var queueOrder: []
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
    property int likedVersion: 0
    property int playlistsStructureVersion: 0
    property real _lastRatingEventTs: 0

    // Автодополнение поиска (tmus suggest)
    property var suggestQueries: []
    property var suggestItems: []
    property string suggestQuery: ""
    property string suggestSource: ""

    // Раздельные флаги загрузки и ошибок по поверхностям
    property bool searchLoading: false
    property string searchError: ""
    property bool libraryLoading: false
    property string libraryError: ""
    property string playlistError: ""
    property string userPlaylistsError: ""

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
    property bool releaseRefreshing: false
    property bool releaseMoreLoading: false
    property real releaseLoadedAt: 0
    property string releaseError: ""

    // --- пользовательские плейлисты (Add-to-Playlist CRUD) ---
    property var userPlaylists: []
    property bool userPlaylistsLoading: false

    // --- кросс-провайдерный поиск альтернативы (tmus find-alt) ---
    property var altTracks: []
    property bool altLoading: false

    // --- история недавних поисков и артистов (FileView ~/.local/state/.../tmus-history.json) ---
    property var recentSearches: []
    property var recentArtists: []

    // --- сохранённое состояние UI (переживает скрытие, выгрузку LazyLoader и перезапуск Quickshell via tmus-session.json) ---
    property string savedSearchText: ""
    property var savedViewStack: []
    property string savedSearchZone: "tracks"
    property int savedRootCursor: 0
    property real savedRootScroll: 0
    property bool sessionLoaded: false
    property bool hasActivePersistentView: false
    property bool _sessionDirty: false
    property string _lastWrittenSessionJson: ""
    property string _pendingSessionJson: ""
    property var savedSession: ({
        v: 1,
        rootTab: "queue",
        searchText: "",
        searchScope: "all",
        searchZone: "tracks",
        artistStripCursor: 0,
        rootCursors: ({ queue: 0, library: 0, search: 0 }),
        scrollMemory: ({ queue: 0, library: 0, search: 0, searchGrid: 0 }),
        rootSnapshot: ({ cursor: 0, artistCursor: 0, searchZone: "tracks", scroll: 0, fromSearch: false }),
        queueScrollManual: false,
        queueManualTrackKey: "",
        forYouSubTab: 0,
        forYouDiscover: false,
        forYouZone: "tracks",
        forYouArtistCursor: 0,
        forYouCursors: ({ mix: 0, discover: 0, home: 0, vault: 0 }),
        forYouScroll: ({ mix: 0, discover: 0, home: 0, vault: 0, artistsX: 0 }),
        viewStack: []
    })

    signal openArtistRequested(string provider, string artistId, string name)
    signal artistOpened(string artistKey)
    signal toastRequested(string text, string icon)
    signal altFound(var track, var matches)
    signal sourceSwitched(string src)
    signal queueContentChanged(string kind)
    signal sessionHydrated()
    signal searchCompleted(int gen, string query)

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

    // --- единый пул изолированных одноразовых Process-задач ---
    property int _nextJobId: 1
    property var _jobCallbacks: ({})
    property var _activeJobs: ({}) // slotName -> Process

    function cancelSlot(slot) {
        if (!slot)
            return;
        const old = root._activeJobs[slot];
        if (!old)
            return;
        delete root._activeJobs[slot];
        delete root._jobCallbacks[old.jobId];
        old.aborted = true;
        old.running = false;
    }

    function spawnJob(slot, args, cb, timeoutMs) {
        if (slot)
            root.cancelSlot(slot);
        const id = root._nextJobId++;
        root._jobCallbacks[id] = cb;
        const job = oneshotProcComp.createObject(root, {
            jobId: id,
            slotName: slot || "",
            cmdArgs: args,
            timeoutMs: timeoutMs || 30000
        });
        if (!job) {
            delete root._jobCallbacks[id];
            if (typeof cb === "function")
                cb(1, "", "Failed to spawn process");
            return null;
        }
        if (slot)
            root._activeJobs[slot] = job;
        return job;
    }

    function _finishJob(job, exitCode, outText, errText) {
        const id = job.jobId;
        const slot = job.slotName;
        if (slot && root._activeJobs[slot] === job)
            delete root._activeJobs[slot];
        const cb = root._jobCallbacks[id];
        delete root._jobCallbacks[id];
        if (!job.aborted && typeof cb === "function") {
            try {
                cb(exitCode, outText, errText);
            } catch (e) {
                root.lastError = String(e);
            }
        }
        job.destroy();
    }

    Component {
        id: oneshotProcComp
        Process {
            id: job
            required property int jobId
            property string slotName: ""
            required property var cmdArgs
            property int timeoutMs: 30000
            property bool aborted: false
            property bool outDone: false
            property bool errDone: false
            property bool exited: false
            property bool settled: false
            property int exitCode: -1
            property string outText: ""
            property string errText: ""

            command: cmdArgs
            running: true

            function settle() {
                if (settled)
                    return;
                if (!exited || !outDone || !errDone)
                    return;
                settled = true;
                job.drainTimer.stop();
                job.lifeTimer.stop();
                root._finishJob(job, exitCode, outText, errText);
            }

            stdout: StdioCollector {
                onStreamFinished: {
                    job.outText = text;
                    job.outDone = true;
                    job.settle();
                }
            }
            stderr: StdioCollector {
                onStreamFinished: {
                    job.errText = text;
                    job.errDone = true;
                    job.settle();
                }
            }
            onExited: code => {
                job.exitCode = code;
                job.exited = true;
                job.settle();
                if (!job.settled)
                    job.drainTimer.restart();
            }

            // Страховка на случай, если stdout/stderr не пришлют streamFinished после выхода
            property Timer drainTimer: Timer {
                interval: 250
                repeat: false
                onTriggered: {
                    job.outDone = true;
                    job.errDone = true;
                    job.settle();
                }
            }

            // Страховка от зависания или неудавшегося exec (не даём объекту утечь)
            property Timer lifeTimer: Timer {
                interval: job.timeoutMs
                running: true
                repeat: false
                onTriggered: {
                    if (job.settled)
                        return;
                    job.running = false;
                    job.exited = true;
                    job.outDone = true;
                    job.errDone = true;
                    if (job.exitCode === -1) {
                        job.exitCode = 124;
                        if (!job.errText)
                            job.errText = "Command timed out";
                    }
                    job.settle();
                }
            }
        }
    }

    // --- сериализованная FIFO-очередь мутирующих команд управления ---
    property var _cmdQueue: []
    property bool _cmdRunning: false

    function enqueueCmd(args, opts) {
        if (!args || !args.length)
            return;
        const entry = {
            args: args,
            opts: opts || ({})
        };
        // Схлопываем подряд идущие seek / loop в очереди (при быстром скраббинге или кликах)
        if ((args[0] === "seek" || args[0] === "loop") && root._cmdQueue.length > 0) {
            const last = root._cmdQueue[root._cmdQueue.length - 1];
            if (last && last.args && last.args[0] === args[0]) {
                root._cmdQueue[root._cmdQueue.length - 1] = entry;
                return;
            }
        }
        root._cmdQueue.push(entry);
        root._drainCmdQueue();
    }

    function _drainCmdQueue() {
        if (root._cmdRunning || root._cmdQueue.length === 0)
            return;
        const item = root._cmdQueue.shift();
        root._cmdRunning = true;
        root.spawnJob("", [root.bin].concat(item.args), function(code, outText, errText) {
            const o = item.opts || ({});
            if (code === 0) {
                if (typeof o.onSuccess === "function")
                    o.onSuccess(outText);
                if (o.successToast)
                    root.toast(o.successToast, o.successIcon || "check");
            } else {
                const msg = root.stderrMessage(errText, code, o.errFallback || ("Command failed: " + item.args[0]));
                root.lastError = msg;
                if (typeof o.onError === "function")
                    o.onError(msg, code);
                else if (!o.silentError)
                    root.toast(msg, "error_outline");
            }
            root._cmdRunning = false;
            Qt.callLater(root._drainCmdQueue);
        }, item.opts?.timeoutMs || 20000);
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

    function send(args) {
        root.enqueueCmd(args, { errFallback: "Command failed" });
    }

    function seekTo(seconds) {
        if (seconds === undefined || seconds === null || !isFinite(seconds))
            return;
        const clamped = Math.max(0, Math.round(seconds));
        root.position = clamped;
        root.enqueueCmd(["seek", String(clamped)], {
            errFallback: "Seek failed",
            silentError: false
        });
    }

    function trackLabel(t) { return t ? (t.artists && t.artists.length ? t.artists.join(", ") : "") + (t.title ? (t.artists && t.artists.length ? " — " : "") + t.title : "") : ""; }
    function secs(d) { return d ? (d.secs || 0) + (d.nanos || 0) / 1000000000 : 0; }

    function keyOf(id) {
        if (!id)
            return "";
        if (typeof id === "string")
            return id.trim();
        if (id.track)
            return root.keyOf(id.track);
        if (id.artist)
            return root.keyOf(id.artist);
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
        if (id.artist)
            return root.providerOf(id.artist);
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
        if (id.artist)
            return root.rawIdOf(id.artist);
        if (id.id && typeof id.id === "object")
            return root.rawIdOf(id.id);
        return id.id !== undefined && id.id !== null ? String(id.id) : "";
    }

    function shareUrlFor(item, fallbackKind) {
        if (!item)
            return "";
        const obj = item.track || item.artist || item;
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
                if (qt && root.keyOf(qt) === k && typeof qt.page_url === "string" && qt.page_url.trim().length > 0)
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
        const obj = item.track || item.artist || item;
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

    function sameTrack(a, b) {
        if (!a && !b)
            return true;
        if (!a || !b)
            return false;
        const ta = a.track || a;
        const tb = b.track || b;
        if (root.keyOf(ta) !== root.keyOf(tb))
            return false;
        if ((ta?.title ?? "") !== (tb?.title ?? ""))
            return false;
        if ((ta?.subtitle ?? "") !== (tb?.subtitle ?? ""))
            return false;
        if ((ta?.album ?? "") !== (tb?.album ?? ""))
            return false;
        if ((ta?.album_id ?? "") !== (tb?.album_id ?? ""))
            return false;
        if ((ta?.art_url ?? "") !== (tb?.art_url ?? ""))
            return false;
        if ((ta?.artist_id ?? "") !== (tb?.artist_id ?? ""))
            return false;
        const refsA = ta?.artist_refs;
        const refsB = tb?.artist_refs;
        const refsALen = (refsA && refsA.length !== undefined) ? refsA.length : 0;
        const refsBLen = (refsB && refsB.length !== undefined) ? refsB.length : 0;
        if (refsALen !== refsBLen)
            return false;
        if (refsALen > 0) {
            if ((refsA[0]?.id ?? "") !== (refsB[0]?.id ?? ""))
                return false;
            if ((refsA[0]?.name ?? "") !== (refsB[0]?.name ?? ""))
                return false;
        }
        if ((ta?.page_url ?? "") !== (tb?.page_url ?? ""))
            return false;
        if (Math.round(root.secs(ta?.duration)) !== Math.round(root.secs(tb?.duration)))
            return false;
        if (root.artistsKey(ta?.artists) !== root.artistsKey(tb?.artists))
            return false;
        if ((ta?.track_count ?? -1) !== (tb?.track_count ?? -1))
            return false;
        return true;
    }

    function sameTrackList(a, b) {
        if (!a || !b || a.length !== b.length)
            return false;
        for (let i = 0; i < a.length; ++i) {
            if (!root.sameTrack(a[i], b[i]))
                return false;
        }
        return true;
    }

    function dedupPlaylists(arr) {
        if (!Array.isArray(arr))
            return [];
        const out = [];
        const seen = {};
        for (let i = 0; i < arr.length; ++i) {
            const item = arr[i];
            if (!item)
                continue;
            const k = root.keyOf(item);
            if (k && seen[k])
                continue;
            if (k)
                seen[k] = true;
            out.push(item);
        }
        return out;
    }

    function dedupAppendTracks(existing, incoming) {
        const seen = {};
        const merged = [];
        for (let i = 0; i < existing.length; ++i) {
            const k = root.keyOf(existing[i]);
            if (k)
                seen[k] = true;
            merged.push(existing[i]);
        }
        let added = 0;
        for (let i = 0; i < incoming.length; ++i) {
            const k = root.keyOf(incoming[i]);
            if (k && seen[k])
                continue;
            if (k)
                seen[k] = true;
            merged.push(incoming[i]);
            added++;
        }
        return { merged: merged, added: added };
    }

    function isLocalPlaylist(pl) {
        const prov = root.providerOf(pl);
        const rid = root.rawIdOf(pl);
        return prov === "local" && rid.length > 0 && rid !== "liked";
    }

    function isLikedPlaylistKey(k) {
        return k === "local:liked" || k === "ytmusic:LM" || k === "soundcloud:likes" || k === "soundcloud:liked";
    }

    function isWritablePlaylist(pl) {
        if (!pl)
            return false;
        const prov = root.providerOf(pl);
        const rid = root.rawIdOf(pl);
        if (!prov || !rid)
            return false;
        if (prov === "local")
            return rid !== "liked";
        if (prov === "ytmusic") {
            if (rid === "LM" || rid === "SS"
                    || rid.startsWith("RDEM") || rid.startsWith("RDCLAK")
                    || rid.startsWith("OLAK5uy_") || rid.startsWith("MPREb_"))
                return false;
            return true;
        }
        if (prov === "soundcloud") {
            if (rid === "likes" || rid === "liked")
                return false;
            return true;
        }
        return false;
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

    function clearRecentSearches() {
        root.recentSearches = [];
        historyAdapter.searches = [];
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

    function removeRecentArtist(artistOrKey) {
        const k = root.keyOf(artistOrKey);
        if (!k)
            return;
        const next = root.recentArtists.filter(cur => (cur.provider + ":" + cur.id) !== k);
        root.recentArtists = next;
        historyAdapter.artistsJson = JSON.stringify(next);
    }

    function clearRecentArtists() {
        root.recentArtists = [];
        historyAdapter.artistsJson = "[]";
    }

    FileView {
        id: historyFile
        path: Quickshell.statePath("tmus-history.json")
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

    // --- дисковая персистенция UI-сессии (tmus-session.json) ---
    function _nonNegNumber(val, fallback) {
        return (typeof val === "number" && isFinite(val) && val >= 0) ? val : (fallback || 0);
    }

    function _nonNegInt(val, fallback) {
        return Math.floor(root._nonNegNumber(val, fallback));
    }

    function _slimMeta(meta) {
        if (!meta || typeof meta !== "object")
            return null;
        const out = {};
        if (meta.id !== undefined && meta.id !== null) {
            if (typeof meta.id === "object") {
                out.id = {
                    provider: String(meta.id.provider || ""),
                    id: String(meta.id.id || "")
                };
            } else {
                out.id = String(meta.id);
            }
        }
        const strFields = ["browse_id", "provider", "title", "artist", "kind", "art_url", "page_url", "subtitle"];
        for (let i = 0; i < strFields.length; ++i) {
            const f = strFields[i];
            if (typeof meta[f] === "string" && meta[f].length > 0)
                out[f] = meta[f];
        }
        if (Array.isArray(meta.artists) && meta.artists.length > 0) {
            const arr = [];
            for (let i = 0; i < meta.artists.length && i < 8; ++i)
                arr.push(String(meta.artists[i] ?? ""));
            out.artists = arr;
        } else if (typeof meta.artists === "string" && meta.artists.length > 0) {
            out.artists = meta.artists;
        }
        if (meta.year !== undefined && meta.year !== null && String(meta.year).length > 0)
            out.year = meta.year;
        if (typeof meta.track_count === "number" && isFinite(meta.track_count) && meta.track_count >= 0)
            out.track_count = Math.floor(meta.track_count);
        return out;
    }

    function _slimSubTabState(st) {
        const out = {};
        if (!st || typeof st !== "object")
            return out;
        for (const k in st) {
            const v = st[k];
            if (v && typeof v === "object") {
                out[String(k)] = {
                    cursor: root._nonNegInt(v.cursor, 0),
                    scrollOffset: root._nonNegNumber(v.scrollOffset, 0)
                };
            }
        }
        return out;
    }

    function _slimFrame(f) {
        if (!f || typeof f !== "object")
            return null;
        if (f.type !== "artist" && f.type !== "release" && f.type !== "playlist")
            return null;
        const prov = typeof f.provider === "string" ? f.provider : "";
        const aid = f.artistId !== undefined && f.artistId !== null ? String(f.artistId) : "";
        const key = (typeof f.key === "string" && f.key.length > 0)
            ? f.key
            : ((f.type === "artist" && prov && aid) ? (prov + ":" + aid) : root.keyOf(f.meta));
        if (!key)
            return null;
        return {
            type: f.type,
            key: key,
            provider: prov,
            artistId: aid,
            title: typeof f.title === "string" ? f.title : "",
            meta: root._slimMeta(f.meta),
            artistName: typeof f.artistName === "string" ? f.artistName : "",
            subTab: root._nonNegInt(f.subTab, 0),
            cursor: root._nonNegInt(f.cursor, 0),
            scrollOffset: root._nonNegNumber(f.scrollOffset, 0),
            scFeedKind: f.scFeedKind === "likes" ? "likes" : "reposts",
            releaseKindFilter: (f.releaseKindFilter === "album" || f.releaseKindFilter === "single" || f.releaseKindFilter === "playlist")
                ? f.releaseKindFilter : "all",
            subTabState: root._slimSubTabState(f.subTabState)
        };
    }

    function _normalizeSession(raw) {
        const src = (raw && typeof raw === "object") ? raw : ({});
        const rootTab = (src.rootTab === "foryou" || src.rootTab === "queue" || src.rootTab === "library")
            ? src.rootTab : "queue";
        const searchScope = (src.searchScope === "all" || src.searchScope === "tracks"
            || src.searchScope === "artists" || src.searchScope === "albums" || src.searchScope === "playlists")
            ? src.searchScope : "all";
        const searchZone = src.searchZone === "artists" ? "artists" : "tracks";
        const forYouZone = src.forYouZone === "artists" ? "artists" : "tracks";
        const rc = (src.rootCursors && typeof src.rootCursors === "object") ? src.rootCursors : ({});
        const sm = (src.scrollMemory && typeof src.scrollMemory === "object") ? src.scrollMemory : ({});
        const snap = (src.rootSnapshot && typeof src.rootSnapshot === "object") ? src.rootSnapshot : ({});
        const fyc = (src.forYouCursors && typeof src.forYouCursors === "object") ? src.forYouCursors : ({});
        const fys = (src.forYouScroll && typeof src.forYouScroll === "object") ? src.forYouScroll : ({});

        const stack = [];
        if (Array.isArray(src.viewStack)) {
            const start = Math.max(0, src.viewStack.length - 16);
            for (let i = start; i < src.viewStack.length; ++i) {
                const slim = root._slimFrame(src.viewStack[i]);
                if (slim)
                    stack.push(slim);
            }
        }

        const searchText = typeof src.searchText === "string" ? src.searchText : "";
        const rkFallback = searchText.trim().length > 0 ? "search" : rootTab;
        const rootCursors = {
            queue: root._nonNegInt(rc.queue, 0),
            library: root._nonNegInt(rc.library, 0),
            search: root._nonNegInt(rc.search, 0)
        };
        const scrollMemory = {
            queue: root._nonNegNumber(sm.queue, 0),
            library: root._nonNegNumber(sm.library, 0),
            search: root._nonNegNumber(sm.search, 0),
            searchGrid: root._nonNegNumber(sm.searchGrid, 0)
        };
        return {
            v: 1,
            rootTab: rootTab,
            searchText: searchText,
            searchScope: searchScope,
            searchZone: searchZone,
            artistStripCursor: root._nonNegInt(src.artistStripCursor, 0),
            rootCursors: rootCursors,
            scrollMemory: scrollMemory,
            rootSnapshot: {
                cursor: root._nonNegInt(snap.cursor, rootCursors[rkFallback] ?? 0),
                artistCursor: root._nonNegInt(snap.artistCursor, root._nonNegInt(src.artistStripCursor, 0)),
                searchZone: snap.searchZone === "artists" ? "artists" : searchZone,
                scroll: root._nonNegNumber(snap.scroll, scrollMemory[rkFallback] ?? 0),
                fromSearch: typeof snap.fromSearch === "boolean" ? snap.fromSearch : (searchText.trim().length > 0)
            },
            queueScrollManual: !!src.queueScrollManual,
            queueManualTrackKey: typeof src.queueManualTrackKey === "string" ? src.queueManualTrackKey : "",
            forYouSubTab: Math.max(0, Math.min(2, root._nonNegInt(src.forYouSubTab, 0))),
            forYouDiscover: !!src.forYouDiscover,
            forYouZone: forYouZone,
            forYouArtistCursor: root._nonNegInt(src.forYouArtistCursor, 0),
            forYouCursors: {
                mix: root._nonNegInt(fyc.mix, 0),
                discover: root._nonNegInt(fyc.discover, 0),
                home: root._nonNegInt(fyc.home, 0),
                vault: root._nonNegInt(fyc.vault, 0)
            },
            forYouScroll: {
                mix: root._nonNegNumber(fys.mix, 0),
                discover: root._nonNegNumber(fys.discover, 0),
                home: root._nonNegNumber(fys.home, 0),
                vault: root._nonNegNumber(fys.vault, 0),
                artistsX: root._nonNegNumber(fys.artistsX, 0)
            },
            viewStack: stack
        };
    }

    function _syncLegacySessionScalars(s) {
        if (!s || typeof s !== "object")
            return;
        root.savedSearchText = s.searchText || "";
        root.savedViewStack = Array.isArray(s.viewStack) ? s.viewStack : [];
        root.savedSearchZone = s.searchZone || "tracks";
        const rk = (s.searchText || "").trim().length > 0 && root.savedViewStack.length === 0 ? "search" : s.rootTab;
        root.savedRootCursor = s.rootCursors?.[rk] ?? 0;
        root.savedRootScroll = s.scrollMemory?.[rk] ?? 0;
    }

    function saveSession(obj) {
        const normalized = root._normalizeSession(obj);
        root.savedSession = normalized;
        root._syncLegacySessionScalars(normalized);
        root._sessionDirty = false;
    }

    function flushSessionToDisk() {
        if (typeof TmusRouter !== "undefined" && typeof TmusRouter.flush === "function")
            TmusRouter.flush();
    }

    function _appendResolvedArtistToSession(provider, artistId, name) {
        if (!provider || !artistId)
            return;
        if (typeof TmusRouter !== "undefined" && typeof TmusRouter.pushArtistExternal === "function")
            TmusRouter.pushArtistExternal(provider, artistId, name);
    }

    // Disk persistence for tmus-session.json is now owned solely by TmusRouter.qml (single-writer invariant).
    Connections {
        target: TmusRouter
        function onHydrated() {
            root.sessionLoaded = true;
            root.sessionHydrated();
        }
    }

    function applyState(s) {
        if (!s)
            return;
        const nextTrack = s.track ?? null;
        if (!root.sameTrack(root.track, nextTrack))
            root.track = nextTrack;
        root.position = root.secs(s.position);
        root.duration = root.secs(s.duration) || root.secs(nextTrack ? nextTrack.duration : null);
        root.playing = s.status === "playing";
        if (s.queue_index !== undefined && s.queue_index !== null)
            root.queueIndex = s.queue_index;
        else if (!nextTrack || s.queue_len === 0)
            root.queueIndex = -1;
        if (s.queue_len !== undefined && s.queue_len !== null)
            root.queueLen = s.queue_len;
        if (s.volume !== undefined && s.volume !== null)
            root.volume = s.volume;
        if (s.loop_mode !== undefined && s.loop_mode !== null) {
            const normLoop = root.normalizeLoopMode(s.loop_mode);
            if (root._loopSettledGen >= root._loopGen || normLoop === root.loopMode)
                root.loopMode = normLoop;
        }
        if (s.shuffle !== undefined && s.shuffle !== null)
            root.shuffle = !!s.shuffle;
        root.lastError = s.last_error || "";
    }

    function applyEvent(line) {
        let e = null;
        try { e = JSON.parse(line); } catch (err) { return; }
        if (!e || !e.event)
            return;
        // Любое валидное событие (включая keepalive раз в 2с) подтверждает живой стрим
        eventsWatchdog.restart();
        if (e.event === "keepalive")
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
            const nextTrack = e.track ?? null;
            if (!root.sameTrack(root.track, nextTrack))
                root.track = nextTrack;
            root.position = 0;
            root.duration = root.secs(nextTrack ? nextTrack.duration : null);
            if (e.queue_index !== undefined && e.queue_index !== null)
                root.queueIndex = e.queue_index;
            else if (!nextTrack)
                root.queueIndex = -1;
        } else if (e.event === "queue_changed") {
            if (e.len !== undefined && e.len !== null)
                root.queueLen = e.len;
            if (e.index !== undefined && e.index !== null)
                root.queueIndex = e.index;
            else if (e.len === 0)
                root.queueIndex = -1;
            root.queueVersion++;
            // Держим root.queue актуальной даже при закрытой шторке / другой вкладке
            queueRefreshDebounce.restart();
        } else if (e.event === "rating_changed") {
            root._lastRatingEventTs = Date.now();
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
            const fromRating = (Date.now() - root._lastRatingEventTs) < 4000;
            if (fromRating) {
                root.likedVersion++;
            } else {
                root.playlistsStructureVersion++;
                root.likedVersion++;
            }
            root.libraryVersion++;
        }
    }

    // --- стрим событий (автоперезапуск с обходом 0.0.12 sticky running + watchdog) ---
    function restartEvents() {
        eventsWatchdog.stop();
        events.running = false;
        restart.restart();
    }

    Process {
        id: events
        command: [root.bin, "events"]
        running: true
        stdout: SplitParser { onRead: line => root.applyEvent(line) }
        stderr: StdioCollector {
            onStreamFinished: {
                const msg = (text || "").trim();
                if (msg.length > 0 && !root.streaming)
                    root.lastError = root.stderrMessage(msg, 1, "Event stream disconnected");
            }
        }
        onExited: {
            root.streaming = false;
            eventsWatchdog.stop();
            restart.restart();
        }
    }

    Timer {
        id: restart
        interval: 2000
        repeat: false
        onTriggered: {
            events.running = false;
            Qt.callLater(() => {
                events.running = true;
                eventsWatchdog.restart();
            });
        }
    }

    // Если keepalive/события не приходили 10с (подвис сокет без EOF) — перезапускаем стрим
    Timer {
        id: eventsWatchdog
        interval: 10000
        repeat: false
        running: true
        onTriggered: {
            root.streaming = false;
            root.restartEvents();
        }
    }

    Timer {
        id: queueRefreshDebounce
        interval: 150
        repeat: false
        onTriggered: root.refreshQueue()
    }

    // --- источник каталога (поколение + сериализация setSource + защита от гонки с refreshSource) ---
    property int sourceGen: 0
    property bool sourcePending: false
    property bool _setSourceBusy: false
    property string pendingSetSource: ""
    property bool hasPendingSetSource: false

    function refreshSource() {
        if (root._setSourceBusy || root.hasPendingSetSource) {
            root.sourcePending = true;
            return;
        }
        const gen = root.sourceGen;
        root.spawnJob("source", [root.bin, "source", "--json"], function(code, outText, errText) {
            if (gen !== root.sourceGen)
                return;
            if (code !== 0) {
                root.lastError = root.stderrMessage(errText, code, "Source sync failed");
                return;
            }
            try {
                const v = JSON.parse(outText);
                const p = v && typeof v.provider === "string" ? v.provider : "";
                const next = (p === "ytmusic" || p === "soundcloud") ? p : "";
                const wasInit = root.sourceInitialized;
                const changed = root.source !== next;
                root.sourceInitialized = true;
                root.source = next;
                if (changed && wasInit)
                    root.sourceSwitched(next);
            } catch (e) {
                root.lastError = "source: " + e;
            }
        }, 10000);
    }

    function _runSetSource(arg) {
        root._setSourceBusy = true;
        root.spawnJob("setSource", [root.bin, "source", arg], function(code, outText, errText) {
            if (root.hasPendingSetSource) {
                const nextArg = root.pendingSetSource;
                root.hasPendingSetSource = false;
                root.pendingSetSource = "";
                Qt.callLater(() => root._runSetSource(nextArg));
                return;
            }
            root._setSourceBusy = false;
            if (code !== 0) {
                const msg = root.stderrMessage(errText, code, "Failed to switch source");
                root.lastError = msg;
                root.toast(msg, "error_outline");
                root.sourcePending = false;
                Qt.callLater(root.refreshSource);
                return;
            }
            if (root.sourcePending) {
                root.sourcePending = false;
                Qt.callLater(root.refreshSource);
            }
        }, 10000);
    }

    function setSource(next) {
        const normalized = (next === "ytmusic" || next === "soundcloud") ? next : "";
        if (root.source === normalized && root.sourceInitialized)
            return;
        root.sourceGen++;
        root.cancelSlot("source");
        root.sourceInitialized = true;
        const changed = root.source !== normalized;
        root.source = normalized;
        if (changed)
            root.sourceSwitched(normalized);
        const arg = normalized || "all";
        if (root._setSourceBusy) {
            root.pendingSetSource = arg;
            root.hasPendingSetSource = true;
            return;
        }
        root._runSetSource(arg);
    }

    // ALL -> YTM -> SC -> ALL (порядок как в tmus-tui `c`, YTM первым)
    function cycleSource() {
        const next = root.source === "" ? "ytmusic"
            : root.source === "ytmusic" ? "soundcloud"
            : "";
        root.setSource(next);
    }

    // --- очередь + Queue Power Ops ---
    property int queueGen: 0

    function sameOrderList(a, b) {
        if (!a && !b)
            return true;
        if (!a || !b || a.length !== b.length)
            return false;
        for (let i = 0; i < a.length; ++i) {
            if (a[i] !== b[i])
                return false;
        }
        return true;
    }

    function classifyQueueChange(prev, next, sameOrder) {
        const prevLen = prev ? prev.length : 0;
        const nextLen = next ? next.length : 0;
        if (prevLen === nextLen) {
            let sameKeys = true;
            for (let i = 0; i < prevLen; ++i) {
                if (root.keyOf(prev[i]) !== root.keyOf(next[i])) {
                    sameKeys = false;
                    break;
                }
            }
            if (sameKeys)
                return sameOrder ? "metadataOnly" : "reordered";
            // Проверка на перестановку того же мультимножества треков (queue-move)
            const counts = {};
            for (let i = 0; i < prevLen; ++i) {
                const k = root.keyOf(prev[i]);
                counts[k] = (counts[k] || 0) + 1;
            }
            let sameBag = true;
            for (let i = 0; i < nextLen; ++i) {
                const k = root.keyOf(next[i]);
                if (!counts[k]) {
                    sameBag = false;
                    break;
                }
                counts[k]--;
            }
            return sameBag ? "reordered" : "replaced";
        }
        if (prevLen > 0 && nextLen > prevLen) {
            let prefixMatch = true;
            for (let i = 0; i < prevLen; ++i) {
                if (root.keyOf(prev[i]) !== root.keyOf(next[i])) {
                    prefixMatch = false;
                    break;
                }
            }
            if (prefixMatch)
                return "appendOnly";
        }
        return "replaced";
    }

    function refreshQueue() {
        const gen = ++root.queueGen;
        root.spawnJob("queue", [root.bin, "queue", "--json"], function(code, outText, errText) {
            if (gen !== root.queueGen)
                return;
            if (code !== 0) {
                root.lastError = root.stderrMessage(errText, code, "Queue refresh failed");
                return;
            }
            try {
                const v = JSON.parse(outText);
                const nextTracks = Array.isArray(v?.tracks) ? v.tracks : [];
                const nextOrder = Array.isArray(v?.order) ? v.order : [];
                const tracksSame = root.sameTrackList(root.queue, nextTracks);
                const orderSame = root.sameOrderList(root.queueOrder, nextOrder);
                if (!tracksSame || !orderSame) {
                    const kind = root.classifyQueueChange(root.queue, nextTracks, orderSame);
                    root.queueContentChanged(kind);
                    if (!orderSame)
                        root.queueOrder = nextOrder;
                    if (!tracksSame)
                        root.queue = nextTracks;
                }
                if (v && v.index !== undefined && v.index !== null)
                    root.queueIndex = v.index;
                else if (nextTracks.length === 0)
                    root.queueIndex = -1;
                root.queueLen = nextTracks.length;
            } catch (e) {
                root.lastError = "queue: " + e;
            }
        }, 15000);
    }

    function queueNext(trackOrKey, title) {
        const k = root.keyOf(trackOrKey);
        if (!k)
            return;
        const name = title || (typeof trackOrKey === "object" ? trackOrKey.title : "") || "track";
        root.enqueueCmd(["queue-next", k], {
            successToast: "Playing next: " + name,
            successIcon: "queue_play_next",
            errFallback: "Failed to queue next"
        });
    }

    function queueAppend(trackOrKey, title) {
        const k = root.keyOf(trackOrKey);
        if (!k)
            return;
        const name = title || (typeof trackOrKey === "object" ? trackOrKey.title : "") || "track";
        root.enqueueCmd(["queue-append", k], {
            successToast: "Added to queue: " + name,
            successIcon: "add_to_queue",
            errFallback: "Failed to add to queue"
        });
    }

    function queueRemove(index) {
        if (index === undefined || index === null || index < 0)
            return;
        root.enqueueCmd(["queue-rm", String(index)], {
            errFallback: "Failed to remove from queue"
        });
    }

    function queueMove(from, to) {
        if (from === undefined || to === undefined || from < 0 || to < 0 || from === to)
            return;
        root.enqueueCmd(["queue-move", String(from), String(to)], {
            errFallback: "Failed to reorder queue"
        });
    }

    function queueClear() {
        root.enqueueCmd(["queue-clear"], {
            successToast: "Queue cleared",
            successIcon: "delete_sweep",
            errFallback: "Failed to clear queue"
        });
    }

    function queueSave(title) {
        const t = (title || "").trim();
        if (!t)
            return;
        root.spawnJob("", [root.bin, "queue-save", t], function(code, outText, errText) {
            if (code === 0) {
                root.playlistsStructureVersion++;
                root.libraryVersion++;
                root.refreshLibrary();
                root.refreshUserPlaylists();
                root.toast("Saved playlist: " + t, "playlist_add_check");
            } else {
                root.toast(root.stderrMessage(errText, code, "Failed to save queue"), "error_outline");
            }
        }, 20000);
    }

    function toggleShuffle() {
        const prev = root.shuffle;
        const next = !prev;
        root.shuffle = next;
        root.enqueueCmd(["shuffle", next ? "on" : "off"], {
            successToast: next ? "Shuffle on" : "Shuffle off",
            successIcon: "shuffle",
            errFallback: "Failed to toggle shuffle",
            onError: function(msg) {
                root.shuffle = prev;
                root.toast(msg, "error_outline");
            }
        });
    }

    function normalizeLoopMode(mode) {
        const s = String(mode || "none").trim().toLowerCase();
        if (s === "track" || s === "one")
            return "track";
        if (s === "queue" || s === "playlist" || s === "all")
            return "queue";
        return "none";
    }

    function loopModeLabel(mode) {
        const m = root.normalizeLoopMode(mode !== undefined ? mode : root.loopMode);
        return m === "track" ? "Repeat track" : (m === "queue" ? "Repeat playlist" : "Repeat off");
    }

    function loopModeShort(mode) {
        const m = root.normalizeLoopMode(mode !== undefined ? mode : root.loopMode);
        return m === "track" ? "Track" : (m === "queue" ? "Playlist" : "Off");
    }

    function loopModeIcon(mode) {
        return root.normalizeLoopMode(mode !== undefined ? mode : root.loopMode) === "track" ? "repeat_one" : "repeat";
    }

    function setLoopMode(mode) {
        const prev = root.normalizeLoopMode(root.loopMode);
        const next = root.normalizeLoopMode(mode);
        const gen = ++root._loopGen;
        root.loopMode = next;
        const label = root.loopModeLabel(next);
        root.enqueueCmd(["loop", next], {
            successToast: label,
            successIcon: root.loopModeIcon(next),
            errFallback: "Failed to change repeat mode",
            onSuccess: function() {
                if (gen > root._loopSettledGen)
                    root._loopSettledGen = gen;
            },
            onError: function(msg) {
                if (gen > root._loopSettledGen)
                    root._loopSettledGen = gen;
                if (gen === root._loopGen)
                    root.loopMode = prev;
                root.toast(msg, "error_outline");
            }
        });
    }

    function cycleLoop() {
        const cur = root.normalizeLoopMode(root.loopMode);
        const next = cur === "none" ? "queue"
            : cur === "queue" ? "track"
            : "none";
        root.setLoopMode(next);
    }

    // --- библиотека ---
    property int libraryGen: 0

    function _trackListRefreshSummary(prevTracks, nextTracks) {
        const prev = Array.isArray(prevTracks) ? prevTracks : [];
        const next = Array.isArray(nextTracks) ? nextTracks : [];
        const prevKeys = {};
        for (let i = 0; i < prev.length; ++i) {
            const k = root.keyOf(prev[i]);
            if (k)
                prevKeys[k] = true;
        }
        let newCount = 0;
        for (let i = 0; i < next.length; ++i) {
            const k = root.keyOf(next[i]);
            if (k && !prevKeys[k])
                newCount++;
        }
        const changed = !root.sameTrackList(prev, next);
        let samePrefix = prev.length >= next.length && next.length > 0;
        if (samePrefix) {
            for (let i = 0; i < next.length; ++i) {
                if (!root.sameTrack(prev[i], next[i])) {
                    samePrefix = false;
                    break;
                }
            }
        }
        return { changed: changed, newCount: newCount, samePrefix: samePrefix };
    }

    function refreshLibrary(notify) {
        const isManual = !!notify;
        const gen = ++root.libraryGen;
        const src = root.source;
        const prevLib = root.library ? root.library.slice() : [];
        root.libraryLoading = true;
        root.libraryError = "";
        root.spawnJob("library", [root.bin, "library", "--provider", src || "all", "--json"], function(code, outText, errText) {
            if (gen !== root.libraryGen)
                return;
            root.libraryLoading = false;
            if (src !== root.source)
                return;
            if (code !== 0) {
                const msg = root.stderrMessage(errText, code, "Failed to load library");
                root.libraryError = msg;
                if (isManual)
                    root.toast(msg, "error_outline");
                return;
            }
            try {
                const rawLib = JSON.parse(outText) || [];
                const nextLib = root.dedupPlaylists(rawLib);
                const changed = !root.sameTrackList(prevLib, nextLib);
                if (changed)
                    root.library = nextLib;
                root.libraryError = "";
                if (isManual)
                    root.toast(changed ? "Library updated" : "Library is up to date", changed ? "refresh" : "check");
            } catch (e) {
                root.libraryError = "library: " + e;
                if (isManual)
                    root.toast("Library refresh failed", "error_outline");
            }
        }, 25000);
    }

    // --- Add-to-Playlist CRUD ---
    property int userPlaylistsGen: 0

    function refreshUserPlaylists() {
        const gen = ++root.userPlaylistsGen;
        root.userPlaylistsLoading = true;
        root.userPlaylistsError = "";
        // Всегда запрашиваем --provider all, чтобы фильтр SC не скрывал YTM-плейлисты в пикере
        root.spawnJob("userPlaylists", [root.bin, "library", "--provider", "all", "--json"], function(code, outText, errText) {
            if (gen !== root.userPlaylistsGen)
                return;
            root.userPlaylistsLoading = false;
            if (code !== 0) {
                root.userPlaylistsError = root.stderrMessage(errText, code, "Failed to load playlists");
                return;
            }
            try {
                const v = JSON.parse(outText);
                const raw = Array.isArray(v) ? v : (Array.isArray(v?.playlists) ? v.playlists : []);
                const deduped = root.dedupPlaylists(raw);
                if (!root.sameTrackList(root.userPlaylists, deduped))
                    root.userPlaylists = deduped;
                root.userPlaylistsError = "";
            } catch (e) {
                root.userPlaylistsError = "playlists: " + e;
            }
        }, 25000);
    }

    function addToPlaylist(playlistIdKey, trackOrKey, playlistTitle, refreshAfter) {
        const pl = root.keyOf(playlistIdKey);
        const tk = root.keyOf(trackOrKey);
        if (!pl || !tk)
            return;
        const label = playlistTitle || "playlist";
        root.spawnJob("", [root.bin, "pl", "add", pl, tk], function(code, outText, errText) {
            if (code === 0) {
                root.playlistsStructureVersion++;
                root.libraryVersion++;
                if (refreshAfter) {
                    root.refreshLibrary();
                    root.refreshUserPlaylists();
                }
                if (root.playlistId === pl)
                    root.loadPlaylist(false, true, true);
                if (root.releaseId === pl && root.releaseMeta)
                    root.openRelease(root.releaseMeta, true, false);
                root.toast("Added to " + label, "playlist_add_check");
            } else {
                root.toast(root.stderrMessage(errText, code, "Failed to add to playlist"), "error_outline");
            }
        }, 20000);
    }

    function createPlaylistAndAdd(title, trackOrKey) {
        const t = (title || "").trim();
        if (!t)
            return;
        const tk = root.keyOf(trackOrKey);
        root.spawnJob("", [root.bin, "pl", "new", t, "--json"], function(code, outText, errText) {
            if (code !== 0) {
                root.toast(root.stderrMessage(errText, code, "Failed to create playlist"), "error_outline");
                return;
            }
            let createdKey = "";
            const trimmed = (outText || "").trim();
            if (trimmed.length > 0) {
                try {
                    const v = JSON.parse(trimmed);
                    createdKey = root.keyOf(v?.playlist || v?.id || v);
                } catch (e) {
                    if (trimmed.indexOf(":") > 0)
                        createdKey = trimmed.split(/\r?\n/)[0].trim();
                }
            }
            root.playlistsStructureVersion++;
            root.libraryVersion++;
            if (createdKey && tk) {
                // Обновляем списки ПОСЛЕ добавления трека, чтобы счётчик сразу показал 1
                root.addToPlaylist(createdKey, tk, t, true);
            } else {
                root.refreshLibrary();
                root.refreshUserPlaylists();
                root.toast("Created playlist: " + t, "playlist_add");
            }
        }, 20000);
    }

    function createPlaylist(title) {
        const t = (title || "").trim();
        if (!t)
            return;
        root.spawnJob("", [root.bin, "pl", "new", t, "--json"], function(code, outText, errText) {
            if (code === 0) {
                root.playlistsStructureVersion++;
                root.libraryVersion++;
                root.refreshLibrary();
                root.refreshUserPlaylists();
                root.toast("Created playlist: " + t, "playlist_add");
            } else {
                root.toast(root.stderrMessage(errText, code, "Failed to create playlist"), "error_outline");
            }
        }, 20000);
    }

    function removeFromPlaylist(playlistId, trackOrIndex, label) {
        const pl = root.keyOf(playlistId);
        if (!pl)
            return;
        let args = null;
        if (typeof trackOrIndex === "number" && trackOrIndex >= 0 && root.isLocalPlaylist(pl)) {
            args = [root.bin, "pl", "rm-at", pl, String(Math.floor(trackOrIndex))];
        } else {
            const tk = root.keyOf(trackOrIndex);
            if (!tk)
                return;
            args = [root.bin, "pl", "rm", pl, tk];
        }
        root.spawnJob("", args, function(code, outText, errText) {
            if (code === 0) {
                root.playlistsStructureVersion++;
                root.libraryVersion++;
                root.refreshLibrary();
                root.refreshUserPlaylists();
                if (root.playlistId === pl)
                    root.loadPlaylist(false, true, true);
                if (root.releaseId === pl && root.releaseMeta)
                    root.openRelease(root.releaseMeta, true, false);
                root.toast(label ? ("Removed: " + label) : "Removed from playlist", "playlist_remove");
            } else {
                root.toast(root.stderrMessage(errText, code, "Failed to remove from playlist"), "error_outline");
            }
        }, 20000);
    }

    function renamePlaylist(playlistId, newName) {
        const pl = root.keyOf(playlistId);
        const t = (newName || "").trim();
        if (!pl || !t)
            return;
        root.spawnJob("", [root.bin, "pl", "rename", pl, t], function(code, outText, errText) {
            if (code === 0) {
                root.playlistsStructureVersion++;
                root.libraryVersion++;
                if (root.playlistId === pl)
                    root.playlistTitle = t;
                if (root.releaseId === pl && root.releaseMeta)
                    root.releaseMeta = Object.assign({}, root.releaseMeta, { title: t });
                root.refreshLibrary();
                root.refreshUserPlaylists();
                root.toast("Renamed playlist: " + t, "drive_file_rename_outline");
            } else {
                root.toast(root.stderrMessage(errText, code, "Failed to rename playlist"), "error_outline");
            }
        }, 20000);
    }

    function deletePlaylist(playlistId, label) {
        const pl = root.keyOf(playlistId);
        if (!pl)
            return;
        root.spawnJob("", [root.bin, "pl", "del", pl], function(code, outText, errText) {
            if (code === 0) {
                root.playlistsStructureVersion++;
                root.libraryVersion++;
                if (root.playlistId === pl) {
                    root.playlistId = "";
                    root.playlistTitle = "";
                    root.playlistTracks = [];
                    root.playlistNext = false;
                    root.playlistLoadedAt = 0;
                }
                if (root.releaseId === pl) {
                    root.releaseId = "";
                    root.releaseMeta = null;
                    root.releaseTracks = [];
                    root.releaseNext = false;
                    root.releaseLoadedAt = 0;
                }
                root.refreshLibrary();
                root.refreshUserPlaylists();
                root.toast(label ? ("Deleted playlist: " + label) : "Playlist deleted", "delete");
            } else {
                root.toast(root.stderrMessage(errText, code, "Failed to delete playlist"), "error_outline");
            }
        }, 20000);
    }

    // --- поиск (поколения, отмена устаревших запросов, разделение artists/tracks/albums/playlists) ---
    property int searchGen: 0

    function cancelPendingSearch() {
        root.searchGen++;
        root.cancelSlot("search");
        root.searchLoading = false;
    }

    function clearSearch() {
        root.searchGen++;
        root.cancelSlot("search");
        root.suggestGen++;
        root.cancelSlot("suggest");
        root.query = "";
        root.lastSearchSource = "";
        root.searchArtists = [];
        root.searchTracks = [];
        root.searchAlbums = [];
        root.searchPlaylists = [];
        root.results = [];
        root.suggestQueries = [];
        root.suggestItems = [];
        root.suggestQuery = "";
        root.suggestSource = "";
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
        const src = root.source;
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
        root.resultsKind = effectiveKind;
        root.searchLoading = true;
        root.searchError = "";
        const args = [root.bin, "search", "--json", "--kind", effectiveKind, "--provider", src || "all", trimmed];
        root.spawnJob("search", args, function(code, outText, errText) {
            if (gen !== root.searchGen)
                return;
            if (src !== root.source || trimmed !== root.query) {
                root.searchLoading = false;
                return;
            }
            if (code !== 0) {
                root.searchError = root.stderrMessage(errText, code, "Search failed");
                root.searchLoading = false;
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
                root.searchLoading = false;
                root.searchCompleted(gen, trimmed);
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
                    root.recordSearch(trimmed);
                root.searchLoading = false;
                root.searchCompleted(gen, trimmed);
            } catch (e) {
                root.searchError = "search: " + e;
                root.searchLoading = false;
            }
        }, 25000);
    }

    // --- автодополнение поиска (tmus suggest) ---
    property int suggestGen: 0

    function requestSuggest(q) {
        const trimmed = (q || "").trim();
        if (trimmed.length < 2) {
            root.suggestGen++;
            root.cancelSlot("suggest");
            root.suggestQueries = [];
            root.suggestItems = [];
            root.suggestQuery = "";
            root.suggestSource = "";
            return;
        }
        const gen = ++root.suggestGen;
        const src = root.source;
        root.spawnJob("suggest", [root.bin, "suggest", "--provider", src || "all", "--json", trimmed], function(code, outText, errText) {
            if (gen !== root.suggestGen || src !== root.source)
                return;
            if (code !== 0)
                return;
            try {
                const v = JSON.parse(outText);
                if (Array.isArray(v)) {
                    root.suggestQueries = v.map(x => String(x ?? "")).filter(x => x.length > 0);
                    root.suggestItems = [];
                    root.suggestQuery = trimmed;
                    root.suggestSource = src;
                } else if (v && typeof v === "object") {
                    root.suggestQueries = Array.isArray(v.queries) ? v.queries : [];
                    root.suggestItems = Array.isArray(v.items) ? v.items : [];
                    root.suggestQuery = trimmed;
                    root.suggestSource = src;
                }
            } catch (e) {}
        }, 10000);
    }

    // --- For You: локальный Taste Engine (tmus recommend) ---
    property int recommendGen: 0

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
        root.spawnJob("recommend", args, function(code, outText, errText) {
            if (gen !== root.recommendGen)
                return;
            root.recommendLoading = false;
            if (src !== root.source)
                return;
            if (code !== 0) {
                root.recommendError = root.stderrMessage(errText, code, "Failed to load recommendations");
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
                    root.recommendSource = src;
                    root.recommendError = "";
                } else {
                    root.recommendError = "Invalid recommendations payload";
                }
            } catch (e) {
                root.recommendError = "recommend: " + e;
            }
        }, 30000);
    }

    // --- For You: YTM/SC Home Shelves (tmus home / home-more) ---
    property int homeGen: 0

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
        root.spawnJob("home", args, function(code, outText, errText) {
            if (gen !== root.homeGen)
                return;
            root.homeLoading = false;
            if (src !== root.source)
                return;
            if (code !== 0) {
                root.homeError = root.stderrMessage(errText, code, "Failed to load Home feed");
                return;
            }
            try {
                const v = JSON.parse(outText);
                const shelves = Array.isArray(v) ? v : (Array.isArray(v?.shelves) ? v.shelves : []);
                root.homeShelves = shelves;
                root.homeSource = src;
                root.homeNext = (v && typeof v.next === "string") ? v.next : "";
                root.homeError = "";
            } catch (e) {
                root.homeError = "home: " + e;
            }
        }, 30000);
    }

    function loadMoreHome() {
        if (!root.homeNext || root.homeLoading || root.homeMoreLoading)
            return;
        if (root.homeSource !== root.source)
            return;
        const gen = root.homeGen;
        const src = root.homeSource;
        const cursor = root.homeNext;
        root.homeMoreLoading = true;
        root.homeError = "";
        root.spawnJob("home", [root.bin, "home-more", cursor, "--json"], function(code, outText, errText) {
            if (gen !== root.homeGen)
                return;
            root.homeMoreLoading = false;
            if (src !== root.source)
                return;
            if (code !== 0) {
                root.homeError = root.stderrMessage(errText, code, "Failed to load more Home shelves");
                return;
            }
            try {
                const v = JSON.parse(outText);
                const shelves = Array.isArray(v) ? v : (Array.isArray(v?.shelves) ? v.shelves : []);
                if (shelves.length > 0)
                    root.homeShelves = root.homeShelves.concat(shelves);
                root.homeNext = (v && typeof v.next === "string") ? v.next : "";
                root.homeError = "";
            } catch (e) {
                root.homeError = "home-more: " + e;
            }
        }, 30000);
    }

    // --- оценки (с сериализацией по trackKey, защитой от устаревшего refreshRatings и откатом/тостом при сбое) ---
    property var ratings: ({})           // "prov:id" -> liked | disliked
    property var recentRatings: ({})     // "prov:id" -> { rating, ts }
    property var _rateInFlight: ({})     // "prov:id" -> bool
    property var _rateQueued: ({})       // "prov:id" -> { cliKind, stored, prev, stamp }
    property int ratingsGen: 0

    function ratingOf(id) {
        const k = root.keyOf(id);
        return k ? (root.ratings[k] || "none") : "none";
    }

    function refreshRatings() {
        const gen = ++root.ratingsGen;
        root.spawnJob("ratings", [root.bin, "ratings", "--json"], function(code, outText, errText) {
            if (gen !== root.ratingsGen)
                return;
            if (code !== 0) {
                root.lastError = root.stderrMessage(errText, code, "Failed to load ratings");
                return;
            }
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
            } catch (e) {
                root.lastError = "ratings: " + e;
            }
        }, 15000);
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

    function _dispatchRate(k, req) {
        root._rateInFlight[k] = true;
        root.spawnJob("", [root.bin, "rate", k, req.cliKind], function(code, outText, errText) {
            const queued = root._rateQueued[k];
            if (queued) {
                delete root._rateQueued[k];
                Qt.callLater(() => root._dispatchRate(k, queued));
                return;
            }
            delete root._rateInFlight[k];
            if (code !== 0) {
                const rec = root.recentRatings[k];
                if (rec && rec.ts === req.stamp) {
                    // Демон даже не сохранил локально (rating_changed не приходил) — откатываем
                    delete root.recentRatings[k];
                    root.applyLocalRating(k, req.prev);
                    root.toast(root.stderrMessage(errText, code, "Failed to update rating"), "error_outline");
                } else {
                    // Локальная оценка сохранилась (rating_changed прошёл), но зеркалирование в провайдер упало
                    root.toast(root.stderrMessage(errText, code, "Rating saved locally (sync failed)"), "warning");
                }
                Qt.callLater(root.refreshRatings);
            }
        }, 20000);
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
        const req = { cliKind: cliKind, stored: stored, prev: prev, stamp: stamp };
        if (root._rateInFlight[k]) {
            // Коалесинг быстрых переключений: запоминаем только последнее желаемое состояние
            root._rateQueued[k] = req;
            return;
        }
        root._dispatchRate(k, req);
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

    // --- состав плейлистов библиотеки ---
    property string playlistId: ""
    property string playlistTitle: ""
    property var playlistTracks: []
    property bool playlistNext: false
    property int playlistEmptyPages: 0
    property int playlistLibraryVersion: -1
    property int playlistLikedVersion: -1
    property int playlistStructureVersion: -1
    property int playlistGen: 0
    property bool playlistLoading: false
    property bool playlistRefreshing: false
    property bool playlistLoadingMore: false
    property real playlistLoadedAt: 0
    readonly property int playlistCacheTtlMs: 600000

    function openPlaylist(entry) {
        const nextId = root.keyOf(entry);
        if (!nextId)
            return;
        const isLiked = root.isLikedPlaylistKey(nextId);
        const versionFresh = isLiked
            ? (root.playlistLikedVersion === root.likedVersion)
            : (root.playlistStructureVersion === root.playlistsStructureVersion);
        const freshByTtl = root.playlistLoadedAt > 0
            && (Date.now() - root.playlistLoadedAt) < root.playlistCacheTtlMs;
        const sameId = nextId === root.playlistId;
        const same = sameId
            && root.playlistTracks.length > 0
            && versionFresh
            && freshByTtl
            && !root.playlistError;
        root.playlistId = nextId;
        root.playlistTitle = entry?.title || root.playlistTitle;
        root.playlistError = "";
        // Правило контракта A: openPlaylist() НЕ меняет root.tab (остаётся foryou|queue|library)
        if (same)
            return;
        if (sameId && root.playlistTracks.length > 0) {
            root.loadPlaylist(false, false, true);
            return;
        }
        root.playlistTracks = [];
        root.playlistNext = false;
        root.playlistEmptyPages = 0;
        root.playlistLoadedAt = 0;
        root.loadPlaylist(false, false, false);
    }

    function refreshPlaylist() {
        if (!root.playlistId || root.playlistRefreshing)
            return;
        root.refreshRatings();
        root.loadPlaylist(false, true, root.playlistTracks.length > 0, true);
    }

    function loadMorePlaylist() {
        root.loadPlaylist(true, false, false, false);
    }

    function loadPlaylist(more, forceRefresh, preserveExisting, notify) {
        if (!root.playlistId)
            return;
        const isMore = !!more;
        const isForce = !isMore && !!forceRefresh;
        const isNotify = !isMore && !!notify;
        if (isMore && (!root.playlistNext || root.playlistLoading || root.playlistRefreshing))
            return;
        if (!isMore)
            root.playlistGen++;
        const gen = root.playlistGen;
        const targetId = root.playlistId;
        const prevTracks = !isMore ? (root.playlistTracks ? root.playlistTracks.slice() : []) : [];
        const keepExisting = !isMore && !!preserveExisting && prevTracks.length > 0;
        root.playlistError = "";
        root.playlistLoading = true;
        root.playlistRefreshing = isForce || keepExisting;
        root.playlistLoadingMore = isMore;
        const args = isMore
            ? [root.bin, "library-tracks-more", targetId, "--json"]
            : (isForce
                ? [root.bin, "library-tracks", targetId, "--refresh", "--json"]
                : [root.bin, "library-tracks", targetId, "--json"]);
        root.spawnJob("playlistTracks", args, function(code, outText, errText) {
            if (gen !== root.playlistGen)
                return;
            root.playlistLoading = false;
            root.playlistRefreshing = false;
            root.playlistLoadingMore = false;
            if (targetId !== root.playlistId)
                return;
            if (code !== 0) {
                const msg = root.stderrMessage(errText, code, "Failed to load playlist");
                if (!keepExisting)
                    root.playlistError = msg;
                if (isNotify || keepExisting)
                    root.toast(msg, "error_outline");
                return;
            }
            try {
                const v = JSON.parse(outText);
                if (isMore) {
                    const list = Array.isArray(v?.tracks) ? v.tracks : (Array.isArray(v) ? v : []);
                    if (list.length > 0) {
                        const res = root.dedupAppendTracks(root.playlistTracks, list);
                        if (res.added > 0)
                            root.playlistTracks = res.merged;
                        root.playlistEmptyPages = 0;
                        root.playlistNext = !!v?.next;
                    } else if (v?.next && root.playlistEmptyPages < 2) {
                        // Пустая нетерминальная страница с живым курсором: сразу запрашиваем следующую
                        root.playlistEmptyPages++;
                        root.playlistNext = true;
                        Qt.callLater(() => root.loadPlaylist(true, false, false, false));
                    } else {
                        root.playlistEmptyPages = 0;
                        root.playlistNext = false;
                    }
                } else {
                    const list = Array.isArray(v) ? v : (Array.isArray(v?.tracks) ? v.tracks : []);
                    const summary = root._trackListRefreshSummary(prevTracks, list);
                    if (summary.changed)
                        root.playlistTracks = list;
                    root.playlistEmptyPages = 0;
                    const isLocal = targetId.startsWith("local:") && targetId !== "local:liked";
                    root.playlistNext = Array.isArray(v) ? (list.length > 0 && !isLocal) : !!v?.next;
                    root.playlistLibraryVersion = root.libraryVersion;
                    root.playlistLikedVersion = root.likedVersion;
                    root.playlistStructureVersion = root.playlistsStructureVersion;
                    root.playlistLoadedAt = Date.now();
                    if (isNotify) {
                        if (summary.newCount > 0)
                            root.toast("Updated (+" + summary.newCount + " new)", "refresh");
                        else if (summary.changed && !summary.samePrefix)
                            root.toast("Playlist updated", "refresh");
                        else
                            root.toast("Already up to date", "check");
                    }
                }
                root.playlistError = "";
            } catch (e) {
                const msg = "tracks: " + e;
                if (!keepExisting)
                    root.playlistError = msg;
                if (isNotify || keepExisting)
                    root.toast(msg, "error_outline");
            }
        }, 25000);
    }

    // --- профиль артиста + пагинация + резолв по треку + кросс-провайдер ---
    property int artistGen: 0
    property int artistResolveGen: 0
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
        root.cancelSlot("artistMore");
        if (!sameKey) {
            root.artistFeedGen++;
            root.cancelSlot("artistFeed");
            root.artistFeedTracks = [];
            root.artistFeedKey = "";
            root.artistFeedError = "";
            root.artistFeedLoading = false;
        }
        root.artistOpened(key);

        const cached = root.artistCache[key];
        if (!forceRefresh && cached && (Date.now() - cached.ts) < root.artistCacheTtlMs) {
            root.cancelSlot("artist");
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
        root.spawnJob("artist", args, function(code, outText, errText) {
            if (gen !== root.artistGen)
                return;
            root.artistLoading = false;
            if (key !== root.artistKey)
                return;
            if (code !== 0) {
                root.artistError = root.stderrMessage(errText, code, "Failed to load artist");
                return;
            }
            try {
                const v = JSON.parse(outText);
                const prof = root.normalizeArtistProfile(v, prov, aid, fallbackName || "");
                if (prof) {
                    root.artistProfile = prof;
                    root.putArtistCache(key, prof);
                    root.recordArtist(prof);
                    root.artistError = "";
                } else {
                    root.artistError = "Invalid artist profile";
                }
            } catch (e) {
                root.artistError = "artist: " + e;
            }
        }, 25000);
    }

    function openArtistForTrack(trackOrEntry, persistent) {
        const isPersistent = !!persistent;
        const t = trackOrEntry?.track || trackOrEntry;
        if (!t)
            return false;
        const prov = root.providerOf(t) || root.trackProvider || "";
        // Сканируем ВСЕ artist_refs в поисках первого заполненного id (как Track::primary_artist_id)
        let directId = (typeof t.artist_id === "string" && t.artist_id.length > 0) ? t.artist_id : "";
        let refWithId = null;
        if (Array.isArray(t.artist_refs)) {
            for (let i = 0; i < t.artist_refs.length; ++i) {
                const r = t.artist_refs[i];
                if (r && typeof r.id === "string" && r.id.length > 0) {
                    refWithId = r;
                    if (!directId)
                        directId = r.id;
                    break;
                }
            }
        }
        const ref0 = (Array.isArray(t.artist_refs) && t.artist_refs.length > 0) ? t.artist_refs[0] : null;
        let name = (refWithId && refWithId.name) ? String(refWithId.name)
            : (ref0 && ref0.name ? String(ref0.name) : "");
        if (!name && t.artists) {
            if (typeof t.artists === "string")
                name = t.artists.split(",")[0].trim();
            else if (t.artists.length > 0)
                name = String(t.artists[0] ?? "").trim();
        }

        if (prov && directId) {
            root.artistResolveGen++;
            root.cancelSlot("artistResolve");
            root.artistResolving = false;
            root.openArtist(prov, directId, name, false);
            if (isPersistent && !root.hasActivePersistentView)
                root._appendResolvedArtistToSession(prov, directId, name);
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
        root._runArtistResolve(rgen, args, name, prov, "", isPersistent);
        return true;
    }

    function openArtistOnOtherProvider(artistName, currentProvider, persistent) {
        const isPersistent = !!persistent;
        const name = (artistName || "").trim();
        if (!name)
            return false;
        const other = currentProvider === "ytmusic" ? "soundcloud" : "ytmusic";
        const otherLabel = other === "soundcloud" ? "SoundCloud" : "YouTube Music";
        root.toast("Opening on " + otherLabel + "…", "travel_explore");
        const rgen = ++root.artistResolveGen;
        root.artistResolving = true;
        const args = [root.bin, "artist-resolve", "--name", name, "--provider", other, "--json"];
        root._runArtistResolve(rgen, args, name, other, otherLabel, isPersistent);
        return true;
    }

    function _runArtistResolve(rgen, args, fallbackName, fallbackProv, bridgeLabel, persistent) {
        const isPersistent = !!persistent;
        root.spawnJob("artistResolve", args, function(code, outText, errText) {
            if (rgen !== root.artistResolveGen)
                return;
            root.artistResolving = false;
            if (code !== 0) {
                if (bridgeLabel)
                    root.toast("Not found on " + bridgeLabel, "search_off");
                else
                    root.artistError = root.stderrMessage(errText, code, "Could not resolve artist");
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
                    if (isPersistent && !root.hasActivePersistentView)
                        root._appendResolvedArtistToSession(rProv, rId, rName);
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
        }, 20000);
    }

    function loadMoreArtistTracks() {
        if (!root.artistKey || !root.artistProfile || !root.artistProfile.tracks_next)
            return;
        if (root.artistLoading || root.artistMoreLoading)
            return;
        const gen = root.artistGen;
        const targetKey = root.artistKey;
        root.artistMoreLoading = true;
        root.spawnJob("artistMore", [root.bin, "artist-tracks-more", targetKey, "--json"], function(code, outText, errText) {
            if (gen !== root.artistGen)
                return;
            root.artistMoreLoading = false;
            if (targetKey !== root.artistKey || !root.artistProfile)
                return;
            if (code !== 0) {
                root.artistError = root.stderrMessage(errText, code, "Failed to load more tracks");
                return;
            }
            try {
                const v = JSON.parse(outText);
                const incoming = Array.isArray(v) ? v : (Array.isArray(v?.tracks) ? v.tracks : []);
                const existing = root.artistProfile.top_tracks || [];
                const res = root.dedupAppendTracks(existing, incoming);
                const nextCursor = Array.isArray(v) ? null : (v?.next || null);
                const updated = Object.assign({}, root.artistProfile, {
                    top_tracks: res.merged,
                    tracks_next: nextCursor
                });
                root.artistProfile = updated;
                root.putArtistCache(targetKey, updated);
            } catch (e) {
                root.artistError = "artist-tracks-more: " + e;
            }
        }, 25000);
    }

    function playArtistAll(shuffleMode) {
        const prof = root.artistProfile;
        if (!prof)
            return;
        const plKey = root.keyOf(prof.all_tracks_playlist);
        if (plKey) {
            if (shuffleMode) {
                const prevShuffle = root.shuffle;
                root.shuffle = true;
                root.enqueueCmd(["shuffle", "on"], {
                    errFallback: "Failed to enable shuffle",
                    onError: function(msg) {
                        root.shuffle = prevShuffle;
                        root.toast(msg, "error_outline");
                    }
                });
            }
            root.enqueueCmd(["play-playlist", plKey], { errFallback: "Failed to play artist tracks" });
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
            const prevShuffle = root.shuffle;
            root.shuffle = true;
            root.enqueueCmd(["shuffle", "on"], {
                errFallback: "Failed to enable shuffle",
                onError: function(msg) {
                    root.shuffle = prevShuffle;
                    root.toast(msg, "error_outline");
                }
            });
        }
        root.enqueueCmd(["play-context", ids.join(","), "--start", String(start)], {
            errFallback: "Failed to play artist tracks"
        });
    }

    function startRadio(trackOrKey) {
        const k = root.keyOf(trackOrKey);
        if (!k)
            return;
        const title = (typeof trackOrKey === "object" && trackOrKey.title) ? (": " + trackOrKey.title) : "";
        root.enqueueCmd(["radio", k], {
            successToast: "Radio started" + title,
            successIcon: "radio",
            errFallback: "Failed to start radio"
        });
    }

    // --- SoundCloud Artist Reposts & Likes (tmus artist-feed) ---
    property int artistFeedGen: 0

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
            root.cancelSlot("artistFeed");
            root.artistFeedTracks = cached.tracks;
            root.artistFeedLoading = false;
            return;
        }

        root.artistFeedTracks = [];
        root.artistFeedLoading = true;
        root.spawnJob("artistFeed", [root.bin, "artist-feed", k, "--kind", feedKind, "--json"], function(code, outText, errText) {
            if (gen !== root.artistFeedGen)
                return;
            root.artistFeedLoading = false;
            if (k !== root.artistFeedKey)
                return;
            if (code !== 0) {
                root.artistFeedError = root.stderrMessage(errText, code, "Failed to load artist feed");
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
        }, 25000);
    }

    // --- кросс-провайдерный поиск альтернативного трека (tmus find-alt) ---
    property int altGen: 0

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
        root.spawnJob("alt", [root.bin, "find-alt", tk, "--json"], function(code, outText, errText) {
            if (gen !== root.altGen)
                return;
            root.altLoading = false;
            if (code !== 0) {
                const msg = (errText || "").trim().length > 0
                    ? root.stderrMessage(errText, code, "Search on " + otherLabel + " failed")
                    : ("No match on " + otherLabel);
                root.toast(msg, (errText || "").trim().length > 0 ? "error_outline" : "search_off");
                return;
            }
            try {
                const v = JSON.parse(outText);
                const list = Array.isArray(v) ? v : (Array.isArray(v?.tracks) ? v.tracks : []);
                root.altTracks = list;
                if (list.length === 0)
                    root.toast("No match on " + otherLabel, "search_off");
                root.altFound(t, list);
            } catch (e) {
                root.toast("find-alt: " + e, "error_outline");
            }
        }, 25000);
        return true;
    }

    // --- детали релиза (альбом / EP / сингл / плейлист) ---
    property int releaseGen: 0

    function openRelease(release, force, notify) {
        const nextId = root.keyOf(release);
        if (!nextId)
            return;
        const isForce = !!force;
        const isNotify = !!notify;
        const sameId = nextId === root.releaseId;
        const freshByTtl = root.releaseLoadedAt > 0
            && (Date.now() - root.releaseLoadedAt) < root.playlistCacheTtlMs;
        const isCachedSame = !isForce
            && sameId
            && root.releaseTracks.length > 0
            && freshByTtl
            && !root.releaseError;
        root.releaseMeta = release;
        root.releaseId = nextId;
        root.releaseError = "";
        if (isCachedSame)
            return;
        const gen = ++root.releaseGen;
        const prevTracks = sameId ? (root.releaseTracks ? root.releaseTracks.slice() : []) : [];
        const keepExisting = sameId && prevTracks.length > 0;
        if (!keepExisting) {
            root.releaseTracks = [];
            root.releaseNext = false;
            root.releaseLoadedAt = 0;
        }
        root.releaseLoading = true;
        root.releaseRefreshing = isForce || keepExisting;
        root.releaseMoreLoading = false;
        const args = isForce
            ? [root.bin, "library-tracks", nextId, "--refresh", "--json"]
            : [root.bin, "library-tracks", nextId, "--json"];
        root.spawnJob("release", args, function(code, outText, errText) {
            if (gen !== root.releaseGen)
                return;
            root.releaseLoading = false;
            root.releaseRefreshing = false;
            if (nextId !== root.releaseId)
                return;
            if (code !== 0) {
                const msg = root.stderrMessage(errText, code, "Failed to load release");
                if (!keepExisting)
                    root.releaseError = msg;
                if (isNotify || keepExisting)
                    root.toast(msg, "error_outline");
                return;
            }
            try {
                const v = JSON.parse(outText);
                const list = Array.isArray(v) ? v : (Array.isArray(v?.tracks) ? v.tracks : []);
                const summary = root._trackListRefreshSummary(prevTracks, list);
                if (summary.changed)
                    root.releaseTracks = list;
                const isLocal = nextId.startsWith("local:") && nextId !== "local:liked";
                root.releaseNext = Array.isArray(v) ? (list.length > 0 && !isLocal) : !!v?.next;
                root.releaseLoadedAt = Date.now();
                root.releaseError = "";
                if (isNotify) {
                    if (summary.newCount > 0)
                        root.toast("Updated (+" + summary.newCount + " new)", "refresh");
                    else if (summary.changed && !summary.samePrefix)
                        root.toast("Tracks updated", "refresh");
                    else
                        root.toast("Already up to date", "check");
                }
            } catch (e) {
                const msg = "release: " + e;
                if (!keepExisting)
                    root.releaseError = msg;
                if (isNotify || keepExisting)
                    root.toast(msg, "error_outline");
            }
        }, 25000);
    }

    function refreshRelease() {
        if (!root.releaseId || root.releaseRefreshing)
            return;
        root.refreshRatings();
        root.openRelease(root.releaseMeta || { id: root.releaseId }, true, true);
    }

    function loadMoreReleaseTracks() {
        if (!root.releaseId || !root.releaseNext || root.releaseLoading || root.releaseRefreshing || root.releaseMoreLoading)
            return;
        const gen = root.releaseGen;
        const targetId = root.releaseId;
        root.releaseMoreLoading = true;
        root.releaseError = "";
        root.spawnJob("release", [root.bin, "library-tracks-more", targetId, "--json"], function(code, outText, errText) {
            if (gen !== root.releaseGen)
                return;
            root.releaseMoreLoading = false;
            if (targetId !== root.releaseId)
                return;
            if (code !== 0) {
                root.releaseError = root.stderrMessage(errText, code, "Failed to load more tracks");
                return;
            }
            try {
                const v = JSON.parse(outText);
                const list = Array.isArray(v) ? v : (Array.isArray(v?.tracks) ? v.tracks : []);
                if (list.length > 0) {
                    const res = root.dedupAppendTracks(root.releaseTracks, list);
                    if (res.added > 0)
                        root.releaseTracks = res.merged;
                }
                const isLocal = targetId.startsWith("local:") && targetId !== "local:liked";
                root.releaseNext = Array.isArray(v) ? (list.length > 0 && !isLocal) : !!v?.next;
                root.releaseError = "";
            } catch (e) {
                root.releaseError = "release: " + e;
            }
        }, 25000);
    }

    function playRelease(startTrackId) {
        if (!root.releaseId)
            return;
        const tk = root.keyOf(startTrackId);
        if (tk)
            root.enqueueCmd(["play-playlist", root.releaseId, "--track", tk], { errFallback: "Failed to play release" });
        else
            root.enqueueCmd(["play-playlist", root.releaseId], { errFallback: "Failed to play release" });
    }
}
