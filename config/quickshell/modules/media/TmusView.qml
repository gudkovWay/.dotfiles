import QtQuick
import QtQuick.Controls as QQC
import QtQuick.Effects
import Quickshell
import Quickshell.Widgets
import qs.config
import qs.components
import qs.services
import "tmus"

// Endgame Quickshell Tmus Command-Sheet:
// - 3 Root Tabs: [For You | Queue | Library] (Taste Mix + YTM Home + Vault Gems)
// - Ranger Ctrl+h/j/k/l directional ergonomics + EN/RU physical scancode parity
// - Search Scopes (All | Tracks | Artists | Albums | Playlists), Launchpad, Inline Ghost Autocomplete
// - Deep YTM & SoundCloud Artist Profiles (Reposts & Likes, Cross-Provider Bridge, Releases Filter)
// - Redesigned Ambient Release/Playlist Hero (2x2 cover mosaic / Liked Music badge, zero hollow void)
// - Queue Power Ops (Play Next, Append, Remove, Move, Save, Clear), Add-to-Playlist Sheet, Mini Player, Toast
Item {
    id: root

    property bool active: false
    property bool compact: false
    signal back
    signal typing

    // Exposed to MediaPopout & MediaShade
    readonly property bool inSearchMode: header.searchActiveFocus || localFilterInput.activeFocus || playlistPicker.open
    readonly property bool hasKeyboardFocus: root.activeFocus || header.searchActiveFocus || localFilterInput.activeFocus || playlistPicker.open
    readonly property bool reducedMotion: Theme.speed <= 0 || Settings.motion === "fade"

    readonly property bool typingActive: active && inSearchMode
    onTypingActiveChanged: Sfx.typingIn("tmus", typingActive)
    Component.onDestruction: Sfx.typingIn("tmus", false)

    // --- View Stack & Navigation State ---
    property var viewStack: []
    readonly property int stackDepth: viewStack.length
    readonly property var topFrame: stackDepth > 0 ? viewStack[stackDepth - 1] : null
    readonly property string activeViewType: topFrame ? topFrame.type : "root"

    // Root tab: "foryou" | "queue" | "library"
    property string rootTab: Tmus.tab === "library" ? "library" : (Tmus.tab === "foryou" ? "foryou" : "queue")
    readonly property string query: header.searchText.trim()
    readonly property bool searching: query.length > 0 && stackDepth === 0

    // Search Scope: "all" | "tracks" | "artists" | "albums" | "playlists"
    property string searchScope: "all"
    readonly property var searchArtists: Tmus.searchArtists ?? []
    readonly property var searchTracks: Tmus.searchTracks ?? Tmus.results ?? []
    readonly property var searchAlbums: Tmus.searchAlbums ?? []
    readonly property var searchPlaylists: Tmus.searchPlaylists ?? []

    // Inline local filter (`f` key)
    property bool localFilterOpen: false
    readonly property string localFilterText: localFilterInput.text

    // Root rows with optional local filter (Queue / Library / Search Tracks / Search Playlists)
    readonly property var rawRootRows: {
        if (searching) {
            if (searchScope === "playlists") return searchPlaylists;
            if (searchScope === "artists") return searchArtists;
            if (searchScope === "albums") return searchAlbums;
            return searchTracks;
        }
        if (rootTab === "library") return Tmus.library ?? [];
        if (rootTab === "queue") return Tmus.queue ?? [];
        return [];
    }

    readonly property var rootDisplayRows: {
        const list = rawRootRows ?? [];
        const filterable = stackDepth === 0 && !searching && (rootTab === "queue" || rootTab === "library");
        const q = (localFilterOpen && filterable) ? localFilterText.trim().toLowerCase() : "";
        const out = [];
        for (let i = 0; i < list.length; ++i) {
            const entry = list[i] ?? ({});
            if (q.length > 0) {
                const t = entry.track ? entry.track : entry;
                const hay = (String(t.title || entry.title || "") + " " + String(Array.isArray(t.artists) ? t.artists.join(" ") : (t.artists || ""))).toLowerCase();
                if (!hay.includes(q)) continue;
            }
            out.push({ entry: entry, origIndex: i });
        }
        return out;
    }

    // Focus zone within Search Results (All scope): "artists" | "tracks"
    property string searchZone: "tracks"
    property int artistStripCursor: 0
    property int rootCursor: 0

    // For You tab state
    property int forYouSubTab: 0
    property string forYouZone: "tracks"
    property int forYouArtistCursor: 0
    property int forYouCursor: 0

    // Active pushed-frame cursor / sub-tab
    property int frameCursor: 0
    property int frameSubTab: 0
    property string scFeedKind: "reposts"

    // Saved root snapshot when pushing depth 0 -> 1
    property int savedRootCursor: 0
    property int savedArtistCursor: 0
    property string savedSearchZone: "tracks"
    property real savedRootScroll: 0

    // Scroll & playing tracking (compatible with MediaShade IPC diagnostics)
    property var scrollMemory: ({})
    property bool queueScrollManual: false
    property string queueManualTrackKey: ""
    readonly property string playingTrackKey: Tmus.queueIndex + ":" + Tmus.trackId
    readonly property bool canJumpPlaying: Tmus.queueIndex >= 0 && (Tmus.queue ? Tmus.queue.length > 0 : false)
    readonly property real scrollOffset: rootList.scrollOffset
    readonly property bool playingInView: {
        if (stackDepth > 0 || searching || rootTab !== "queue" || localFilterOpen || !canJumpPlaying || rootList.height <= 0)
            return false;
        const top = rootList.scrollOffset;
        const step = rowHeight + 2;
        const rowTop = Tmus.queueIndex * step;
        const rowBottom = rowTop + rowHeight;
        return rowTop >= top - 2 && rowBottom <= top + rootList.height + 2;
    }

    // Dimensions
    readonly property int rowHeight: compact ? 46 : 52
    readonly property int visibleRows: compact ? 5 : 7
    readonly property int numberWidth: Math.max(22, String(Math.max(1, rawRootRows ? rawRootRows.length : 1)).length * 9 + 4)
    readonly property real baseListHeight: (rowHeight + 2) * visibleRows

    // Mouse hover vs keyboard lock
    property bool mouseActive: false
    property point lastCursor: Qt.point(-1, -1)

    // Context menu & collab picker mode
    property string menuMode: "track" // "track" | "collab" | "alt"
    property var contextTrack: null
    property int contextIndex: -1
    property bool awaitingArtistResolve: false

    implicitHeight: outerCard.implicitHeight

    // --- Public API (called by MediaShade.qml & MediaPopout.qml) ---
    function openSearchMode() {
        closeContextMenu();
        closeLocalFilter();
        root.typing();
        header.focusSearch(true);
    }

    function focusSearch() {
        openSearchMode();
    }

    function openCurrentTrackArtist() {
        closeContextMenu();
        if (Tmus.track) {
            openArtistFromTrack(Tmus.track, false);
        } else if (Players.current?.trackArtist) {
            Tmus.openArtistForTrack({
                artists: [Players.current.trackArtist],
                id: { provider: Tmus.trackProvider || Tmus.source || "ytmusic", id: "" }
            });
        }
    }

    // --- Helpers ---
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

    function hoverRootRow(item, x, y, index) {
        if (!cursorMoved(item, x, y))
            return;
        if (searching && searchScope === "all")
            searchZone = "tracks";
        if (index !== rootCursor && index >= 0 && index < rootDisplayRows.length) {
            rootCursor = index;
            Sfx.play("hoverPop");
        }
    }

    function hoverForYouRow(item, x, y, index) {
        if (!cursorMoved(item, x, y))
            return;
        forYouZone = "tracks";
        if (index !== forYouCursor && index >= 0) {
            forYouCursor = index;
            Sfx.play("hoverPop");
        }
    }

    function hoverFrameItem(item, x, y, index) {
        if (!cursorMoved(item, x, y))
            return;
        if (index !== frameCursor && index >= 0) {
            frameCursor = index;
            Sfx.play("hoverPop");
        }
    }

    function trackOf(entry) {
        return entry && entry.track ? entry.track : (entry ?? ({}));
    }

    function keyOfEntry(entry) {
        const t = trackOf(entry);
        return Tmus.keyOf(t?.id);
    }

    function firstArtistName(track) {
        const a = track?.artists;
        if (!a) return "";
        if (typeof a === "string") return a.split(",")[0].trim();
        if (a.length > 0) return String(a[0] ?? "").trim();
        return "";
    }

    function extractArtistSummary(obj) {
        if (!obj) return null;
        const item = obj.artist ? obj.artist : obj;
        let prov = "";
        let aid = "";
        if (typeof item.provider === "string" && item.provider.length > 0 && typeof item.id === "string" && item.id.length > 0) {
            prov = item.provider;
            aid = item.id;
        } else if (item.id && typeof item.id === "object" && item.id.provider && item.id.id) {
            prov = String(item.id.provider);
            aid = String(item.id.id);
        } else if (typeof item.id === "string" && item.id.indexOf(":") > 0) {
            const idx = item.id.indexOf(":");
            prov = item.id.slice(0, idx);
            aid = item.id.slice(idx + 1);
        }
        if (!prov || !aid) return null;
        return { provider: prov, artistId: aid, name: item.name || "" };
    }

    function distinctArtistRefs(track) {
        if (!track) return [];
        const idObj = track.id;
        const prov = typeof idObj === "string" ? idObj.split(":")[0] : (idObj?.provider ?? "");
        const refs = track.artist_refs;
        const out = [];
        const seen = {};
        if (refs && refs.length > 0) {
            for (let i = 0; i < refs.length; ++i) {
                const r = refs[i];
                if (!r || !r.id) continue;
                const key = prov + ":" + r.id;
                if (seen[key]) continue;
                seen[key] = true;
                out.push({ provider: prov, artistId: String(r.id), name: String(r.name || "") });
            }
        }
        if (out.length === 0 && prov && track.artist_id) {
            out.push({ provider: prov, artistId: String(track.artist_id), name: firstArtistName(track) });
        }
        return out;
    }

    function openArtistFromTrack(track, allowCollabPicker) {
        if (!track) return;
        const refs = distinctArtistRefs(track);
        if (allowCollabPicker && refs.length > 1) {
            openCollabPicker(track, refs);
            return;
        }
        if (refs.length >= 1) {
            pushArtist(refs[0].provider, refs[0].artistId, refs[0].name, false, false);
            return;
        }
        if (typeof Tmus.openArtistForTrack === "function") {
            awaitingArtistResolve = true;
            Tmus.openArtistForTrack(track);
        }
    }

    function openArtistRef(track, refObj) {
        if (!refObj || !refObj.id) {
            openArtistFromTrack(track, false);
            return;
        }
        const idObj = track?.id;
        const prov = typeof idObj === "string" ? idObj.split(":")[0] : (idObj?.provider ?? Tmus.trackProvider ?? "");
        if (prov)
            pushArtist(prov, String(refObj.id), String(refObj.name || ""), false, false);
    }

    function openCollabPicker(track, refs) {
        // When inside an Artist Profile, pre-select the OTHER collaborator at index 0!
        const curKey = activeViewType === "artist" ? (topFrame?.key ?? "") : "";
        const ordered = refs.slice();
        if (curKey.length > 0) {
            ordered.sort((a, b) => {
                const aSame = (a.provider + ":" + a.artistId) === curKey ? 1 : 0;
                const bSame = (b.provider + ":" + b.artistId) === curKey ? 1 : 0;
                return aSame - bSame;
            });
        }
        const items = ordered.map((r, i) => ({
            action: "collab",
            icon: "person",
            text: r.name || "Artist",
            hint: String(i + 1),
            payload: r
        }));
        menuMode = "collab";
        contextTrack = track;
        contextMenu.headerText = "SELECT ARTIST";
        contextMenu.items = items;
        contextMenu.current = 0;
        positionContextMenuAtCursor();
        contextMenu.open = true;
    }

    function openAltTracksPicker(track, matches) {
        const items = matches.slice(0, 6).map((m, i) => ({
            action: "play_alt",
            icon: "play_arrow",
            text: (m.title || "Track") + (m.artists && m.artists.length ? (" — " + m.artists[0]) : ""),
            hint: String(i + 1),
            payload: m
        }));
        menuMode = "alt";
        contextTrack = track;
        contextMenu.headerText = "MATCHES ON OTHER SERVICE";
        contextMenu.items = items;
        contextMenu.current = 0;
        positionContextMenuAtCursor();
        contextMenu.open = true;
    }

    function breadcrumbsList() {
        const out = [];
        if (stackDepth === 0) return out;
        out.push({
            label: query.length > 0
                ? ("Search: " + query)
                : (rootTab === "foryou" ? "For You" : (rootTab === "library" ? "Library" : "Queue")),
            depth: 0
        });
        for (let i = 0; i < viewStack.length; ++i) {
            out.push({
                label: viewStack[i].title || (viewStack[i].type === "artist" ? "Artist" : "Release"),
                depth: i + 1
            });
        }
        return out;
    }

    readonly property string countText: {
        if (stackDepth > 0) return "";
        if (searching) return rawRootRows.length > 0 ? String(rawRootRows.length) : "";
        if (rootTab === "queue") {
            const len = Tmus.queue ? Tmus.queue.length : 0;
            if (!len) return "";
            return Tmus.queueIndex >= 0 ? ((Tmus.queueIndex + 1) + " / " + len) : String(len);
        }
        if (rootTab === "library") {
            const len = Tmus.library ? Tmus.library.length : 0;
            return len > 0 ? String(len) : "";
        }
        return "";
    }

    readonly property var footerHints: {
        if (playlistPicker.open) {
            return [
                { key: "Enter", label: "select" },
                { key: "Ctrl+j/k", label: "move" },
                { key: "Esc", label: "close" }
            ];
        }
        if (localFilterOpen && localFilterInput.activeFocus) {
            return [
                { key: "Enter", label: "list" },
                { key: "Esc", label: "clear filter" }
            ];
        }
        if (inSearchMode) {
            return [
                { key: "Enter", label: "browse" },
                { key: "Ctrl+j/k", label: "move" },
                { key: "Ctrl+l", label: "artist" },
                { key: "Tab", label: "source" },
                { key: "Ctrl+U", label: "clear" },
                { key: "Esc", label: "normal" }
            ];
        }
        if (activeViewType === "artist") {
            return [
                { key: "j/k", label: "move" },
                { key: "Ctrl+l", label: "open" },
                { key: "Ctrl+h", label: "back" },
                { key: "v", label: "SC↔YTM" },
                { key: "y", label: "link" }
            ];
        }
        if (activeViewType === "release" || activeViewType === "playlist") {
            return [
                { key: "j/k", label: "move" },
                { key: "Enter", label: "play" },
                { key: "Ctrl+l", label: "artist" },
                { key: "Ctrl+h", label: "back" },
                { key: "y", label: "link" }
            ];
        }
        if (searching) {
            return [
                { key: "j/k", label: "move" },
                { key: "Enter", label: (searchScope === "artists" || (searchScope === "all" && searchZone === "artists")) ? "artist" : "play" },
                { key: "Ctrl+l", label: "artist" },
                { key: "y", label: "link" },
                { key: "Bksp", label: "clear" },
                { key: "Esc", label: "close" }
            ];
        }
        if (rootTab === "foryou") {
            return [
                { key: "j/k", label: "move" },
                { key: "Enter", label: "play" },
                { key: "Ctrl+l", label: "artist" },
                { key: "1-3", label: "tab" },
                { key: "p", label: "playlist" },
                { key: "y", label: "link" }
            ];
        }
        if (rootTab === "library") {
            return [
                { key: "j/k", label: "move" },
                { key: "Ctrl+l", label: "open" },
                { key: "f", label: "filter" },
                { key: "/", label: "search" },
                { key: "Tab", label: "switch" }
            ];
        }
        return [
            { key: "j/k", label: "move" },
            { key: "Enter", label: "play" },
            { key: "Ctrl+l", label: "artist" },
            { key: "x", label: "rm" },
            { key: "p", label: "playlist" },
            { key: "y", label: "link" }
        ];
    }

    readonly property string footerStatusNote: {
        if (!Tmus.streaming)
            return "tmusd offline — reconnecting…";
        if (Tmus.artistResolving)
            return "Resolving artist…";
        if (Tmus.altLoading)
            return "Searching complementary service…";
        if (activeViewType === "playlist" && Tmus.playlistLoadingMore)
            return "Loading next tracks…";
        if (activeViewType === "release" && Tmus.releaseMoreLoading)
            return "Loading next tracks…";
        if (activeViewType === "artist" && Tmus.artistMoreLoading)
            return "Loading more tracks…";
        return "";
    }

    // --- Session Persistence across MediaShade hide / LazyLoader cool (Bug R7 fixed!) ---
    property bool restoringSession: false

    function persistSessionState() {
        if (restoringSession) return;
        if (Tmus.savedSearchText !== undefined)
            Tmus.savedSearchText = header.searchText;
        if (Tmus.savedViewStack !== undefined) {
            const copy = viewStack.slice();
            if (copy.length > 0) {
                const top = Object.assign({}, copy[copy.length - 1]);
                top.cursor = frameCursor;
                top.subTab = frameSubTab;
                if (top.type === "artist")
                    top.scrollOffset = artistView.currentScrollOffset();
                else
                    top.scrollOffset = releaseView.currentScrollOffset();
                copy[copy.length - 1] = top;
            }
            Tmus.savedViewStack = copy;
        }
        if (Tmus.savedSearchZone !== undefined)
            Tmus.savedSearchZone = searchZone;
        if (Tmus.savedRootCursor !== undefined)
            Tmus.savedRootCursor = rootCursor;
        if (Tmus.savedRootScroll !== undefined && stackDepth === 0)
            Tmus.savedRootScroll = rootList.currentScrollOffset();
    }

    function restoreSessionState() {
        restoringSession = true;
        try {
            const savedText = (Tmus.savedSearchText !== undefined && Tmus.savedSearchText !== null && Tmus.savedSearchText.length > 0)
                ? Tmus.savedSearchText
                : (Tmus.query || "");
            if (header.searchText.length === 0 && savedText.length > 0)
                header.searchText = savedText;
            if (viewStack.length === 0 && Array.isArray(Tmus.savedViewStack) && Tmus.savedViewStack.length > 0) {
                viewStack = Tmus.savedViewStack.slice();
                const top = viewStack[viewStack.length - 1];
                frameSubTab = top.subTab ?? 0;
                frameCursor = top.cursor ?? 0;
                if (top.type === "artist") artistView.restoreScrollOffset(top.scrollOffset ?? 0);
                else releaseView.restoreScrollOffset(top.scrollOffset ?? 0);
            }
            if (Tmus.savedSearchZone)
                searchZone = Tmus.savedSearchZone;
            if (typeof Tmus.savedRootCursor === "number" && Tmus.savedRootCursor > 0)
                rootCursor = Tmus.savedRootCursor;
            if (typeof Tmus.savedRootScroll === "number" && Tmus.savedRootScroll > 0 && stackDepth === 0) {
                savedRootScroll = Tmus.savedRootScroll;
                Qt.callLater(() => {
                    rootList.pendingIndex = -1;
                    rootList.pendingOffset = savedRootScroll;
                    rootList.applyPending();
                });
            }
            clampRootCursors();
            clampFrameCursor();
        } finally {
            restoringSession = false;
        }
    }

    function clearSearchExplicit() {
        searchDebounce.stop();
        suggestDebounce.stop();
        header.searchText = "";
        header.searchExpanded = false;
        searchScope = "all";
        if (typeof Tmus.clearSearch === "function")
            Tmus.clearSearch();
        else
            Tmus.search("");
        if (Tmus.savedSearchText !== undefined)
            Tmus.savedSearchText = "";
        searchZone = "tracks";
        artistStripCursor = 0;
        rootCursor = 0;
        persistSessionState();
        rootList.scheduleRestore();
    }

    function toggleLocalFilter() {
        if (localFilterOpen) {
            closeLocalFilter();
            root.forceActiveFocus();
        } else {
            const supported = (stackDepth === 0 && !searching && (rootTab === "queue" || rootTab === "library"))
                || activeViewType === "release"
                || activeViewType === "playlist"
                || (activeViewType === "artist" && frameSubTab === artistView.tabTracks);
            if (!supported) return;
            localFilterOpen = true;
            localFilterInput.text = "";
            root.typing();
            Qt.callLater(() => {
                if (root.localFilterOpen)
                    localFilterInput.forceActiveFocus();
            });
        }
    }

    function closeLocalFilter() {
        if (!localFilterOpen && localFilterInput.text.length === 0)
            return;
        localFilterOpen = false;
        localFilterInput.text = "";
    }

    Component.onCompleted: restoreSessionState()

    onViewStackChanged: persistSessionState()
    onSearchZoneChanged: persistSessionState()
    onRootCursorChanged: persistSessionState()
    onFrameCursorChanged: if (stackDepth > 0) persistSessionState()
    onFrameSubTabChanged: if (stackDepth > 0) persistSessionState()

    // --- View Transitions & Stack Operations ---
    function animateViewTransition(direction) {
        viewSlideAnim.stop();
        viewFadeAnim.stop();
        if (reducedMotion) {
            viewStage.x = 0;
            viewStage.opacity = 0.25;
            viewFadeAnim.duration = 80;
            viewFadeAnim.start();
        } else {
            viewStage.x = direction > 0 ? 20 : -16;
            viewStage.opacity = 0.0;
            viewSlideAnim.duration = direction > 0 ? 185 : 160;
            viewFadeAnim.duration = direction > 0 ? 170 : 140;
            viewSlideAnim.start();
            viewFadeAnim.start();
        }
    }

    function snapshotCurrentFrame() {
        if (stackDepth === 0) {
            savedRootCursor = rootCursor;
            savedArtistCursor = artistStripCursor;
            savedSearchZone = searchZone;
            savedRootScroll = rootList.currentScrollOffset();
            return;
        }
        const next = viewStack.slice();
        const top = Object.assign({}, next[next.length - 1]);
        top.cursor = frameCursor;
        top.subTab = frameSubTab;
        if (top.type === "artist")
            top.scrollOffset = artistView.currentScrollOffset();
        else
            top.scrollOffset = releaseView.currentScrollOffset();
        next[next.length - 1] = top;
        viewStack = next;
    }

    function pushArtist(provider, artistId, name, forceRefresh, skipFetch) {
        if (!provider || !artistId) return;
        closeContextMenu();
        closeLocalFilter();
        header.searchExpanded = false;
        const key = provider + ":" + artistId;
        if (topFrame && topFrame.type === "artist" && topFrame.key === key) {
            if (!skipFetch && forceRefresh && typeof Tmus.openArtist === "function")
                Tmus.openArtist(provider, artistId, name || topFrame.title, true);
            root.forceActiveFocus();
            return;
        }
        snapshotCurrentFrame();
        const frame = {
            type: "artist",
            key: key,
            provider: provider,
            artistId: String(artistId),
            title: name || "Artist",
            subTab: 0,
            cursor: 0,
            scrollOffset: 0
        };
        frameSubTab = 0;
        frameCursor = 0;
        scFeedKind = "reposts";
        viewStack = viewStack.concat([frame]);
        animateViewTransition(1);
        if (!skipFetch && typeof Tmus.openArtist === "function")
            Tmus.openArtist(provider, String(artistId), name || "", !!forceRefresh);
        root.forceActiveFocus();
    }

    function pushRelease(releaseObj, artistName) {
        if (!releaseObj) return;
        closeContextMenu();
        closeLocalFilter();
        header.searchExpanded = false;
        snapshotCurrentFrame();
        const key = Tmus.keyOf(releaseObj.id);
        const frame = {
            type: "release",
            key: key,
            title: releaseObj.title || "Release",
            meta: releaseObj,
            artistName: artistName || "",
            subTab: 0,
            cursor: 0,
            scrollOffset: 0
        };
        frameSubTab = 0;
        frameCursor = 0;
        viewStack = viewStack.concat([frame]);
        animateViewTransition(1);
        if (typeof Tmus.openRelease === "function")
            Tmus.openRelease(releaseObj);
        else
            Tmus.openPlaylist(releaseObj);
        root.forceActiveFocus();
    }

    function pushPlaylist(entry) {
        if (!entry) return;
        closeContextMenu();
        closeLocalFilter();
        header.searchExpanded = false;
        snapshotCurrentFrame();
        const key = Tmus.keyOf(entry.id);
        const frame = {
            type: "playlist",
            key: key,
            title: entry.title || "Playlist",
            meta: entry,
            artistName: "",
            subTab: 0,
            cursor: 0,
            scrollOffset: 0
        };
        frameSubTab = 0;
        frameCursor = 0;
        viewStack = viewStack.concat([frame]);
        animateViewTransition(1);
        Tmus.openPlaylist(entry);
        root.forceActiveFocus();
    }

    function popToDepth(targetDepth) {
        closeContextMenu();
        closeLocalFilter();
        header.searchExpanded = false;
        if (targetDepth >= stackDepth) return;
        const clamped = Math.max(0, targetDepth);
        viewStack = viewStack.slice(0, clamped);
        animateViewTransition(-1);

        if (clamped === 0) {
            if (Tmus.tab === "tracks")
                Tmus.tab = rootTab;
            rootCursor = savedRootCursor;
            artistStripCursor = savedArtistCursor;
            searchZone = savedSearchZone;
            clampRootCursors();
            Qt.callLater(() => {
                rootList.pendingIndex = -1;
                rootList.pendingOffset = savedRootScroll;
                rootList.applyPending();
            });
        } else {
            const top = viewStack[clamped - 1];
            frameSubTab = top.subTab ?? 0;
            frameCursor = top.cursor ?? 0;
            if (top.type === "artist") {
                if (typeof Tmus.openArtist === "function" && Tmus.artistKey !== top.key)
                    Tmus.openArtist(top.provider, top.artistId, top.title, false);
                artistView.restoreScrollOffset(top.scrollOffset);
            } else if (top.type === "release") {
                if (typeof Tmus.openRelease === "function" && Tmus.releaseId !== top.key)
                    Tmus.openRelease(top.meta);
                releaseView.restoreScrollOffset(top.scrollOffset);
            } else if (top.type === "playlist") {
                if (Tmus.playlistId !== top.key)
                    Tmus.openPlaylist(top.meta);
                releaseView.restoreScrollOffset(top.scrollOffset);
            }
        }
        root.forceActiveFocus();
    }

    function popView() {
        if (stackDepth > 0)
            popToDepth(stackDepth - 1);
    }

    // --- Cursor & Scroll Management ---
    function clampRootCursors() {
        const tLen = rootDisplayRows ? rootDisplayRows.length : 0;
        if (!tLen) rootCursor = 0;
        else rootCursor = Math.max(0, Math.min(tLen - 1, rootCursor));

        const aLen = searchArtists ? searchArtists.length : 0;
        if (!aLen) {
            artistStripCursor = 0;
            if (searchZone === "artists") searchZone = "tracks";
        } else {
            artistStripCursor = Math.max(0, Math.min(aLen - 1, artistStripCursor));
        }

        const fyLen = forYouView.activeTrackCount();
        if (!fyLen) forYouCursor = 0;
        else forYouCursor = Math.max(0, Math.min(fyLen - 1, forYouCursor));
    }

    function currentFrameCount() {
        if (activeViewType === "artist")
            return artistView.itemCountForTab(frameSubTab);
        if (activeViewType === "release" || activeViewType === "playlist")
            return releaseView.visibleCount();
        return 0;
    }

    function clampFrameCursor() {
        const n = currentFrameCount();
        if (n <= 0) frameCursor = 0;
        else frameCursor = Math.max(0, Math.min(n - 1, frameCursor));
    }

    function moveVertical(delta) {
        noteKeyboardNav();
        if (stackDepth === 0) {
            if (!searching && rootTab === "foryou") {
                if (forYouSubTab === 0 && forYouView.artistsForYou.length > 0) {
                    if (forYouZone === "artists") {
                        if (delta > 0 && forYouView.activeTrackCount() > 0) {
                            forYouZone = "tracks";
                            forYouCursor = 0;
                            forYouView.positionAtCursor();
                        }
                        return;
                    }
                    if (delta < 0 && forYouCursor === 0) {
                        forYouZone = "artists";
                        return;
                    }
                }
                const fn = forYouView.activeTrackCount();
                if (fn <= 0) return;
                forYouCursor = Math.max(0, Math.min(fn - 1, forYouCursor + delta));
                forYouView.positionAtCursor();
                return;
            }

            if (searching && searchScope === "all" && searchArtists.length > 0) {
                if (searchZone === "artists") {
                    if (delta > 0 && rootDisplayRows.length > 0) {
                        searchZone = "tracks";
                        rootCursor = 0;
                        rootList.noteUserScroll();
                        rootList.positionViewAtIndex(0, ListView.Contain);
                    }
                    return;
                }
                if (delta < 0 && rootCursor === 0) {
                    searchZone = "artists";
                    return;
                }
            }

            if (searching && (searchScope === "artists" || searchScope === "albums")) {
                const gn = rootDisplayRows.length;
                if (gn <= 0) return;
                const stepG = compact ? delta : delta * 2;
                rootCursor = Math.max(0, Math.min(gn - 1, rootCursor + stepG));
                searchGrid.positionViewAtIndex(rootCursor, GridView.Contain);
                return;
            }

            if (!rootDisplayRows || !rootDisplayRows.length) return;
            // Bug R8 fix: moving cursor in a short queue must mark manual navigation!
            if (!searching && rootTab === "queue") {
                queueScrollManual = true;
                queueManualTrackKey = playingTrackKey;
            }
            const next = Math.max(0, Math.min(rootDisplayRows.length - 1, rootCursor + delta));
            if (next !== rootCursor) {
                rootCursor = next;
                rootList.noteUserScroll();
                rootList.positionViewAtIndex(rootCursor, ListView.Contain);
            }
            return;
        }

        const n = currentFrameCount();
        if (n <= 0) return;
        const isGrid = activeViewType === "artist" && (frameSubTab === artistView.tabReleases || frameSubTab === artistView.tabRelated) && !compact;
        const step = isGrid ? delta * 2 : delta;
        const next = Math.max(0, Math.min(n - 1, frameCursor + step));
        if (next !== frameCursor) {
            frameCursor = next;
            if (activeViewType === "artist") artistView.positionAtCursor();
            else releaseView.positionAtCursor();
        }
    }

    function isHorizontalItemZone() {
        if (stackDepth === 0) {
            if (!searching && rootTab === "foryou" && forYouSubTab === 0 && forYouZone === "artists")
                return true;
            if (searching && searchScope === "all" && searchZone === "artists")
                return true;
            if (searching && (searchScope === "artists" || searchScope === "albums"))
                return true;
            return false;
        }
        if (activeViewType === "artist" && (frameSubTab === artistView.tabReleases || frameSubTab === artistView.tabRelated))
            return true;
        return false;
    }

    function moveHorizontal(delta, isAutoRepeat) {
        noteKeyboardNav();
        if (stackDepth === 0) {
            if (!searching && rootTab === "foryou") {
                if (forYouSubTab === 0 && forYouZone === "artists" && forYouView.artistsForYou.length > 0) {
                    forYouArtistCursor = Math.max(0, Math.min(forYouView.artistsForYou.length - 1, forYouArtistCursor + delta));
                } else if (!isAutoRepeat) {
                    setForYouSubTab((forYouSubTab + delta + 3) % 3);
                }
                return;
            }
            if (searching && searchScope === "all" && searchZone === "artists" && searchArtists.length > 0) {
                artistStripCursor = Math.max(0, Math.min(searchArtists.length - 1, artistStripCursor + delta));
                return;
            }
            if (searching && (searchScope === "artists" || searchScope === "albums") && !compact) {
                const gn = rootDisplayRows.length;
                if (gn > 0) {
                    rootCursor = Math.max(0, Math.min(gn - 1, rootCursor + delta));
                    searchGrid.positionViewAtIndex(rootCursor, GridView.Contain);
                }
            }
            return;
        }
        if (activeViewType === "artist") {
            const isGrid = (frameSubTab === artistView.tabReleases || frameSubTab === artistView.tabRelated) && !compact;
            if (isGrid) {
                const n = currentFrameCount();
                const col = frameCursor % 2;
                if (delta > 0 && col === 0 && frameCursor + 1 < n) {
                    frameCursor += 1;
                    artistView.positionAtCursor();
                    return;
                }
                if (delta < 0 && col === 1) {
                    frameCursor -= 1;
                    artistView.positionAtCursor();
                    return;
                }
            }
            if (!isAutoRepeat)
                setArtistSubTab((frameSubTab + delta + artistView.tabCount) % artistView.tabCount);
        }
    }

    function setForYouSubTab(nextTab) {
        const clamped = Math.max(0, Math.min(2, nextTab));
        forYouSubTab = clamped;
        forYouCursor = 0;
        forYouZone = "tracks";
        if (clamped === 1 && typeof Tmus.refreshHome === "function")
            Tmus.refreshHome(false);
        else if ((clamped === 0 || clamped === 2) && typeof Tmus.refreshRecommend === "function")
            Tmus.refreshRecommend(false);
    }

    function setArtistSubTab(nextTab) {
        const clamped = Math.max(0, Math.min(artistView.tabCount - 1, nextTab));
        if (frameSubTab === clamped) return;
        frameSubTab = clamped;
        frameCursor = 0;
        if (artistView.isSoundCloud && clamped === artistView.tabScFeed && topFrame?.key && typeof Tmus.loadArtistFeed === "function")
            Tmus.loadArtistFeed(topFrame.key, scFeedKind, false);
        clampFrameCursor();
        artistView.positionAtCursor();
    }

    function switchRootTab(target) {
        noteKeyboardNav();
        closeContextMenu();
        closeLocalFilter();
        searchDebounce.stop();
        suggestDebounce.stop();
        if (header.searchText.length > 0 || (Tmus.query && Tmus.query.length > 0)) {
            header.searchText = "";
            if (typeof Tmus.clearSearch === "function") Tmus.clearSearch();
            else Tmus.search("");
        }
        viewStack = [];
        searchScope = "all";
        const order = ["foryou", "queue", "library"];
        const next = target || order[(order.indexOf(rootTab) + 1) % order.length];
        rootTab = next;
        Tmus.tab = next;
        rootCursor = 0;
        persistSessionState();
        root.forceActiveFocus();
        if (root.active) {
            if (next === "foryou") {
                if (forYouSubTab === 1 && typeof Tmus.refreshHome === "function") Tmus.refreshHome(false);
                else if (typeof Tmus.refreshRecommend === "function") Tmus.refreshRecommend(false);
            } else if (next === "library") {
                Tmus.refreshLibrary();
            } else {
                Tmus.refreshQueue();
            }
            rootList.scheduleRestore();
        }
    }

    function jumpToPlaying() {
        if (Tmus.queueIndex < 0) return;
        noteKeyboardNav();
        closeContextMenu();
        closeLocalFilter();
        queueScrollManual = false;
        queueManualTrackKey = playingTrackKey;
        searchDebounce.stop();
        if (header.searchText.length > 0 || (Tmus.query && Tmus.query.length > 0)) {
            header.searchText = "";
            if (typeof Tmus.clearSearch === "function") Tmus.clearSearch();
            else Tmus.search("");
        }
        viewStack = [];
        rootTab = "queue";
        if (Tmus.tab !== "queue") Tmus.tab = "queue";
        rootCursor = Tmus.queueIndex;
        persistSessionState();
        root.forceActiveFocus();
        rootList.scheduleRestore();
    }

    // --- Playback, Ranger Drill-In/Out & Entity Helpers ---
    function playContextList(tracks, startIdx, shuffleMode) {
        const ids = [];
        let start = -1;
        for (let i = 0; i < tracks.length; ++i) {
            const id = keyOfEntry(tracks[i]);
            if (!id) continue;
            if (i === startIdx) start = ids.length;
            ids.push(id);
        }
        if (!ids.length) return;
        if (start < 0) start = Math.min(startIdx, ids.length - 1);
        if (shuffleMode) {
            const randStart = Math.floor(Math.random() * ids.length);
            Quickshell.execDetached(["sh", "-c", '"$1" shuffle on && "$1" play-context "$2" --start "$3"', "sh", Tmus.bin, ids.join(","), String(randStart)]);
        } else {
            Tmus.send(["play-context", ids.join(","), "--start", String(start)]);
        }
    }

    function activateRootItem(displayIdx) {
        if (!searching && rootTab === "foryou") {
            if (forYouSubTab === 0 && forYouZone === "artists") {
                const target = extractArtistSummary(forYouView.artistsForYou[forYouArtistCursor]);
                if (target) pushArtist(target.provider, target.artistId, target.name, false, false);
                return;
            }
            const list = forYouView.activeTrackList();
            if (list.length > 0) playContextList(list, forYouCursor, false);
            return;
        }
        if (searching && searchScope === "all" && searchZone === "artists") {
            const target = extractArtistSummary(searchArtists[artistStripCursor]);
            if (target) pushArtist(target.provider, target.artistId, target.name, false, false);
            return;
        }
        const rowObj = rootDisplayRows[displayIdx];
        if (!rowObj) return;
        const entry = rowObj.entry;
        const origIdx = rowObj.origIndex;

        if (searching) {
            if (searchScope === "artists") {
                const target = extractArtistSummary(entry);
                if (target) pushArtist(target.provider, target.artistId, target.name, false, false);
            } else if (searchScope === "albums") {
                pushRelease(entry, firstArtistName(entry));
            } else if (searchScope === "playlists") {
                pushPlaylist(entry);
            } else {
                playContextList(searchTracks, origIdx, false);
            }
        } else if (rootTab === "library") {
            pushPlaylist(entry);
        } else {
            Tmus.send(["queue-goto", String(origIdx)]);
        }
    }

    function activateFrameItem() {
        if (activeViewType === "artist") {
            const prof = Tmus.artistProfile;
            if (!prof) return;
            if (frameSubTab === artistView.tabTracks) {
                const rowObj = artistView.currentTopTrackRowAt(frameCursor);
                const tracks = prof.top_tracks ?? [];
                if (rowObj && tracks.length > 0)
                    playContextList(tracks, rowObj.origIndex, false);
            } else if (artistView.isSoundCloud && frameSubTab === artistView.tabScFeed) {
                const feed = Tmus.artistFeedTracks ?? [];
                if (feed.length > 0) playContextList(feed, frameCursor, false);
            } else if (frameSubTab === artistView.tabReleases) {
                const rel = artistView.currentReleaseAt(frameCursor);
                if (rel) pushRelease(rel, prof.name || topFrame.title);
            } else if (frameSubTab === artistView.tabRelated) {
                const target = extractArtistSummary((prof.related_artists ?? [])[frameCursor]);
                if (target) pushArtist(target.provider, target.artistId, target.name, false, false);
            }
            return;
        }
        if (activeViewType === "release") {
            const origIdx = releaseView.origIndexAtCursor(frameCursor);
            const tracks = Tmus.releaseTracks ?? [];
            const tr = tracks[origIdx];
            if (!tr) return;
            if (typeof Tmus.playRelease === "function") Tmus.playRelease(Tmus.keyOf(tr.id));
            else playContextList(tracks, origIdx, false);
            return;
        }
        if (activeViewType === "playlist") {
            const origIdx = releaseView.origIndexAtCursor(frameCursor);
            const tracks = Tmus.playlistTracks ?? [];
            const tr = tracks[origIdx];
            if (!tr) return;
            Tmus.send(["play-playlist", Tmus.playlistId, "--track", Tmus.keyOf(tr.id)]);
        }
    }

    // Ranger Ctrl+L drill-in across ALL views!
    function rangerDrillIn() {
        if (stackDepth === 0) {
            if (!searching && rootTab === "foryou") {
                if (forYouSubTab === 0 && forYouZone === "artists") {
                    const target = extractArtistSummary(forYouView.artistsForYou[forYouArtistCursor]);
                    if (target) pushArtist(target.provider, target.artistId, target.name, false, false);
                } else {
                    const tr = forYouView.currentTrackAt(forYouCursor);
                    if (tr) openArtistFromTrack(tr, true);
                }
                return;
            }
            if (searching && searchScope === "all" && searchZone === "artists") {
                const target = extractArtistSummary(searchArtists[artistStripCursor]);
                if (target) pushArtist(target.provider, target.artistId, target.name, false, false);
                return;
            }
            if (searching && (searchScope === "artists" || searchScope === "albums" || searchScope === "playlists")) {
                activateRootItem(rootCursor);
                return;
            }
            if (!searching && rootTab === "library") {
                activateRootItem(rootCursor);
                return;
            }
            const tr = currentTrackForAction();
            if (tr) openArtistFromTrack(tr, true);
            return;
        }

        if (activeViewType === "artist") {
            if (frameSubTab === artistView.tabTracks) {
                const rowObj = artistView.currentTopTrackRowAt(frameCursor);
                const tr = rowObj ? rowObj.track : null;
                if (!tr) return;
                const refs = distinctArtistRefs(tr);
                if (refs.length > 1) {
                    openCollabPicker(tr, refs);
                } else if (tr.album_id) {
                    const prov = tr.id?.provider ?? topFrame?.provider ?? "";
                    pushRelease({ id: { provider: prov, id: tr.album_id }, title: tr.album || "Album", kind: "album", art_url: tr.art_url }, Tmus.artistProfile?.name || topFrame?.title || "");
                }
            } else if (artistView.isSoundCloud && frameSubTab === artistView.tabScFeed) {
                const tr = (Tmus.artistFeedTracks ?? [])[frameCursor];
                if (tr) openArtistFromTrack(tr, true);
            } else {
                activateFrameItem();
            }
            return;
        }

        if (activeViewType === "release" || activeViewType === "playlist") {
            const tr = releaseView.trackAtCursor(frameCursor);
            if (!tr) return;
            const refs = distinctArtistRefs(tr);
            if (refs.length === 1 && stackDepth >= 2 && viewStack[stackDepth - 2].type === "artist" &&
                viewStack[stackDepth - 2].key === (refs[0].provider + ":" + refs[0].artistId)) {
                popView();
                return;
            }
            openArtistFromTrack(tr, true);
        }
    }

    // Ranger Ctrl+H drill-out (safe no-op at root!)
    function rangerDrillOut() {
        if (contextMenu.open) {
            closeContextMenu();
            return;
        }
        if (localFilterOpen) {
            closeLocalFilter();
            root.forceActiveFocus();
            return;
        }
        if (stackDepth > 0)
            popView();
    }

    function currentTrackForAction() {
        if (activeViewType === "artist") {
            if (frameSubTab === artistView.tabTracks) {
                const rowObj = artistView.currentTopTrackRowAt(frameCursor);
                return rowObj ? rowObj.track : null;
            }
            if (artistView.isSoundCloud && frameSubTab === artistView.tabScFeed)
                return (Tmus.artistFeedTracks ?? [])[frameCursor] ?? null;
            return null;
        }
        if (activeViewType === "release" || activeViewType === "playlist")
            return releaseView.trackAtCursor(frameCursor);
        if (!searching && rootTab === "foryou") {
            if (forYouSubTab === 0 && forYouZone === "artists") return null;
            return forYouView.currentTrackAt(forYouCursor);
        }
        if (searching && (searchScope === "artists" || searchScope === "albums" || searchScope === "playlists"))
            return null;
        if (searching && searchScope === "all" && searchZone === "artists")
            return null;
        if (!searching && rootTab === "library")
            return null;
        const rowObj = rootDisplayRows[rootCursor];
        return rowObj ? trackOf(rowObj.entry) : null;
    }

    // Returns { item, kind, label } for `y` (copy link), `Shift+Y` (copy title), `o` (open in browser)
    function currentShareTarget() {
        if (activeViewType === "artist") {
            const prof = Tmus.artistProfile;
            if (frameSubTab === artistView.tabTracks) {
                const tr = artistView.currentTopTrackRowAt(frameCursor)?.track;
                if (tr) return { item: tr, kind: "track", label: Tmus.trackLabel(tr) || tr.title || "" };
            } else if (artistView.isSoundCloud && frameSubTab === artistView.tabScFeed) {
                const tr = (Tmus.artistFeedTracks ?? [])[frameCursor];
                if (tr) return { item: tr, kind: "track", label: Tmus.trackLabel(tr) || tr.title || "" };
            } else if (frameSubTab === artistView.tabReleases) {
                const rel = artistView.currentReleaseAt(frameCursor);
                if (rel) return { item: rel, kind: "release", label: rel.title || "" };
            } else if (frameSubTab === artistView.tabRelated) {
                const sim = (prof?.related_artists ?? [])[frameCursor];
                if (sim) return { item: sim, kind: "artist", label: sim.name || "" };
            }
            if (prof) return { item: prof, kind: "artist", label: prof.name || "" };
            return null;
        }
        if (activeViewType === "release" || activeViewType === "playlist") {
            const tr = releaseView.trackAtCursor(frameCursor);
            if (tr) return { item: tr, kind: "track", label: Tmus.trackLabel(tr) || tr.title || "" };
            const m = topFrame?.meta;
            if (m) return { item: m, kind: activeViewType, label: m.title || "" };
            return null;
        }
        if (!searching && rootTab === "foryou") {
            if (forYouSubTab === 0 && forYouZone === "artists") {
                const raw = forYouView.artistsForYou[forYouArtistCursor];
                const art = raw?.artist || raw;
                if (art) return { item: art, kind: "artist", label: art.name || "" };
            }
            const tr = forYouView.currentTrackAt(forYouCursor);
            if (tr) return { item: tr, kind: "track", label: Tmus.trackLabel(tr) || tr.title || "" };
            return null;
        }
        if (searching && searchScope === "all" && searchZone === "artists") {
            const art = searchArtists[artistStripCursor];
            if (art) return { item: art, kind: "artist", label: art.name || "" };
        }
        const rowObj = rootDisplayRows[rootCursor];
        if (!rowObj) return null;
        const e = rowObj.entry;
        if (searching && searchScope === "artists") return { item: e, kind: "artist", label: e.name || "" };
        if (searching && searchScope === "albums") return { item: e, kind: "release", label: e.title || "" };
        if ((searching && searchScope === "playlists") || (!searching && rootTab === "library"))
            return { item: e, kind: "playlist", label: e.title || "" };
        const tr = trackOf(e);
        return { item: tr, kind: "track", label: Tmus.trackLabel(tr) || tr.title || "" };
    }

    function copyShareLinkFor(item, kind) {
        if (!item) return;
        if (typeof Tmus.copyShareLink === "function") {
            Tmus.copyShareLink(item, kind);
            return;
        }
        const url = item.page_url || item.permalink_url || "";
        if (url) {
            Quickshell.execDetached(["wl-copy", "--", url]);
            toast.show("Copied link", "link");
        }
    }

    function triggerRadioForTrack(track) {
        if (!track) return;
        if (typeof Tmus.startRadio === "function") {
            Tmus.startRadio(track);
            toast.show("Started radio: " + (track.title || ""), "radio");
            return;
        }
        const k = Tmus.keyOf(track.id);
        if (k) {
            Tmus.send(["radio", k]);
            toast.show("Started radio", "radio");
        }
    }

    function triggerArtistRadio() {
        const prof = Tmus.artistProfile;
        if (!prof) return;
        if (prof.radio_seed) {
            if (typeof Tmus.startRadio === "function") Tmus.startRadio(prof.radio_seed);
            else Tmus.send(["radio", Tmus.keyOf(prof.radio_seed)]);
            toast.show("Started artist radio: " + (prof.name || ""), "radio");
            return;
        }
        const first = (prof.top_tracks ?? [])[0];
        if (first) triggerRadioForTrack(first);
    }

    function triggerCrossProvider() {
        if (activeViewType === "artist") {
            const prof = Tmus.artistProfile;
            const prov = prof?.id?.provider ?? topFrame?.provider ?? "";
            if (prof?.name && prov && typeof Tmus.openArtistOnOtherProvider === "function") {
                toast.show("Opening on " + (prov === "ytmusic" ? "SoundCloud" : "YouTube Music") + "…", "swap_horiz");
                Tmus.openArtistOnOtherProvider(prof.name, prov);
            }
            return;
        }
        const tr = currentTrackForAction();
        if (tr && typeof Tmus.findAltOnOtherProvider === "function") {
            toast.show("Finding on other service…", "swap_horiz");
            Tmus.findAltOnOtherProvider(tr);
        }
    }

    function positionContextMenuAtCursor() {
        let targetY = 160;
        if (stackDepth === 0) {
            if (!searching && rootTab === "foryou") {
                targetY = forYouView.cursorVisualY() + header.implicitHeight + 16;
            } else {
                const it = rootList.itemAtIndex(rootCursor);
                if (it) targetY = it.mapToItem(root, 0, it.height).y;
            }
        } else if (activeViewType === "artist") {
            targetY = artistView.cursorVisualY() + header.implicitHeight + 16;
        } else {
            targetY = releaseView.cursorVisualY() + header.implicitHeight + 16;
        }
        const menuH = contextMenu.expectedHeight();
        const clampedX = Math.max(8, root.width - contextMenu.width - 20);
        const flipped = targetY + menuH > root.height - 8;
        contextMenu.flipped = flipped;
        contextMenu.x = clampedX;
        contextMenu.y = flipped ? Math.max(8, targetY - menuH - rowHeight) : Math.min(targetY, Math.max(8, root.height - menuH - 8));
    }

    function openTrackContextMenu(track, idx, localX, localY) {
        if (!track) return;
        menuMode = "track";
        contextTrack = track;
        contextIndex = idx;
        const rating = Tmus.ratingOf(track.id);
        const prov = Tmus.providerOf ? Tmus.providerOf(track) : "";
        const otherLbl = prov === "soundcloud" ? "Find on YTMusic" : "Find on SoundCloud";
        const items = [
            { action: "play", icon: "play_arrow", text: "Play now", hint: "Enter" },
            { action: "next", icon: "queue_play_next", text: "Play next", hint: "⇧Enter" },
            { action: "append", icon: "add_to_queue", text: "Append to queue", hint: "E" }
        ];
        if (activeViewType !== "artist" || distinctArtistRefs(track).length > 1)
            items.push({ action: "artist", icon: "person", text: "Go to artist", hint: "Ctrl+L" });
        items.push({ action: "playlist", icon: "playlist_add", text: "Add to playlist", hint: "P" });
        items.push({ action: "radio", icon: "radio", text: "Start radio", hint: "R" });
        items.push({ action: "alt", icon: "swap_horiz", text: otherLbl, hint: "V" });
        items.push({ action: "like", icon: "favorite", text: rating === "liked" ? "Remove like" : "Like track", hint: "L" });
        items.push({ action: "copy_link", icon: "link", text: "Copy YTM / SC link", hint: "Y" });
        items.push({ action: "open_ext", icon: "open_in_new", text: "Open in browser", hint: "O" });

        contextMenu.headerText = "";
        contextMenu.items = items;
        contextMenu.current = 0;
        if (localX < 0 || localY < 0) {
            positionContextMenuAtCursor();
        } else {
            const menuH = contextMenu.expectedHeight();
            const clampedX = Math.max(8, Math.min(localX, root.width - contextMenu.width - 8));
            const flipped = localY + menuH > root.height - 8;
            contextMenu.flipped = flipped;
            contextMenu.x = clampedX;
            contextMenu.y = flipped ? Math.max(8, localY - menuH) : localY;
        }
        contextMenu.open = true;
    }

    function closeContextMenu() {
        contextMenu.open = false;
    }

    function runContextAction(action, payload) {
        const tr = contextTrack;
        const idx = contextIndex;
        closeContextMenu();
        if (action === "collab" && payload) {
            pushArtist(payload.provider, payload.artistId, payload.name, false, false);
            return;
        }
        if (action === "play_alt" && payload) {
            playContextList([payload], 0, false);
            toast.show("Playing: " + (payload.title || ""), "play_arrow");
            return;
        }
        if (!tr) return;
        if (action === "play") {
            if (stackDepth === 0) activateRootItem(idx);
            else { frameCursor = idx; activateFrameItem(); }
        } else if (action === "next") {
            if (typeof Tmus.queueNext === "function") Tmus.queueNext(tr, tr.title || "");
        } else if (action === "append") {
            if (typeof Tmus.queueAppend === "function") Tmus.queueAppend(tr, tr.title || "");
        } else if (action === "artist") {
            openArtistFromTrack(tr, true);
        } else if (action === "playlist") {
            playlistPicker.openForTrack(tr);
        } else if (action === "radio") {
            triggerRadioForTrack(tr);
        } else if (action === "alt") {
            if (typeof Tmus.findAltOnOtherProvider === "function") Tmus.findAltOnOtherProvider(tr);
        } else if (action === "like") {
            Tmus.toggleLike(tr.id);
        } else if (action === "copy_link") {
            copyShareLinkFor(tr, "track");
        } else if (action === "open_ext") {
            const url = typeof Tmus.shareUrlFor === "function" ? Tmus.shareUrlFor(tr, "track") : (tr.page_url || "");
            if (url && typeof Tmus.openExternal === "function") Tmus.openExternal(url);
        }
    }

    // --- Complete Conflict-Free NORMAL Mode Keyboard Router (local-linux-keyboard-ui, Bugs R1-R10 fixed) ---
    function handleKey(event) {
        if (playlistPicker.open)
            return;
        if (contextMenu.open && contextMenu.handleKey(event))
            return;

        const ctrl = !!(event.modifiers & Qt.ControlModifier);
        const shift = !!(event.modifiers & Qt.ShiftModifier);
        const alt = !!(event.modifiers & Qt.AltModifier);
        const meta = !!(event.modifiers & Qt.MetaModifier);
        const noMod = !ctrl && !alt && !meta;
        const plain = noMod && !shift;
        const scan = event.nativeScanCode;
        const ch = (event.text || "").toLowerCase();

        // Allowlist: Ctrl+Up/Down bubbles to MediaShade volume control
        if (ctrl && !alt && !meta && (event.key === Qt.Key_Up || event.key === Qt.Key_Down)) {
            event.accepted = false;
            return;
        }

        // Alt+1 / Alt+2 / Alt+3: direct root tab switch (For You | Queue | Library)
        if (alt && !ctrl && !meta && !shift && (
            event.key === Qt.Key_1 || scan === 10 ||
            event.key === Qt.Key_2 || scan === 11 ||
            event.key === Qt.Key_3 || scan === 12
        )) {
            if (!event.isAutoRepeat) {
                const target = (event.key === Qt.Key_1 || scan === 10) ? "foryou"
                    : (event.key === Qt.Key_2 || scan === 11) ? "queue" : "library";
                switchRootTab(target);
            }
            event.accepted = true;
            return;
        }

        // Ranger Ctrl+L (scan 46, RU д): drill deeper / open artist / open release!
        if (ctrl && !alt && !meta && !shift && (event.key === Qt.Key_L || scan === 46 || ch === "д")) {
            if (!event.isAutoRepeat)
                rangerDrillIn();
            event.accepted = true;
            return;
        }

        // Ranger Ctrl+H (scan 43, RU р): drill out / close filter / pop view!
        if (ctrl && !alt && !meta && !shift && (event.key === Qt.Key_H || scan === 43 || ch === "р")) {
            if (!event.isAutoRepeat)
                rangerDrillOut();
            event.accepted = true;
            return;
        }

        // Home-row Ctrl+J / Ctrl+K (scans 44/45, hold-repeat): vertical move
        if (ctrl && !alt && !meta && !shift && (event.key === Qt.Key_J || scan === 44 || ch === "о")) {
            moveVertical(1);
            event.accepted = true;
            return;
        }
        if (ctrl && !alt && !meta && !shift && (event.key === Qt.Key_K || scan === 45 || ch === "л")) {
            moveVertical(-1);
            event.accepted = true;
            return;
        }

        // Escape: close local filter -> pop stack -> root.back() (NEVER clears search or cancels in-flight request!)
        if (event.key === Qt.Key_Escape) {
            if (!event.isAutoRepeat) {
                if (localFilterOpen)
                    closeLocalFilter();
                else if (stackDepth > 0)
                    popView();
                else
                    root.back();
            }
            event.accepted = true;
            return;
        }

        // Backspace (plain only, Bug R1): pop 1 view level OR explicitly clear root search
        if (event.key === Qt.Key_Backspace && plain) {
            if (!event.isAutoRepeat) {
                if (stackDepth > 0)
                    popView();
                else if (searching)
                    clearSearchExplicit();
            }
            event.accepted = true;
            return;
        }

        // Seek -5s / +5s: Shift+Left/Right OR [ / ] (scans 34/35, RU х/ъ, hold-repeat)
        if ((noMod && shift && event.key === Qt.Key_Left) ||
            (plain && (event.key === Qt.Key_BracketLeft || scan === 34 || ch === "х"))) {
            Tmus.send(["seek", "-5"]);
            event.accepted = true;
            return;
        }
        if ((noMod && shift && event.key === Qt.Key_Right) ||
            (plain && (event.key === Qt.Key_BracketRight || scan === 35 || ch === "ъ"))) {
            Tmus.send(["seek", "+5"]);
            event.accepted = true;
            return;
        }

        // Queue reorder: Shift+J / Shift+K (scans 44/45 + Shift) on Queue tab!
        if (noMod && shift && stackDepth === 0 && !searching && rootTab === "queue" && !localFilterOpen && (
            event.key === Qt.Key_J || scan === 44 || ch === "о" ||
            event.key === Qt.Key_K || scan === 45 || ch === "л"
        )) {
            if (!event.isAutoRepeat && typeof Tmus.queueMove === "function") {
                const down = event.key === Qt.Key_J || scan === 44 || ch === "о";
                const from = rootCursor;
                const to = Math.max(0, Math.min(rootDisplayRows.length - 1, from + (down ? 1 : -1)));
                if (to !== from) {
                    Tmus.queueMove(from, to);
                    rootCursor = to;
                }
            }
            event.accepted = true;
            return;
        }

        // Vertical navigation (hold-repeat): Down/Up, J/K (plain)
        if ((event.key === Qt.Key_Down && plain) || (plain && (event.key === Qt.Key_J || scan === 44 || ch === "о"))) {
            moveVertical(1);
            event.accepted = true;
            return;
        }
        if ((event.key === Qt.Key_Up && plain) || (plain && (event.key === Qt.Key_K || scan === 45 || ch === "л"))) {
            moveVertical(-1);
            event.accepted = true;
            return;
        }
        if (event.key === Qt.Key_PageDown) {
            moveVertical(visibleRows);
            event.accepted = true;
            return;
        }
        if (event.key === Qt.Key_PageUp) {
            moveVertical(-visibleRows);
            event.accepted = true;
            return;
        }
        if (event.key === Qt.Key_Home && !event.isAutoRepeat) {
            moveVertical(-99999);
            event.accepted = true;
            return;
        }
        if ((event.key === Qt.Key_End || (noMod && shift && (event.key === Qt.Key_G || scan === 42 || ch === "п"))) && !event.isAutoRepeat) {
            moveVertical(99999);
            event.accepted = true;
            return;
        }

        // Horizontal navigation (plain only, Bug R1): Left / Right, plus h/l (scans 43/46, RU р/д) on horizontal strips & 2-col grids
        if (plain && (event.key === Qt.Key_Left || (isHorizontalItemZone() && (event.key === Qt.Key_H || scan === 43 || ch === "р")))) {
            moveHorizontal(-1, event.isAutoRepeat);
            event.accepted = true;
            return;
        }
        if (plain && (event.key === Qt.Key_Right || (isHorizontalItemZone() && (event.key === Qt.Key_L || scan === 46 || ch === "д")))) {
            moveHorizontal(1, event.isAutoRepeat);
            event.accepted = true;
            return;
        }

        // Tab / Shift+Tab: Root (For You <-> Queue <-> Library) | Search (Artists <-> Tracks) | Artist (sub-tabs)
        if (event.key === Qt.Key_Tab || event.key === Qt.Key_Backtab) {
            if (!event.isAutoRepeat) {
                const rev = event.key === Qt.Key_Backtab || shift;
                if (activeViewType === "artist") {
                    setArtistSubTab((frameSubTab + (rev ? artistView.tabCount - 1 : 1)) % artistView.tabCount);
                } else if (stackDepth === 0 && searching) {
                    if (searchScope === "all" && searchArtists.length > 0 && rootDisplayRows.length > 0)
                        searchZone = searchZone === "artists" ? "tracks" : "artists";
                } else if (stackDepth === 0) {
                    const order = ["foryou", "queue", "library"];
                    const idx = order.indexOf(rootTab);
                    switchRootTab(order[(idx + (rev ? 2 : 1)) % 3]);
                }
            }
            event.accepted = true;
            return;
        }

        // 1 / 2 / 3 / 4 (scans 10..13): direct sub-tab jump in Artist Profile or For You
        if (plain && (activeViewType === "artist" || (stackDepth === 0 && !searching && rootTab === "foryou")) && (
            (event.key >= Qt.Key_1 && event.key <= Qt.Key_4) || (scan >= 10 && scan <= 13)
        )) {
            if (!event.isAutoRepeat) {
                const idx = (event.key >= Qt.Key_1 && event.key <= Qt.Key_4) ? (event.key - Qt.Key_1) : (scan - 10);
                if (activeViewType === "artist" && idx < artistView.tabCount)
                    setArtistSubTab(idx);
                else if (stackDepth === 0 && idx < 3)
                    setForYouSubTab(idx);
            }
            event.accepted = true;
            return;
        }

        // Shift+Enter: Play Next! | Plain Enter: Primary Activate (Bug R2 fixed!)
        if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
            if (!event.isAutoRepeat) {
                if (shift && !ctrl && !alt && !meta) {
                    const tr = currentTrackForAction();
                    if (tr && typeof Tmus.queueNext === "function")
                        Tmus.queueNext(tr, tr.title || "");
                } else if (plain) {
                    if (stackDepth === 0) activateRootItem(rootCursor);
                    else activateFrameItem();
                }
            }
            event.accepted = true;
            return;
        }

        // E (scan 26, RU у): Append to Queue!
        if (plain && (event.key === Qt.Key_E || scan === 26 || ch === "у")) {
            if (!event.isAutoRepeat) {
                const tr = currentTrackForAction();
                if (tr && typeof Tmus.queueAppend === "function")
                    Tmus.queueAppend(tr, tr.title || "");
            }
            event.accepted = true;
            return;
        }

        // P (scan 33, RU з): Add to Playlist quick sheet!
        if (plain && (event.key === Qt.Key_P || scan === 33 || ch === "з")) {
            if (!event.isAutoRepeat) {
                const tr = currentTrackForAction();
                if (tr) playlistPicker.openForTrack(tr);
            }
            event.accepted = true;
            return;
        }

        // X (scan 53, RU ч) or Delete: Remove track from Queue
        if (plain && (event.key === Qt.Key_X || scan === 53 || ch === "ч" || event.key === Qt.Key_Delete)) {
            if (!event.isAutoRepeat && stackDepth === 0 && !searching && rootTab === "queue") {
                const rowObj = rootDisplayRows[rootCursor];
                if (rowObj && typeof Tmus.queueRemove === "function")
                    Tmus.queueRemove(rowObj.origIndex);
            }
            event.accepted = true;
            return;
        }

        // A (scan 38, RU ф): Open Artist Profile for selected track (collab picker if multi-artist)
        if (plain && (event.key === Qt.Key_A || scan === 38 || ch === "ф")) {
            if (!event.isAutoRepeat) {
                if (stackDepth === 0 && searching && searchScope === "all" && searchZone === "artists") {
                    activateRootItem(artistStripCursor);
                } else {
                    const tr = currentTrackForAction();
                    if (tr) openArtistFromTrack(tr, true);
                }
            }
            event.accepted = true;
            return;
        }

        // R (scan 27, RU к): Start Radio from selected track or current Artist Profile
        if (plain && (event.key === Qt.Key_R || scan === 27 || ch === "к")) {
            if (!event.isAutoRepeat) {
                const tr = currentTrackForAction();
                if (tr) triggerRadioForTrack(tr);
                else if (activeViewType === "artist") triggerArtistRadio();
            }
            event.accepted = true;
            return;
        }

        // V (scan 55, RU м): Cross-Provider Bridge (YTM <-> SoundCloud)!
        if (plain && (event.key === Qt.Key_V || scan === 55 || ch === "м")) {
            if (!event.isAutoRepeat)
                triggerCrossProvider();
            event.accepted = true;
            return;
        }

        // F (scan 41, RU а, bare !ctrl): Toggle Inline Local Filter!
        if (plain && (event.key === Qt.Key_F || scan === 41 || ch === "а")) {
            if (!event.isAutoRepeat)
                toggleLocalFilter();
            event.accepted = true;
            return;
        }

        // / (scan 61, RU ., plain only — Bug R1!) or Ctrl+F (scan 41, RU а): enter global SEARCH mode
        if ((plain && (event.key === Qt.Key_Slash || scan === 61 || ch === ".")) ||
            (ctrl && !alt && !meta && (event.key === Qt.Key_F || scan === 41 || ch === "а"))) {
            if (!event.isAutoRepeat)
                openSearchMode();
            event.accepted = true;
            return;
        }

        // S (scan 39, RU ы): Toggle Shuffle
        if (plain && (event.key === Qt.Key_S || scan === 39 || ch === "ы")) {
            if (!event.isAutoRepeat && typeof Tmus.toggleShuffle === "function")
                Tmus.toggleShuffle();
            event.accepted = true;
            return;
        }

        // M (scan 58, RU ь): Cycle Loop Mode
        if (plain && (event.key === Qt.Key_M || scan === 58 || ch === "ь")) {
            if (!event.isAutoRepeat && typeof Tmus.cycleLoop === "function")
                Tmus.cycleLoop();
            event.accepted = true;
            return;
        }

        // O (scan 32, RU щ): Open in Browser
        if (plain && (event.key === Qt.Key_O || scan === 32 || ch === "щ")) {
            if (!event.isAutoRepeat) {
                const t = currentShareTarget();
                if (t && typeof Tmus.shareUrlFor === "function" && typeof Tmus.openExternal === "function") {
                    const url = Tmus.shareUrlFor(t.item, t.kind);
                    if (url) Tmus.openExternal(url);
                }
            }
            event.accepted = true;
            return;
        }

        // Y (scan 29, RU н): Copy Direct YTM/SC Shareable Link (#46); Shift+Y: Copy "Artist — Title"
        if (noMod && (event.key === Qt.Key_Y || scan === 29 || ch === "н")) {
            if (!event.isAutoRepeat) {
                const t = currentShareTarget();
                if (t) {
                    if (shift) {
                        if (t.label && typeof Tmus.copyToClipboard === "function")
                            Tmus.copyToClipboard(t.label, "title");
                    } else {
                        copyShareLinkFor(t.item, t.kind);
                    }
                }
            }
            event.accepted = true;
            return;
        }

        // L (scan 46, RU д): Toggle Like (MUST stay Like per local-linux-keyboard-ui)
        if (plain && (event.key === Qt.Key_L || scan === 46 || ch === "д")) {
            if (!event.isAutoRepeat) {
                const tr = currentTrackForAction();
                if (tr) Tmus.toggleLike(tr.id);
            }
            event.accepted = true;
            return;
        }

        // D (scan 40, RU в): Toggle Dislike
        if (plain && (event.key === Qt.Key_D || scan === 40 || ch === "в")) {
            if (!event.isAutoRepeat) {
                const tr = currentTrackForAction();
                if (tr) Tmus.toggleDislike(tr.id);
            }
            event.accepted = true;
            return;
        }

        // C (scan 54, RU с): Cycle catalog provider
        if (plain && (event.key === Qt.Key_C || scan === 54 || ch === "с")) {
            if (!event.isAutoRepeat) {
                searchDebounce.stop();
                Tmus.cycleSource();
            }
            event.accepted = true;
            return;
        }

        // G (scan 42, RU п, lowercase only — Shift+G handled above!): Jump to playing track
        if (plain && (event.key === Qt.Key_G || scan === 42 || ch === "п")) {
            if (!event.isAutoRepeat && canJumpPlaying)
                jumpToPlaying();
            event.accepted = true;
            return;
        }

        // Space: Direct tmus play/pause toggle
        if (event.key === Qt.Key_Space && plain) {
            if (!event.isAutoRepeat)
                Tmus.send(["toggle"]);
            event.accepted = true;
            return;
        }

        // Menu / Shift+F10: Context menu anchored to cursor row Y (Bug R3 fixed!)
        if (event.key === Qt.Key_Menu || (shift && event.key === Qt.Key_F10)) {
            if (!event.isAutoRepeat) {
                const tr = currentTrackForAction();
                if (tr) openTrackContextMenu(tr, stackDepth === 0 ? rootCursor : frameCursor, -1, -1);
            }
            event.accepted = true;
            return;
        }
    }

    Keys.onPressed: event => root.handleKey(event)

    // --- Reactive Sync with Tmus Singleton ---
    onRootDisplayRowsChanged: clampRootCursors()
    onSearchArtistsChanged: clampRootCursors()

    onActiveChanged: {
        resetMouseTracking();
        closeContextMenu();
        if (!active) {
            const pendingQ = header.searchText.trim();
            if (searchDebounce.running || (pendingQ.length > 0 && pendingQ !== (Tmus.query ?? ""))) {
                searchDebounce.stop();
                if (pendingQ.length > 0) Tmus.search(pendingQ);
            } else {
                searchDebounce.stop();
            }
            suggestDebounce.stop();
            persistSessionState();
            rootList.pendingIndex = -1;
            rootList.pendingOffset = -1;
            return;
        }
        restoreSessionState();
        if (queueScrollManual && queueManualTrackKey !== playingTrackKey)
            queueScrollManual = false;
        Tmus.refreshRatings();
        Tmus.refreshSource();
        rootTab = Tmus.tab === "library" ? "library" : (Tmus.tab === "foryou" ? "foryou" : "queue");
        if (stackDepth === 0 && !searching) {
            if (rootTab === "foryou") {
                if (forYouSubTab === 1 && typeof Tmus.refreshHome === "function") Tmus.refreshHome(false);
                else if (typeof Tmus.refreshRecommend === "function") Tmus.refreshRecommend(false);
            } else if (rootTab === "library") {
                Tmus.refreshLibrary();
            } else {
                Tmus.refreshQueue();
            }
            rootList.scheduleRestore();
        }
    }

    onPlayingTrackKeyChanged: {
        if (queueScrollManual && queueManualTrackKey !== playingTrackKey)
            queueScrollManual = false;
        if (active && stackDepth === 0 && !searching && rootTab === "queue" && !rootList.isUserScrolling())
            rootList.scheduleRestore();
    }

    Connections {
        target: Tmus
        ignoreUnknownSignals: true

        function onToastRequested(text, icon) {
            toast.show(text, icon);
        }
        function onAltFound(track, matches) {
            if (matches && matches.length > 0)
                root.openAltTracksPicker(track, matches);
            else
                toast.show("No match found on other service", "search_off");
        }
        function onTabChanged() {
            // Bug R5 fix: never clobber active search results on external tab change!
            if ((Tmus.tab === "queue" || Tmus.tab === "library" || Tmus.tab === "foryou") && root.stackDepth === 0 && !root.searching) {
                root.rootTab = Tmus.tab;
                root.rootCursor = 0;
                root.noteKeyboardNav();
                if (root.active) {
                    if (Tmus.tab === "foryou" && typeof Tmus.refreshRecommend === "function") Tmus.refreshRecommend(false);
                    else if (Tmus.tab === "library") Tmus.refreshLibrary();
                    else if (Tmus.tab === "queue") Tmus.refreshQueue();
                    rootList.scheduleRestore();
                }
            }
        }
        function onSourceChanged() {
            if (!root.active) return;
            searchDebounce.stop();
            root.rootCursor = 0;
            root.artistStripCursor = 0;
            root.noteKeyboardNav();
            if (root.query.length > 0) Tmus.search(root.query);
            else if (root.rootTab === "foryou" && typeof Tmus.refreshRecommend === "function") Tmus.refreshRecommend(false);
            else if (root.rootTab === "library") Tmus.refreshLibrary();
        }
        function onQueueVersionChanged() {
            if (root.active && root.stackDepth === 0 && !root.searching && root.rootTab === "queue")
                Tmus.refreshQueue();
        }
        function onQueueLenChanged() {
            if (root.active && root.stackDepth === 0 && !root.searching && root.rootTab === "queue" && Tmus.queueLen !== (Tmus.queue ? Tmus.queue.length : 0))
                Tmus.refreshQueue();
        }
        function onLibraryVersionChanged() {
            if (root.active && root.rootTab === "library")
                Tmus.refreshLibrary();
        }
        function onOpenArtistRequested(provider, artistId, name) {
            root.awaitingArtistResolve = false;
            root.pushArtist(provider, artistId, name, false, true);
        }
        function onArtistProfileChanged() {
            if (root.topFrame && root.topFrame.type === "artist" && Tmus.artistProfile && Tmus.artistProfile.name) {
                const next = root.viewStack.slice();
                next[next.length - 1] = Object.assign({}, next[next.length - 1], { title: Tmus.artistProfile.name });
                root.viewStack = next;
            }
            root.clampFrameCursor();
        }
        function onReleaseTracksChanged() { root.clampFrameCursor(); }
        function onPlaylistTracksChanged() { root.clampFrameCursor(); }
    }

    // --- Visual Surface: Framed Obsidian Glass Card (!compact) | Flush (compact) ---
    Item {
        id: outerCard

        width: parent.width
        implicitHeight: mainCol.implicitHeight + (root.compact ? 0 : 24)

        RectangularShadow {
            visible: !root.compact
            anchors.fill: cardSurface
            radius: cardSurface.radius
            blur: 48
            spread: 2
            color: "#000000"
            opacity: 0.36
        }

        Rectangle {
            id: cardSurface

            anchors.fill: parent
            radius: root.compact ? 0 : (Theme.radius + 8)
            color: root.compact ? "transparent" : Qt.alpha(Theme.bg, 0.88)
            border.width: root.compact ? 0 : 1
            border.color: root.compact ? "transparent" : Qt.alpha(Theme.text, 0.10)

            // Absorb clicks on gaps/padding/header/footer so DropShade NEVER closes accidentally
            MouseArea {
                anchors.fill: parent
                onClicked: {
                    root.closeContextMenu();
                    root.forceActiveFocus();
                }
            }

            Column {
                id: mainCol

                x: root.compact ? 0 : 14
                y: root.compact ? 0 : 12
                width: parent.width - (root.compact ? 0 : 28)
                spacing: root.compact ? 8 : 9

                // 1. Header: [For You | Queue | Library] OR Breadcrumbs + Source / Queue Toolbar + Collapsible Search Capsule
                TmusHeader {
                    id: header

                    width: parent.width
                    compact: root.compact
                    reducedMotion: root.reducedMotion
                    hasKeyboardFocus: root.hasKeyboardFocus
                    stackDepth: root.stackDepth
                    breadcrumbs: root.breadcrumbsList()
                    activeRootTab: root.rootTab
                    searching: root.searching
                    busy: !!(Tmus.searchLoading || Tmus.artistResolving)
                    source: Tmus.source ?? ""
                    showSourceSwitcher: root.stackDepth === 0 && (root.searching || root.rootTab === "library" || root.rootTab === "foryou")
                    showQueueToolbar: root.stackDepth === 0 && !root.searching && root.rootTab === "queue"
                    shuffleOn: !!Tmus.shuffle
                    loopMode: Tmus.loopMode ?? "none"
                    canJumpPlaying: root.canJumpPlaying
                    playingInView: root.playingInView
                    countText: root.countText
                    ghostSuggestion: (Tmus.suggestQueries && Tmus.suggestQueries.length > 0) ? String(Tmus.suggestQueries[0]) : ""
                    placeholderText: "Search tracks, artists, albums…  ( / )"

                    onRootTabSelected: tabName => root.switchRootTab(tabName)
                    onPopOne: root.popView()
                    onPopToDepth: depth => root.popToDepth(depth)
                    onSourceSelected: src => {
                        searchDebounce.stop();
                        Tmus.setSource(src);
                    }
                    onSourceCycled: {
                        searchDebounce.stop();
                        Tmus.cycleSource();
                    }
                    onJumpPlayingClicked: root.jumpToPlaying()
                    onCloseClicked: root.back()
                    onExpandSearchClicked: root.openSearchMode()
                    onShuffleClicked: if (typeof Tmus.toggleShuffle === "function") Tmus.toggleShuffle()
                    onLoopClicked: if (typeof Tmus.cycleLoop === "function") Tmus.cycleLoop()
                    onSaveQueueClicked: playlistPicker.openForQueueSave()
                    onClearQueueClicked: if (typeof Tmus.queueClear === "function") Tmus.queueClear()

                    onSearchFocusEntered: {
                        root.closeContextMenu();
                        root.closeLocalFilter();
                        root.typing();
                    }
                    onSearchEdited: txt => {
                        const q = (txt || "").trim();
                        if (Tmus.savedSearchText !== undefined)
                            Tmus.savedSearchText = txt || "";
                        if (!q.length) {
                            root.clearSearchExplicit();
                        } else {
                            if (root.stackDepth > 0)
                                root.viewStack = [];
                            searchDebounce.restart();
                            if (q.length >= 2) suggestDebounce.restart();
                            else if (typeof Tmus.requestSuggest === "function") Tmus.requestSuggest("");
                        }
                    }
                    onCommitSearch: {
                        searchDebounce.stop();
                        suggestDebounce.stop();
                        const q = header.searchText.trim();
                        if (q.length > 0) {
                            if (root.stackDepth > 0) root.viewStack = [];
                            if (q !== (Tmus.query ?? "")) Tmus.search(q);
                            root.searchZone = root.searchArtists.length > 0 ? "artists" : "tracks";
                            root.artistStripCursor = 0;
                            root.rootCursor = 0;
                        }
                        root.persistSessionState();
                        root.forceActiveFocus();
                    }
                    onQuickPlayFirst: {
                        const q = header.searchText.trim();
                        if (!Tmus.searchLoading && root.searchTracks.length > 0 && q.length > 0 && q === (Tmus.query ?? "")) {
                            root.searchZone = "tracks";
                            root.rootCursor = 0;
                            root.playContextList(root.searchTracks, 0, false);
                            root.forceActiveFocus();
                        }
                    }
                    onExitSearch: {
                        const q = header.searchText.trim();
                        if (searchDebounce.running || (q.length > 0 && q !== (Tmus.query ?? ""))) {
                            searchDebounce.stop();
                            if (q.length > 0) Tmus.search(q);
                        }
                        root.persistSessionState();
                        root.forceActiveFocus();
                    }
                    onMoveIntoResults: {
                        searchDebounce.stop();
                        const q = header.searchText.trim();
                        if (q.length > 0 && q !== (Tmus.query ?? "")) Tmus.search(q);
                        if (q.length > 0 && root.stackDepth > 0) root.viewStack = [];
                        root.searchZone = (q.length > 0 && root.searchArtists.length > 0) ? "artists" : "tracks";
                        root.artistStripCursor = 0;
                        root.rootCursor = 0;
                        root.persistSessionState();
                        root.forceActiveFocus();
                    }
                    onClearSearch: root.clearSearchExplicit()
                    onCtrlDrillIn: {
                        // Ranger Ctrl+L right from SEARCH mode!
                        const q = header.searchText.trim();
                        if (searchDebounce.running || (q.length > 0 && q !== (Tmus.query ?? ""))) {
                            searchDebounce.stop();
                            if (q.length > 0) Tmus.search(q);
                            root.forceActiveFocus();
                            return;
                        }
                        root.forceActiveFocus();
                        if (!Tmus.searchLoading)
                            root.rangerDrillIn();
                    }
                    onCtrlDrillOut: {
                        // Ranger Ctrl+H from SEARCH mode: blur -> NORMAL (or pop stack)
                        const q = header.searchText.trim();
                        if (searchDebounce.running || (q.length > 0 && q !== (Tmus.query ?? ""))) {
                            searchDebounce.stop();
                            if (q.length > 0) Tmus.search(q);
                        }
                        root.persistSessionState();
                        root.forceActiveFocus();
                        if (root.stackDepth > 0)
                            root.popView();
                    }
                    onCtrlMoveVertical: delta => root.moveVertical(delta)
                }

                // Inline Local Filter Bar (`f` key)
                Rectangle {
                    id: localFilterBar

                    visible: root.localFilterOpen
                    width: parent.width
                    height: visible ? 32 : 0
                    radius: 8
                    color: Qt.alpha(Theme.surface, 0.92)
                    border.width: 1
                    border.color: localFilterInput.activeFocus ? Qt.alpha(Theme.accent, 0.62) : Qt.alpha(Theme.text, 0.12)

                    Icon {
                        id: lfIcon
                        x: 9
                        anchors.verticalCenter: parent.verticalCenter
                        text: "filter_list"
                        font.pixelSize: 15
                        color: Theme.accent
                    }

                    TextInput {
                        id: localFilterInput
                        anchors.left: lfIcon.right
                        anchors.leftMargin: 7
                        anchors.right: lfClose.left
                        anchors.rightMargin: 6
                        anchors.verticalCenter: parent.verticalCenter
                        height: parent.height
                        verticalAlignment: TextInput.AlignVCenter
                        color: Theme.text
                        font.family: Theme.font
                        font.pixelSize: 12
                        selectByMouse: true
                        clip: true

                        Keys.onPressed: event => {
                            const ctrl = !!(event.modifiers & Qt.ControlModifier);
                            const scan = event.nativeScanCode;
                            if (event.key === Qt.Key_Escape || (ctrl && (event.key === Qt.Key_H || scan === 43))) {
                                if (!event.isAutoRepeat) {
                                    root.closeLocalFilter();
                                    root.forceActiveFocus();
                                }
                                event.accepted = true;
                                return;
                            }
                            if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Down) {
                                root.forceActiveFocus();
                                event.accepted = true;
                                return;
                            }
                            if (ctrl && (event.key === Qt.Key_J || scan === 44)) {
                                root.moveVertical(1);
                                event.accepted = true;
                                return;
                            }
                            if (ctrl && (event.key === Qt.Key_K || scan === 45)) {
                                root.moveVertical(-1);
                                event.accepted = true;
                                return;
                            }
                        }

                        Label {
                            anchors.verticalCenter: parent.verticalCenter
                            visible: !localFilterInput.text.length
                            text: "Filter this list…  (Esc to clear)"
                            font.pixelSize: 12
                            font.weight: Font.Normal
                            color: Qt.alpha(Theme.subtext, 0.72)
                        }
                    }

                    Rectangle {
                        id: lfClose
                        anchors.right: parent.right
                        anchors.rightMargin: 5
                        anchors.verticalCenter: parent.verticalCenter
                        width: 22
                        height: 22
                        radius: 6
                        color: Qt.alpha(Theme.text, 0.07)

                        Icon {
                            anchors.centerIn: parent
                            text: "close"
                            font.pixelSize: 13
                            color: Theme.subtext
                        }

                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                root.closeLocalFilter();
                                root.forceActiveFocus();
                            }
                        }
                    }
                }

                // 2. View Stage (animated push/pop container)
                Item {
                    id: viewStageWrap

                    width: parent.width
                    implicitHeight: root.activeViewType === "root"
                        ? ((!root.searching && root.rootTab === "foryou") ? forYouView.implicitHeight : rootViewCol.implicitHeight)
                        : root.activeViewType === "artist"
                            ? artistView.implicitHeight
                            : releaseView.implicitHeight
                    clip: true

                    Item {
                        id: viewStage

                        width: parent.width
                        height: parent.implicitHeight

                        NumberAnimation {
                            id: viewSlideAnim
                            target: viewStage
                            property: "x"
                            to: 0
                            duration: 185
                            easing.type: Easing.BezierSpline
                            easing.bezierCurve: Theme.emphasizedDecel
                        }
                        NumberAnimation {
                            id: viewFadeAnim
                            target: viewStage
                            property: "opacity"
                            to: 1
                            duration: 170
                            easing.type: Easing.OutCubic
                        }

                        // VIEW A0: New "For You" Root Tab (Taste Mix | YTM Home | Vault · Gems)
                        TmusForYou {
                            id: forYouView

                            visible: root.activeViewType === "root" && !root.searching && root.rootTab === "foryou"
                            width: parent.width
                            feed: Tmus.recommendFeed ?? null
                            recommendLoading: !!(Tmus.recommendLoading)
                            recommendError: Tmus.recommendError ?? ""
                            homeShelves: Tmus.homeShelves ?? []
                            homeLoading: !!(Tmus.homeLoading)
                            homeMoreLoading: !!(Tmus.homeMoreLoading)
                            homeHasMore: !!(Tmus.homeNext && Tmus.homeNext.length > 0)
                            homeError: Tmus.homeError ?? ""
                            subTab: root.forYouSubTab
                            focusZone: root.forYouZone
                            artistCursor: root.forYouArtistCursor
                            cursor: root.forYouCursor
                            compact: root.compact
                            reducedMotion: root.reducedMotion
                            playingTrackId: Tmus.trackId ?? ""
                            isPlayingAudio: Tmus.playing
                            ratingsVersion: Tmus.ratingsVersion
                            listHeight: root.baseListHeight - 38

                            onSubTabSelected: tab => root.setForYouSubTab(tab)
                            onRefreshRecommendRequested: if (typeof Tmus.refreshRecommend === "function") Tmus.refreshRecommend(true)
                            onRefreshHomeRequested: if (typeof Tmus.refreshHome === "function") Tmus.refreshHome(true)
                            onLoadMoreHomeRequested: if (typeof Tmus.loadMoreHome === "function") Tmus.loadMoreHome()
                            onArtistCursorHovered: idx => {
                                root.forYouZone = "artists";
                                root.forYouArtistCursor = idx;
                            }
                            onArtistActivated: art => {
                                const target = root.extractArtistSummary(art);
                                if (target) root.pushArtist(target.provider, target.artistId, target.name, false, false);
                            }
                            onTrackActivated: (tracksList, idx) => {
                                root.forYouCursor = idx;
                                root.playContextList(tracksList, idx, false);
                            }
                            onTrackArtist: tr => root.openArtistFromTrack(tr, true)
                            onTrackArtistRef: (tr, refObj) => root.openArtistRef(tr, refObj)
                            onTrackQueueNext: tr => { if (typeof Tmus.queueNext === "function") Tmus.queueNext(tr, tr.title || ""); }
                            onTrackRadio: tr => root.triggerRadioForTrack(tr)
                            onTrackLike: tr => Tmus.cycleRate(tr?.id)
                            onTrackContextMenu: (tr, idx, gx, gy) => {
                                root.forYouCursor = idx;
                                const p = forYouView.mapToItem(root, gx, gy);
                                root.openTrackContextMenu(tr, idx, p.x, p.y);
                            }
                            onShelfItemActivated: shItem => {
                                if (!shItem) return;
                                if (shItem.kind === "artist") {
                                    const target = root.extractArtistSummary(shItem);
                                    if (target) root.pushArtist(target.provider, target.artistId, target.name, false, false);
                                } else if (shItem.kind === "album") {
                                    root.pushRelease(shItem, "");
                                } else if (shItem.kind === "playlist") {
                                    root.pushPlaylist(shItem);
                                } else if (shItem.kind === "track" || shItem.track) {
                                    root.playContextList([shItem], 0, false);
                                }
                            }
                            onVaultPlayAll: shuffle => {
                                const list = forYouView.activeTrackList();
                                if (list.length > 0) root.playContextList(list, 0, shuffle);
                            }
                            onRowHovered: (item, x, y, idx) => root.hoverForYouRow(item, x, y, idx)
                        }

                        // VIEW A1: Root Queue | Library | Search Results (with Scopes & Empty Launchpad)
                        Column {
                            id: rootViewCol

                            visible: root.activeViewType === "root" && (root.searching || root.rootTab !== "foryou")
                            width: parent.width
                            spacing: root.compact ? 6 : 8

                            // Empty-Search Launchpad (shown when typing focus is active & query empty)
                            TmusSearchLaunchpad {
                                id: launchpad

                                visible: !root.searching && header.searchActiveFocus && root.stackDepth === 0
                                width: parent.width
                                recentArtists: Tmus.recentArtists ?? []
                                recentSearches: Tmus.recentSearches ?? []
                                compact: root.compact
                                reducedMotion: root.reducedMotion

                                onArtistClicked: art => {
                                    const target = root.extractArtistSummary(art);
                                    if (target) root.pushArtist(target.provider, target.artistId, target.name, false, false);
                                }
                                onSearchClicked: q => {
                                    header.searchText = q;
                                    if (Tmus.savedSearchText !== undefined) Tmus.savedSearchText = q;
                                    Tmus.search(q);
                                    root.forceActiveFocus();
                                }
                                onSearchRemoved: q => {
                                    if (typeof Tmus.removeRecentSearch === "function") Tmus.removeRecentSearch(q);
                                }
                            }

                            // Inline Search Scope Pills (All | Tracks | Artists | Albums | Playlists)
                            Row {
                                id: scopeBar

                                visible: root.searching && (root.searchTracks.length > 0 || root.searchArtists.length > 0 || root.searchAlbums.length > 0 || root.searchPlaylists.length > 0)
                                width: parent.width
                                spacing: 5

                                Repeater {
                                    model: [
                                        { id: "all", label: "All", count: 0 },
                                        { id: "tracks", label: "Tracks", count: root.searchTracks.length },
                                        { id: "artists", label: "Artists", count: root.searchArtists.length },
                                        { id: "albums", label: "Albums", count: root.searchAlbums.length },
                                        { id: "playlists", label: "Playlists", count: root.searchPlaylists.length }
                                    ]

                                    Rectangle {
                                        required property var modelData
                                        readonly property bool active: root.searchScope === modelData.id

                                        visible: modelData.id === "all" || modelData.count > 0
                                        height: 24
                                        width: scLblRow.implicitWidth + 14
                                        radius: 7
                                        color: active ? Qt.alpha(Theme.accent, 0.18) : Qt.alpha(Theme.text, scPMouse.containsMouse ? 0.10 : 0.05)
                                        border.width: 1
                                        border.color: active ? Qt.alpha(Theme.accent, 0.44) : Qt.alpha(Theme.text, 0.07)

                                        Row {
                                            id: scLblRow
                                            anchors.centerIn: parent
                                            spacing: 4

                                            Label {
                                                anchors.verticalCenter: parent.verticalCenter
                                                text: modelData.label
                                                font.pixelSize: 10
                                                font.weight: active ? Font.DemiBold : Font.Medium
                                                color: active ? Theme.accent : (scPMouse.containsMouse ? Theme.text : Theme.subtext)
                                            }

                                            Label {
                                                visible: modelData.count > 0
                                                anchors.verticalCenter: parent.verticalCenter
                                                text: String(modelData.count)
                                                font.pixelSize: 9
                                                color: active ? Qt.alpha(Theme.accent, 0.85) : Qt.alpha(Theme.subtext, 0.72)
                                            }
                                        }

                                        MouseArea {
                                            id: scPMouse
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: {
                                                Sfx.tap("click");
                                                root.searchScope = modelData.id;
                                                root.rootCursor = 0;
                                                root.searchZone = "tracks";
                                            }
                                        }
                                    }
                                }
                            }

                            // Matching Artists Horizontal Strip (Search All scope only)
                            TmusArtistStrip {
                                id: artistStrip

                                visible: root.searching && root.searchScope === "all" && root.searchArtists.length > 0
                                width: parent.width
                                artists: root.searchArtists
                                focusedZone: root.searching && root.searchScope === "all" && root.searchZone === "artists"
                                cursor: root.artistStripCursor
                                compact: root.compact
                                reducedMotion: root.reducedMotion

                                onCursorHovered: idx => {
                                    root.searchZone = "artists";
                                    root.artistStripCursor = idx;
                                }
                                onArtistActivated: art => {
                                    const target = root.extractArtistSummary(art);
                                    if (target) root.pushArtist(target.provider, target.artistId, target.name, false, false);
                                }
                            }

                            // Section Header for Tracks in Search All scope
                            Item {
                                visible: root.searching && root.searchScope === "all" && (root.searchTracks.length > 0 || !!Tmus.searchLoading)
                                width: parent.width
                                height: 15

                                Label {
                                    anchors.left: parent.left
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: "TRACKS" + (root.searchTracks.length > 0 ? (" · " + root.searchTracks.length) : "")
                                    font.pixelSize: 10
                                    font.weight: Font.DemiBold
                                    font.letterSpacing: 0.9
                                    color: root.searchZone === "tracks" ? Theme.accent : Qt.alpha(Theme.subtext, 0.85)
                                }

                                Label {
                                    visible: !root.compact && root.searchTracks.length > 0
                                    anchors.right: parent.right
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: "Ctrl+L or click artist for profile"
                                    font.pixelSize: 10
                                    font.weight: Font.Normal
                                    color: Qt.alpha(Theme.subtext, 0.68)
                                }
                            }

                            // Primary List / Grid Viewport
                            Item {
                                id: rootListWrap

                                readonly property bool isGridScope: root.searching && (root.searchScope === "artists" || root.searchScope === "albums")
                                readonly property real targetHeight: {
                                    let h = root.baseListHeight;
                                    if (launchpad.visible) h -= launchpad.implicitHeight + 10;
                                    if (scopeBar.visible) h -= 30;
                                    if (artistStrip.visible) h -= artistStrip.implicitHeight + 24;
                                    return Math.max((root.rowHeight + 2) * (root.compact ? 3 : 4), h);
                                }

                                width: parent.width
                                height: targetHeight

                                TmusSkeleton {
                                    visible: root.rootDisplayRows.length === 0 && (
                                        (root.searching && !!Tmus.searchLoading) ||
                                        (!root.searching && root.rootTab === "library" && !!Tmus.libraryLoading)
                                    )
                                    width: parent.width
                                    mode: "tracks"
                                    compact: root.compact
                                    reducedMotion: root.reducedMotion
                                }

                                Column {
                                    anchors.centerIn: parent
                                    spacing: 8
                                    visible: root.rootDisplayRows.length === 0 && !(
                                        (root.searching && !!Tmus.searchLoading) ||
                                        (!root.searching && root.rootTab === "library" && !!Tmus.libraryLoading)
                                    )

                                    Icon {
                                        anchors.horizontalCenter: parent.horizontalCenter
                                        text: !Tmus.streaming ? "cloud_off" : (root.searching ? "search_off" : (root.rootTab === "library" ? "library_music" : "queue_music"))
                                        font.pixelSize: 28
                                        color: Qt.alpha(Theme.subtext, 0.55)
                                    }

                                    Label {
                                        anchors.horizontalCenter: parent.horizontalCenter
                                        text: {
                                            if (!Tmus.streaming)
                                                return "tmusd offline — reconnecting…";
                                            if (root.localFilterOpen && root.localFilterText.trim().length > 0)
                                                return "No matching items";
                                            if (root.searching)
                                                return (Tmus.searchError || Tmus.lastError) ? ("Search failed: " + (Tmus.searchError || Tmus.lastError)) : "No matching results";
                                            if (root.rootTab === "library")
                                                return Tmus.libraryError ? ("Library error: " + Tmus.libraryError) : "No playlists in library";
                                            return "Queue is empty — press / to search";
                                        }
                                        font.pixelSize: 13
                                        color: Theme.subtext
                                    }
                                }

                                // 2-col Grid for Search "Artists" / "Albums" scopes
                                GridView {
                                    id: searchGrid

                                    anchors.fill: parent
                                    anchors.rightMargin: 8
                                    visible: rootListWrap.isGridScope && root.rootDisplayRows.length > 0
                                    clip: true
                                    boundsBehavior: Flickable.StopAtBounds
                                    cellWidth: Math.floor(width / (root.compact ? 1 : 2))
                                    cellHeight: 68
                                    model: rootListWrap.isGridScope ? root.rootDisplayRows.length : 0

                                    delegate: Item {
                                        required property int index
                                        readonly property var entry: root.rootDisplayRows[index]?.entry ?? ({})
                                        readonly property bool selected: index === root.rootCursor
                                        readonly property bool isArtist: root.searchScope === "artists"
                                        readonly property string imgUrl: entry.art_url ?? ""

                                        width: searchGrid.cellWidth
                                        height: searchGrid.cellHeight

                                        Component.onCompleted: if (imgUrl) Art.fetch(imgUrl)

                                        Rectangle {
                                            anchors.fill: parent
                                            anchors.margins: 3
                                            radius: 10
                                            color: selected ? Qt.alpha(Theme.accent, 0.16) : Qt.alpha(Theme.surface, sgMouse.containsMouse ? 0.92 : 0.74)
                                            border.width: selected ? 1.5 : 1
                                            border.color: selected ? Theme.accent : Qt.alpha(Theme.text, 0.08)

                                            ClippingRectangle {
                                                id: sgArt
                                                x: 9
                                                anchors.verticalCenter: parent.verticalCenter
                                                width: 44
                                                height: 44
                                                radius: isArtist ? 22 : 6
                                                color: Qt.alpha(Theme.text, 0.07)

                                                Icon {
                                                    anchors.centerIn: parent
                                                    visible: sgImg.status !== Image.Ready
                                                    text: isArtist ? "person" : "album"
                                                    font.pixelSize: 19
                                                    color: Theme.subtext
                                                }

                                                Image {
                                                    id: sgImg
                                                    anchors.fill: parent
                                                    source: Art.local(imgUrl)
                                                    sourceSize.width: 96
                                                    sourceSize.height: 96
                                                    fillMode: Image.PreserveAspectCrop
                                                    opacity: status === Image.Ready ? 1 : 0
                                                }

                                                Rectangle {
                                                    anchors.fill: parent
                                                    radius: sgArt.radius
                                                    color: "transparent"
                                                    border.width: 1
                                                    border.color: Qt.alpha(Theme.text, 0.12)
                                                }
                                            }

                                            Column {
                                                anchors.left: sgArt.right
                                                anchors.leftMargin: 10
                                                anchors.right: parent.right
                                                anchors.rightMargin: 10
                                                anchors.verticalCenter: parent.verticalCenter
                                                spacing: 2

                                                Label {
                                                    width: parent.width
                                                    text: entry.name ?? entry.title ?? ""
                                                    font.pixelSize: 13
                                                    font.weight: Font.DemiBold
                                                    color: selected ? Theme.accent : Theme.text
                                                    elide: Text.ElideRight
                                                }

                                                Label {
                                                    width: parent.width
                                                    text: String(entry.subtitle ?? (isArtist ? "Artist" : "Album")).replace(/^Artist\s*[•·\-]\s*/i, "")
                                                    font.pixelSize: 11
                                                    font.weight: Font.Normal
                                                    color: Theme.subtext
                                                    elide: Text.ElideRight
                                                }
                                            }
                                        }

                                        MouseArea {
                                            id: sgMouse
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            cursorShape: Qt.PointingHandCursor
                                            onEntered: root.rootCursor = index
                                            onClicked: {
                                                Sfx.tap("click");
                                                root.activateRootItem(index);
                                            }
                                        }
                                    }
                                }

                                // Scroll edge hairlines
                                Rectangle {
                                    anchors.top: parent.top
                                    width: parent.width
                                    height: 1
                                    z: 3
                                    color: Qt.alpha(Theme.text, 0.10)
                                    opacity: !rootListWrap.isGridScope && rootList.count > 0 && !rootList.atYBeginning ? 1 : 0
                                    Behavior on opacity { NumberAnimation { duration: 140 } }
                                }
                                Rectangle {
                                    anchors.bottom: parent.bottom
                                    width: parent.width
                                    height: 1
                                    z: 3
                                    color: Qt.alpha(Theme.text, 0.10)
                                    opacity: !rootListWrap.isGridScope && rootList.count > 0 && !rootList.atYEnd ? 1 : 0
                                    Behavior on opacity { NumberAnimation { duration: 140 } }
                                }

                                ListView {
                                    id: rootList

                                    readonly property var tracks: root.rootDisplayRows
                                    property string trackedKey: root.searching ? "" : root.rootTab
                                    property bool restoring: false
                                    property bool hadUserScroll: false
                                    property int pendingIndex: -1
                                    property real pendingOffset: -1
                                    property int settledCount: 0

                                    function currentScrollOffset() {
                                        if (count <= 0) return 0;
                                        return Math.max(0, contentY - originY);
                                    }

                                    readonly property real scrollOffset: {
                                        void contentY;
                                        void originY;
                                        void count;
                                        return currentScrollOffset();
                                    }

                                    function isUserScrolling() {
                                        return moving || dragging || flicking || rootVbar.pressed || userScrollWindow.running;
                                    }

                                    function noteUserScroll() {
                                        if (!root.active || !visible || restoring) return;
                                        pendingIndex = -1;
                                        pendingOffset = -1;
                                        hadUserScroll = true;
                                        userScrollWindow.restart();
                                    }

                                    function saveCurrentScroll() {
                                        if (!root.active || !visible || restoring) return;
                                        if (root.rootDisplayRows !== tracks || trackedKey === "" || count !== settledCount) return;
                                        root.scrollMemory[trackedKey] = currentScrollOffset();
                                        if (trackedKey === "queue") {
                                            root.queueScrollManual = true;
                                            root.queueManualTrackKey = root.playingTrackKey;
                                        }
                                    }

                                    function flushUserScroll() {
                                        if (!hadUserScroll) return;
                                        saveCurrentScroll();
                                        if (!moving && !rootVbar.pressed && !userScrollWindow.running)
                                            hadUserScroll = false;
                                    }

                                    function shouldCenterPlaying() {
                                        if (root.searching || root.rootTab !== "queue" || root.localFilterOpen || Tmus.queueIndex < 0)
                                            return false;
                                        if (!root.queueScrollManual) return true;
                                        return root.queueManualTrackKey !== root.playingTrackKey;
                                    }

                                    function scheduleRestore() {
                                        if (!root.active) return;
                                        trackedKey = root.searching ? "" : root.rootTab;
                                        hadUserScroll = false;
                                        userScrollWindow.stop();
                                        if (root.searching) {
                                            pendingIndex = -1;
                                            pendingOffset = 0;
                                        } else if (shouldCenterPlaying()) {
                                            pendingIndex = Tmus.queueIndex;
                                            pendingOffset = -1;
                                            root.rootCursor = Tmus.queueIndex;
                                        } else {
                                            pendingIndex = -1;
                                            pendingOffset = trackedKey && root.scrollMemory[trackedKey] !== undefined
                                                ? root.scrollMemory[trackedKey]
                                                : 0;
                                        }
                                        applyPending();
                                        Qt.callLater(applyPending);
                                    }

                                    function applyPending() {
                                        if (!root.active || !visible || height <= 0 || count <= 0 || count !== tracks.length)
                                            return;
                                        if (pendingIndex < 0 && pendingOffset < 0) return;
                                        restoring = true;
                                        try {
                                            if (pendingIndex >= 0 && pendingIndex < count) {
                                                positionViewAtIndex(pendingIndex, ListView.Center);
                                                pendingIndex = -1;
                                            } else if (pendingOffset >= 0) {
                                                const step = root.rowHeight + 2;
                                                const maxOff = Math.max(0, count * step - height);
                                                const clamped = Math.max(0, Math.min(pendingOffset, maxOff));
                                                contentY = originY + clamped;
                                                pendingOffset = -1;
                                            }
                                            settledCount = count;
                                        } finally {
                                            restoring = false;
                                        }
                                    }

                                    anchors.fill: parent
                                    anchors.rightMargin: 8
                                    visible: !rootListWrap.isGridScope && tracks.length > 0
                                    clip: true
                                    spacing: 2
                                    model: (!rootListWrap.isGridScope && (root.active || root.visible)) ? tracks.length : 0
                                    boundsBehavior: Flickable.StopAtBounds
                                    onTracksChanged: if (root.active) scheduleRestore()
                                    onCountChanged: if (root.active) applyPending()
                                    onHeightChanged: if (root.active) applyPending()
                                    onVisibleChanged: if (visible && root.active) applyPending()
                                    onContentYChanged: if (isUserScrolling()) saveCurrentScroll()
                                    onMovementStarted: noteUserScroll()
                                    onMovementEnded: flushUserScroll()

                                    Timer {
                                        id: userScrollWindow
                                        interval: 400
                                        onTriggered: rootList.flushUserScroll()
                                    }

                                    WheelHandler {
                                        target: null
                                        onWheel: event => {
                                            rootList.noteUserScroll();
                                            event.accepted = false;
                                        }
                                    }

                                    QQC.ScrollBar.vertical: QQC.ScrollBar {
                                        id: rootVbar
                                        parent: rootList.parent
                                        z: 2
                                        x: rootList.parent.width - width
                                        y: 4
                                        height: rootList.height - 8
                                        width: 6
                                        policy: rootList.contentHeight > rootList.height ? QQC.ScrollBar.AlwaysOn : QQC.ScrollBar.AlwaysOff
                                        opacity: hovered || pressed || rootList.moving ? 0.72 : 0
                                        Behavior on opacity { NumberAnimation { duration: 150 } }
                                        onPressedChanged: {
                                            if (pressed) rootList.noteUserScroll();
                                            else rootList.flushUserScroll();
                                        }
                                        background: null
                                        contentItem: Rectangle {
                                            implicitWidth: 4
                                            radius: 2
                                            color: rootVbar.pressed ? Theme.accent : Qt.alpha(Theme.subtext, rootVbar.hovered ? 0.75 : 0.48)
                                        }
                                    }

                                    delegate: TmusTrackRow {
                                        required property int index
                                        readonly property var rowObj: rootList.tracks[index] ?? ({ entry: ({}), origIndex: index })
                                        readonly property var itemEntry: rowObj.entry
                                        readonly property var itemTrack: root.trackOf(itemEntry)
                                        readonly property string itemKey: Tmus.keyOf(itemTrack?.id)
                                        readonly property bool isLibRow: (!root.searching && root.rootTab === "library") || (root.searching && root.searchScope === "playlists")
                                        readonly property bool isQueueRow: !root.searching && root.rootTab === "queue"
                                        readonly property bool isPlayingItem: !isLibRow && (
                                            (isQueueRow && rowObj.origIndex === Tmus.queueIndex) ||
                                            (Tmus.trackId.length > 0 && itemKey === Tmus.trackId)
                                        )

                                        width: rootList.width
                                        rowHeight: root.rowHeight
                                        numberWidth: root.numberWidth
                                        entry: itemEntry
                                        rowIndex: rowObj.origIndex
                                        selected: (!root.searching || root.searchScope !== "all" || root.searchZone === "tracks") && index === root.rootCursor
                                        playing: isPlayingItem
                                        isPlayingAudio: Tmus.playing
                                        compact: root.compact
                                        reducedMotion: root.reducedMotion
                                        rateable: !isLibRow
                                        removable: isQueueRow
                                        showProviderBadge: (Tmus.source ?? "") === "" || isQueueRow
                                        showArtistAction: !isLibRow
                                        subtitleOverride: isLibRow ? (itemEntry.subtitle || "Playlist") : ""
                                        rating: { void Tmus.ratingsVersion; return isLibRow ? "none" : Tmus.ratingOf(itemTrack?.id); }

                                        onHovered: (item, x, y) => root.hoverRootRow(item, x, y, index)
                                        onActivated: {
                                            root.rootCursor = index;
                                            if (root.searching && root.searchScope === "all") root.searchZone = "tracks";
                                            root.activateRootItem(index);
                                        }
                                        onArtistClicked: root.openArtistFromTrack(itemTrack, true)
                                        onArtistRefClicked: refObj => root.openArtistRef(itemTrack, refObj)
                                        onQueueNextClicked: { if (typeof Tmus.queueNext === "function") Tmus.queueNext(itemTrack, itemTrack.title || ""); }
                                        onRadioClicked: root.triggerRadioForTrack(itemTrack)
                                        onRemoveClicked: { if (typeof Tmus.queueRemove === "function") Tmus.queueRemove(rowObj.origIndex); }
                                        onLikeClicked: {
                                            root.rootCursor = index;
                                            Tmus.cycleRate(itemTrack?.id);
                                        }
                                        onContextMenuRequested: (lx, ly) => {
                                            if (isLibRow) return;
                                            root.rootCursor = index;
                                            const p = mapToItem(root, lx, ly);
                                            root.openTrackContextMenu(itemTrack, index, p.x, p.y);
                                        }
                                    }
                                }
                            }
                        }

                        // VIEW B: Artist Profile View (+48px reclaimed by collapsed search bar!)
                        TmusArtistProfile {
                            id: artistView

                            visible: root.activeViewType === "artist"
                            width: parent.width
                            profile: Tmus.artistProfile ?? null
                            loading: !!(Tmus.artistLoading)
                            loadingMore: !!(Tmus.artistMoreLoading)
                            errorText: Tmus.artistError ?? ""
                            subTab: root.frameSubTab
                            cursor: root.frameCursor
                            compact: root.compact
                            reducedMotion: root.reducedMotion
                            playingTrackId: Tmus.trackId ?? ""
                            isPlayingAudio: Tmus.playing
                            ratingsVersion: Tmus.ratingsVersion
                            localFilterOpen: root.localFilterOpen
                            localFilterText: root.localFilterText
                            scFeedTracks: Tmus.artistFeedTracks ?? []
                            scFeedKind: root.scFeedKind
                            scFeedLoading: !!(Tmus.artistFeedLoading)
                            scFeedError: Tmus.artistFeedError ?? ""
                            listHeight: Math.max(root.compact ? 210 : 284, root.baseListHeight - (root.compact ? 95 : 108))

                            onSubTabSelected: tab => root.setArtistSubTab(tab)
                            onScFeedKindSelected: kind => {
                                root.scFeedKind = kind;
                                root.frameCursor = 0;
                                if (root.topFrame?.key && typeof Tmus.loadArtistFeed === "function")
                                    Tmus.loadArtistFeed(root.topFrame.key, kind, false);
                            }
                            onPlayAll: shuffle => {
                                if (typeof Tmus.playArtistAll === "function")
                                    Tmus.playArtistAll(shuffle);
                                else if (Tmus.artistProfile?.top_tracks?.length > 0)
                                    root.playContextList(Tmus.artistProfile.top_tracks, 0, shuffle);
                            }
                            onStartRadio: root.triggerArtistRadio()
                            onCrossProviderClicked: root.triggerCrossProvider()
                            onCopyLinkClicked: {
                                if (Tmus.artistProfile)
                                    root.copyShareLinkFor(Tmus.artistProfile, "artist");
                            }
                            onTrackActivated: origIdx => {
                                const tracks = Tmus.artistProfile?.top_tracks ?? [];
                                if (tracks.length > 0) root.playContextList(tracks, origIdx, false);
                            }
                            onFeedTrackActivated: idx => {
                                const feed = Tmus.artistFeedTracks ?? [];
                                if (feed.length > 0) root.playContextList(feed, idx, false);
                            }
                            onTrackArtist: tr => root.openArtistFromTrack(tr, true)
                            onTrackArtistRef: (tr, refObj) => root.openArtistRef(tr, refObj)
                            onTrackQueueNext: tr => { if (typeof Tmus.queueNext === "function") Tmus.queueNext(tr, tr.title || ""); }
                            onTrackRadio: tr => root.triggerRadioForTrack(tr)
                            onTrackLike: tr => Tmus.cycleRate(tr?.id)
                            onTrackContextMenu: (tr, idx, gx, gy) => {
                                root.frameCursor = idx;
                                const p = artistView.mapToItem(root, gx, gy);
                                root.openTrackContextMenu(tr, idx, p.x, p.y);
                            }
                            onReleaseActivated: rel => root.pushRelease(rel, Tmus.artistProfile?.name || root.topFrame?.title || "")
                            onRelatedActivated: art => {
                                const target = root.extractArtistSummary(art);
                                if (target) root.pushArtist(target.provider, target.artistId, target.name, false, false);
                            }
                            onLoadMore: {
                                if (typeof Tmus.loadMoreArtistTracks === "function")
                                    Tmus.loadMoreArtistTracks();
                            }
                            onRowHovered: (item, x, y, idx) => root.hoverFrameItem(item, x, y, idx)
                            onRetryRequested: {
                                if (root.topFrame && root.topFrame.type === "artist" && typeof Tmus.openArtist === "function")
                                    Tmus.openArtist(root.topFrame.provider, root.topFrame.artistId, root.topFrame.title, true);
                            }
                        }

                        // VIEW C: Redesigned Release / Album / Playlist Detail View
                        TmusReleaseView {
                            id: releaseView

                            readonly property bool isRel: root.activeViewType === "release"

                            visible: root.activeViewType === "release" || root.activeViewType === "playlist"
                            width: parent.width
                            meta: isRel ? (Tmus.releaseMeta ?? root.topFrame?.meta ?? null) : (root.topFrame?.meta ?? ({ title: Tmus.playlistTitle }))
                            fallbackArtistName: root.topFrame?.artistName ?? ""
                            tracks: isRel ? (Tmus.releaseTracks ?? []) : (Tmus.playlistTracks ?? [])
                            loading: isRel ? !!(Tmus.releaseLoading) : !!(Tmus.playlistLoading)
                            loadingMore: isRel ? !!(Tmus.releaseMoreLoading) : !!(Tmus.playlistLoadingMore)
                            hasMore: isRel ? !!(Tmus.releaseNext) : !!(Tmus.playlistNext)
                            errorText: isRel ? (Tmus.releaseError ?? "") : (Tmus.playlistError ?? "")
                            cursor: root.frameCursor
                            compact: root.compact
                            reducedMotion: root.reducedMotion
                            playingTrackId: Tmus.trackId ?? ""
                            isPlayingAudio: Tmus.playing
                            ratingsVersion: Tmus.ratingsVersion
                            localFilterOpen: root.localFilterOpen
                            localFilterText: root.localFilterText
                            listHeight: Math.max(root.compact ? 210 : 300, root.baseListHeight - (root.compact ? 64 : 68))

                            onPlayAll: shuffle => {
                                if (shuffle && tracks.length > 0) {
                                    root.playContextList(tracks, 0, true);
                                } else if (isRel && typeof Tmus.playRelease === "function") {
                                    Tmus.playRelease("");
                                } else if (!isRel && Tmus.playlistId) {
                                    Tmus.send(["play-playlist", Tmus.playlistId]);
                                } else if (tracks.length > 0) {
                                    root.playContextList(tracks, 0, false);
                                }
                            }
                            onStartRadio: {
                                if (tracks.length > 0) root.triggerRadioForTrack(tracks[0]);
                            }
                            onFilterToggleClicked: root.toggleLocalFilter()
                            onCopyLinkClicked: {
                                if (meta) root.copyShareLinkFor(meta, isRel ? "release" : "playlist");
                            }
                            onArtistClicked: {
                                if (root.stackDepth >= 2 && root.viewStack[root.stackDepth - 2].type === "artist")
                                    root.popView();
                                else if (tracks.length > 0)
                                    root.openArtistFromTrack(tracks[0], false);
                            }
                            onTrackActivated: origIdx => {
                                const tr = tracks[origIdx];
                                if (!tr) return;
                                if (isRel && typeof Tmus.playRelease === "function")
                                    Tmus.playRelease(Tmus.keyOf(tr.id));
                                else if (!isRel && Tmus.playlistId)
                                    Tmus.send(["play-playlist", Tmus.playlistId, "--track", Tmus.keyOf(tr.id)]);
                                else
                                    root.playContextList(tracks, origIdx, false);
                            }
                            onTrackArtist: tr => root.openArtistFromTrack(tr, true)
                            onTrackArtistRef: (tr, refObj) => root.openArtistRef(tr, refObj)
                            onTrackQueueNext: tr => { if (typeof Tmus.queueNext === "function") Tmus.queueNext(tr, tr.title || ""); }
                            onTrackRadio: tr => root.triggerRadioForTrack(tr)
                            onTrackLike: tr => Tmus.cycleRate(tr?.id)
                            onTrackContextMenu: (tr, origIdx, gx, gy) => {
                                const p = releaseView.mapToItem(root, gx, gy);
                                root.openTrackContextMenu(tr, origIdx, p.x, p.y);
                            }
                            onLoadMore: {
                                if (isRel && typeof Tmus.loadMoreReleaseTracks === "function")
                                    Tmus.loadMoreReleaseTracks();
                                else if (!isRel) {
                                    if (typeof Tmus.loadMorePlaylist === "function") Tmus.loadMorePlaylist();
                                    else Tmus.loadPlaylist(true);
                                }
                            }
                            onRowHovered: (item, x, y, idx) => root.hoverFrameItem(item, x, y, idx)
                            onRetryRequested: {
                                if (isRel && typeof Tmus.openRelease === "function" && root.topFrame?.meta)
                                    Tmus.openRelease(root.topFrame.meta);
                                else if (!isRel)
                                    Tmus.loadPlaylist(false);
                            }
                        }
                    }
                }

                // 3. Sleek 40px Mini Now-Playing Strip (MediaShade !compact only)
                TmusMiniPlayer {
                    visible: !root.compact && !!Tmus.track && !!(Tmus.track.title)
                    width: parent.width
                    active: root.active
                    reducedMotion: root.reducedMotion
                    onArtistClicked: root.openCurrentTrackArtist()
                }

                // 4. Focus-Gated, Mode-Reactive Keycap Footer
                TmusKeyFooter {
                    width: parent.width
                    shown: root.hasKeyboardFocus
                    compact: root.compact
                    hints: root.footerHints
                    statusNote: root.footerStatusNote
                }
            }

            // Floating Micro-Toast Pill (non-interactive, anchored cleanly above footer)
            TmusToast {
                id: toast
                z: 25
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.bottom: parent.bottom
                anchors.bottomMargin: root.compact ? 36 : 44
                reducedMotion: root.reducedMotion
            }
        }
    }

    // Track Right-Click / Menu Context & Multi-Artist Collab Picker Popover
    TmusContextMenu {
        id: contextMenu

        z: 20
        reducedMotion: root.reducedMotion
        onTriggered: (action, payload) => root.runContextAction(action, payload)
        onClosed: root.closeContextMenu()
    }

    // Inline Add-to-Playlist / Save-Queue Modal Sheet
    TmusPlaylistPicker {
        id: playlistPicker
        reducedMotion: root.reducedMotion
        onClosed: root.forceActiveFocus()
    }

    // Keyboard navigation priority guard against tiny pointer jitter
    Timer {
        id: keyboardLock
        interval: 200
    }

    // Search debounce
    Timer {
        id: searchDebounce
        interval: 320
        onTriggered: {
            if (!root.active) return;
            const q = header.searchText.trim();
            if (!q.length) return;
            Tmus.search(q);
        }
    }

    // Fast autocomplete suggest debounce
    Timer {
        id: suggestDebounce
        interval: 160
        onTriggered: {
            if (!root.active || !header.searchActiveFocus) return;
            const q = header.searchText.trim();
            if (q.length >= 2 && typeof Tmus.requestSuggest === "function")
                Tmus.requestSuggest(q);
        }
    }
}
