import QtQuick
import QtQuick.Controls as QQC
import QtQuick.Effects
import Quickshell
import qs.config
import qs.components
import qs.services
import "tmus"

// Upgraded Quickshell Tmus command-sheet:
// - Framed obsidian glass card in MediaShade (!compact), flush inside MediaPopout (compact)
// - Explicit SEARCH vs NORMAL mode state machine (Enter in search commits -> NORMAL, never auto-plays)
// - Dual-zone Search Results (Matching Artists horizontal strip + Tracks list)
// - Deep Artist Profile drill-down (Hero + Top Tracks / Releases / Related) + Release/Playlist detail stack
Item {
    id: root

    property bool active: false
    property bool compact: false
    signal back
    signal typing

    // Exposed to MediaPopout & MediaShade
    readonly property bool inSearchMode: header.searchActiveFocus
    readonly property bool hasKeyboardFocus: root.activeFocus || header.searchActiveFocus
    readonly property bool reducedMotion: Theme.speed <= 0 || Settings.motion === "fade"

    readonly property bool typingActive: active && inSearchMode
    onTypingActiveChanged: Sfx.typingIn("tmus", typingActive)
    Component.onDestruction: Sfx.typingIn("tmus", false)

    // --- View Stack & Navigation State ---
    // Stack frames: { type: "artist" | "release" | "playlist", key, title, provider?, artistId?, meta?, artistName?, subTab, cursor, scrollOffset }
    property var viewStack: []
    readonly property int stackDepth: viewStack.length
    readonly property var topFrame: stackDepth > 0 ? viewStack[stackDepth - 1] : null
    readonly property string activeViewType: topFrame ? topFrame.type : "root"

    // Root-level state
    property string rootTab: Tmus.tab === "library" ? "library" : "queue"
    readonly property string query: header.searchText.trim()
    readonly property bool searching: query.length > 0 && stackDepth === 0
    readonly property var searchArtists: (Tmus.searchArtists !== undefined && Tmus.searchArtists !== null) ? Tmus.searchArtists : []
    readonly property var searchTracks: (Tmus.searchTracks !== undefined && Tmus.searchTracks !== null) ? Tmus.searchTracks : (Tmus.results ?? [])
    readonly property var rootRows: searching ? searchTracks : (rootTab === "library" ? (Tmus.library ?? []) : (Tmus.queue ?? []))

    // Focus zone within Search Results: "artists" | "tracks"
    property string searchZone: "tracks"
    property int artistStripCursor: 0
    property int rootCursor: 0

    // Active sub-view cursor / sub-tab (synced with topFrame)
    property int frameCursor: 0
    property int frameSubTab: 0

    // Saved root snapshot when pushing depth 0 -> 1
    property int savedRootCursor: 0
    property int savedArtistCursor: 0
    property string savedSearchZone: "tracks"
    property real savedRootScroll: 0

    // Scroll & playing tracking (kept compatible with MediaShade IPC diagnostics)
    property var scrollMemory: ({})
    property bool queueScrollManual: false
    property string queueManualTrackKey: ""
    readonly property string playingTrackKey: Tmus.queueIndex + ":" + Tmus.trackId
    readonly property bool canJumpPlaying: Tmus.queueIndex >= 0 && (Tmus.queue ? Tmus.queue.length > 0 : false)
    readonly property real scrollOffset: rootList.scrollOffset
    readonly property bool playingInView: {
        if (stackDepth > 0 || searching || rootTab !== "queue" || !canJumpPlaying || rootList.height <= 0)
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
    readonly property int numberWidth: Math.max(22, String(Math.max(1, rootRows ? rootRows.length : 1)).length * 9 + 4)
    readonly property real baseListHeight: (rowHeight + 2) * visibleRows

    // Mouse hover vs keyboard priority lock
    property bool mouseActive: false
    property point lastCursor: Qt.point(-1, -1)

    // Context menu target track
    property var contextTrack: null
    property int contextIndex: -1

    // Pending artist push when resolving from track
    property bool awaitingArtistResolve: false

    implicitHeight: outerCard.implicitHeight

    // --- Public API (called by MediaShade.qml & MediaPopout.qml) ---
    function openSearchMode() {
        closeContextMenu();
        root.typing();
        header.focusSearch(true);
    }

    function focusSearch() {
        openSearchMode();
    }

    function openCurrentTrackArtist() {
        closeContextMenu();
        if (Tmus.track)
            openArtistFromTrack(Tmus.track);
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
        if (searching)
            searchZone = "tracks";
        if (index !== rootCursor && index >= 0 && index < rootRows.length) {
            rootCursor = index;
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

    function extractArtistTarget(track) {
        if (!track) return null;
        const idObj = track.id;
        const prov = typeof idObj === "string" ? idObj.split(":")[0] : (idObj?.provider ?? "");
        let aid = track.artist_id || "";
        let name = firstArtistName(track);
        if (!aid && track.artist_refs && track.artist_refs.length > 0) {
            const ref = track.artist_refs[0];
            if (ref && ref.id) {
                aid = ref.id;
                if (ref.name) name = ref.name;
            }
        }
        if (prov && aid)
            return { provider: prov, artistId: String(aid), name: name };
        return null;
    }

    function breadcrumbsList() {
        const out = [];
        if (stackDepth === 0)
            return out;
        out.push({
            label: query.length > 0 ? ("Search: " + query) : (rootTab === "library" ? "Library" : "Queue"),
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
        if (stackDepth > 0)
            return "";
        if (searching)
            return rootRows.length > 0 ? String(rootRows.length) : "";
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
        if (inSearchMode) {
            return [
                { key: "Enter", label: "browse" },
                { key: "↓", label: "results" },
                { key: "Tab", label: "source" },
                { key: "Ctrl+U", label: "clear" },
                { key: "Esc", label: "normal" }
            ];
        }
        if (activeViewType === "artist") {
            return [
                { key: "j/k", label: "move" },
                { key: "Enter", label: frameSubTab === 0 ? "play" : "open" },
                { key: "1-3", label: "tab" },
                { key: "r", label: "radio" },
                { key: "Esc", label: "back" }
            ];
        }
        if (activeViewType === "release" || activeViewType === "playlist") {
            return [
                { key: "j/k", label: "move" },
                { key: "Enter", label: "play" },
                { key: "a", label: "artist" },
                { key: "l/d", label: "rate" },
                { key: "Esc", label: "back" }
            ];
        }
        if (searching) {
            return [
                { key: "j/k", label: "move" },
                { key: "Enter", label: searchZone === "artists" ? "artist" : "play" },
                { key: "a", label: "artist" },
                { key: "Bksp", label: "clear" },
                { key: "Esc", label: "close" }
            ];
        }
        if (rootTab === "library") {
            return [
                { key: "j/k", label: "move" },
                { key: "Enter", label: "open" },
                { key: "c", label: "source" },
                { key: "/", label: "search" },
                { key: "Tab", label: "queue" }
            ];
        }
        return [
            { key: "j/k", label: "move" },
            { key: "Enter", label: "play" },
            { key: "a", label: "artist" },
            { key: "/", label: "search" },
            { key: "l/d", label: "rate" },
            { key: "Tab", label: "library" }
        ];
    }

    readonly property string footerStatusNote: {
        if (Tmus.artistResolving)
            return "Resolving artist…";
        if (activeViewType === "playlist" && Tmus.playlistLoadingMore)
            return "Loading next tracks…";
        if (activeViewType === "release" && Tmus.releaseMoreLoading)
            return "Loading next tracks…";
        if (activeViewType === "artist" && Tmus.artistMoreLoading)
            return "Loading more tracks…";
        return "";
    }

    // --- View Transition Animation ---
    function animateViewTransition(direction) {
        viewSlideAnim.stop();
        viewFadeAnim.stop();
        if (reducedMotion) {
            viewStage.x = 0;
            viewStage.opacity = 0.25;
            viewFadeAnim.duration = 80;
            viewFadeAnim.start();
        } else {
            viewStage.x = direction > 0 ? 18 : -14;
            viewStage.opacity = 0.0;
            viewSlideAnim.duration = direction > 0 ? 190 : 170;
            viewFadeAnim.duration = direction > 0 ? 180 : 150;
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
        if (!provider || !artistId)
            return;
        closeContextMenu();
        const key = provider + ":" + artistId;
        // Avoid pushing duplicate identical artist directly on top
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
        viewStack = viewStack.concat([frame]);
        animateViewTransition(1);
        if (!skipFetch && typeof Tmus.openArtist === "function")
            Tmus.openArtist(provider, String(artistId), name || "", !!forceRefresh);
        root.forceActiveFocus();
    }

    function pushRelease(releaseObj, artistName) {
        if (!releaseObj)
            return;
        closeContextMenu();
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
        if (!entry)
            return;
        closeContextMenu();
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

    function openArtistFromTrack(track) {
        if (!track)
            return;
        const target = extractArtistTarget(track);
        if (target) {
            pushArtist(target.provider, target.artistId, target.name, false);
            return;
        }
        if (typeof Tmus.openArtistForTrack === "function") {
            awaitingArtistResolve = true;
            Tmus.openArtistForTrack(track);
        }
    }

    function popToDepth(targetDepth) {
        closeContextMenu();
        if (targetDepth >= stackDepth)
            return;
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
        const tLen = rootRows ? rootRows.length : 0;
        if (!tLen) rootCursor = 0;
        else rootCursor = Math.max(0, Math.min(tLen - 1, rootCursor));

        const aLen = searchArtists ? searchArtists.length : 0;
        if (!aLen) {
            artistStripCursor = 0;
            if (searchZone === "artists")
                searchZone = "tracks";
        } else {
            artistStripCursor = Math.max(0, Math.min(aLen - 1, artistStripCursor));
        }
    }

    function currentFrameCount() {
        if (activeViewType === "artist")
            return artistView.itemCountForTab(frameSubTab);
        if (activeViewType === "release")
            return Tmus.releaseTracks ? Tmus.releaseTracks.length : 0;
        if (activeViewType === "playlist")
            return Tmus.playlistTracks ? Tmus.playlistTracks.length : 0;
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
            if (searching && searchArtists.length > 0) {
                if (searchZone === "artists") {
                    if (delta > 0 && rootRows.length > 0) {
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
            if (!rootRows || !rootRows.length)
                return;
            const next = Math.max(0, Math.min(rootRows.length - 1, rootCursor + delta));
            if (next !== rootCursor) {
                rootCursor = next;
                rootList.noteUserScroll();
                rootList.positionViewAtIndex(rootCursor, ListView.Contain);
            }
            return;
        }

        const n = currentFrameCount();
        if (n <= 0)
            return;
        const step = (activeViewType === "artist" && frameSubTab > 0 && !compact)
            ? delta * 2
            : delta;
        const next = Math.max(0, Math.min(n - 1, frameCursor + step));
        if (next !== frameCursor) {
            frameCursor = next;
            if (activeViewType === "artist")
                artistView.positionAtCursor();
            else
                releaseView.positionAtCursor();
        }
    }

    function moveHorizontal(delta, isAutoRepeat) {
        noteKeyboardNav();
        if (stackDepth === 0) {
            if (searching && searchZone === "artists" && searchArtists.length > 0) {
                artistStripCursor = Math.max(0, Math.min(searchArtists.length - 1, artistStripCursor + delta));
            }
            return;
        }
        if (activeViewType === "artist") {
            if (frameSubTab > 0 && !compact) {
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
                setArtistSubTab((frameSubTab + delta + 3) % 3);
        }
    }

    function setArtistSubTab(nextTab) {
        const clamped = Math.max(0, Math.min(2, nextTab));
        if (frameSubTab === clamped)
            return;
        frameSubTab = clamped;
        frameCursor = 0;
        clampFrameCursor();
        artistView.positionAtCursor();
    }

    // --- Session Persistence across MediaShade hide / LazyLoader cool ---
    property bool restoringSession: false

    function persistSessionState() {
        if (restoringSession)
            return;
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
            }
            if (Tmus.savedSearchZone)
                searchZone = Tmus.savedSearchZone;
            if (typeof Tmus.savedRootCursor === "number" && Tmus.savedRootCursor > 0)
                rootCursor = Tmus.savedRootCursor;
            clampRootCursors();
            clampFrameCursor();
        } finally {
            restoringSession = false;
        }
    }

    function clearSearchExplicit() {
        searchDebounce.stop();
        header.searchText = "";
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

    Component.onCompleted: restoreSessionState()

    onViewStackChanged: persistSessionState()
    onSearchZoneChanged: persistSessionState()
    onRootCursorChanged: persistSessionState()
    onFrameCursorChanged: if (stackDepth > 0) persistSessionState()
    onFrameSubTabChanged: if (stackDepth > 0) persistSessionState()

    function switchRootTab(target) {
        noteKeyboardNav();
        closeContextMenu();
        searchDebounce.stop();
        if (header.searchText.length > 0 || (Tmus.query && Tmus.query.length > 0)) {
            header.searchText = "";
            if (typeof Tmus.clearSearch === "function") Tmus.clearSearch();
            else Tmus.search("");
        }
        viewStack = [];
        const next = target || (rootTab === "library" ? "queue" : "library");
        rootTab = next;
        Tmus.tab = next;
        rootCursor = 0;
        persistSessionState();
        root.forceActiveFocus();
        if (root.active) {
            if (next === "library") Tmus.refreshLibrary();
            else Tmus.refreshQueue();
            rootList.scheduleRestore();
        }
    }

    function jumpToPlaying() {
        if (Tmus.queueIndex < 0)
            return;
        noteKeyboardNav();
        closeContextMenu();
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
        if (Tmus.tab !== "queue")
            Tmus.tab = "queue";
        rootCursor = Tmus.queueIndex;
        persistSessionState();
        root.forceActiveFocus();
        rootList.scheduleRestore();
    }

    // --- Playback & Track Actions ---
    function playContextList(tracks, startIdx) {
        const ids = [];
        let start = -1;
        for (let i = 0; i < tracks.length; ++i) {
            const id = keyOfEntry(tracks[i]);
            if (!id) continue;
            if (i === startIdx) start = ids.length;
            ids.push(id);
        }
        if (!ids.length)
            return;
        if (start < 0)
            start = Math.min(startIdx, ids.length - 1);
        Tmus.send(["play-context", ids.join(","), "--start", String(start)]);
    }

    function extractArtistSummary(obj) {
        if (!obj) return null;
        let prov = "";
        let aid = "";
        if (typeof obj.provider === "string" && obj.provider.length > 0 && typeof obj.id === "string" && obj.id.length > 0) {
            prov = obj.provider;
            aid = obj.id;
        } else if (obj.id && typeof obj.id === "object" && obj.id.provider && obj.id.id) {
            prov = String(obj.id.provider);
            aid = String(obj.id.id);
        } else if (typeof obj.id === "string" && obj.id.indexOf(":") > 0) {
            const idx = obj.id.indexOf(":");
            prov = obj.id.slice(0, idx);
            aid = obj.id.slice(idx + 1);
        }
        if (!prov || !aid) return null;
        return { provider: prov, artistId: aid, name: obj.name || "" };
    }

    function activateRootItem(index) {
        if (searching && searchZone === "artists") {
            const target = extractArtistSummary(searchArtists[artistStripCursor]);
            if (target)
                pushArtist(target.provider, target.artistId, target.name, false, false);
            return;
        }
        const entry = rootRows[index];
        if (!entry)
            return;
        if (searching)
            playContextList(rootRows, index);
        else if (rootTab === "library")
            pushPlaylist(entry);
        else
            Tmus.send(["queue-goto", String(index)]);
    }

    function activateFrameItem() {
        if (activeViewType === "artist") {
            const prof = Tmus.artistProfile;
            if (!prof) return;
            if (frameSubTab === 0) {
                const tracks = prof.top_tracks ?? [];
                if (tracks.length > 0)
                    playContextList(tracks, frameCursor);
            } else if (frameSubTab === 1) {
                const rel = (prof.releases ?? [])[frameCursor];
                if (rel) pushRelease(rel, prof.name || topFrame.title);
            } else if (frameSubTab === 2) {
                const target = extractArtistSummary((prof.related_artists ?? [])[frameCursor]);
                if (target)
                    pushArtist(target.provider, target.artistId, target.name, false, false);
            }
            return;
        }
        if (activeViewType === "release") {
            const tracks = Tmus.releaseTracks ?? [];
            const tr = tracks[frameCursor];
            if (!tr) return;
            if (typeof Tmus.playRelease === "function")
                Tmus.playRelease(Tmus.keyOf(tr.id));
            else
                playContextList(tracks, frameCursor);
            return;
        }
        if (activeViewType === "playlist") {
            const tracks = Tmus.playlistTracks ?? [];
            const tr = tracks[frameCursor];
            if (!tr) return;
            Tmus.send(["play-playlist", Tmus.playlistId, "--track", Tmus.keyOf(tr.id)]);
        }
    }

    function currentTrackForAction() {
        if (activeViewType === "artist") {
            if (frameSubTab !== 0) return null;
            return (Tmus.artistProfile?.top_tracks ?? [])[frameCursor] ?? null;
        }
        if (activeViewType === "release")
            return (Tmus.releaseTracks ?? [])[frameCursor] ?? null;
        if (activeViewType === "playlist")
            return (Tmus.playlistTracks ?? [])[frameCursor] ?? null;
        if (searching && searchZone === "artists")
            return null;
        if (!searching && rootTab === "library")
            return null;
        const e = rootRows[rootCursor];
        return e ? trackOf(e) : null;
    }

    function triggerRadioForTrack(track) {
        if (!track) return;
        if (typeof Tmus.startRadio === "function") {
            Tmus.startRadio(track);
            return;
        }
        const k = Tmus.keyOf(track.id);
        if (k) Tmus.send(["radio", k]);
    }

    function triggerArtistRadio() {
        const prof = Tmus.artistProfile;
        if (!prof) return;
        if (prof.radio_seed) {
            if (typeof Tmus.startRadio === "function") Tmus.startRadio(prof.radio_seed);
            else Tmus.send(["radio", Tmus.keyOf(prof.radio_seed)]);
            return;
        }
        const first = (prof.top_tracks ?? [])[0];
        if (first) triggerRadioForTrack(first);
    }

    function openTrackContextMenu(track, idx, localX, localY) {
        if (!track) return;
        contextTrack = track;
        contextIndex = idx;
        const rating = Tmus.ratingOf(track.id);
        const items = [
            { action: "play", icon: "play_arrow", text: "Play now", hint: "Enter" }
        ];
        if (activeViewType !== "artist")
            items.push({ action: "artist", icon: "person", text: "Go to artist", hint: "A" });
        items.push({ action: "radio", icon: "radio", text: "Start radio", hint: "R" });
        items.push({ action: "like", icon: "favorite", text: rating === "liked" ? "Remove like" : "Like track", hint: "L" });
        items.push({ action: "dislike", icon: "heart_broken", text: rating === "disliked" ? "Remove dislike" : "Dislike track", hint: "D" });
        items.push({ action: "copy", icon: "content_copy", text: "Copy title", hint: "" });

        contextMenu.items = items;
        contextMenu.current = 0;
        const menuH = items.length * 34 + 12;
        const clampedX = Math.max(8, Math.min(localX, root.width - contextMenu.width - 8));
        const flipped = localY + menuH > root.height - 8;
        contextMenu.flipped = flipped;
        contextMenu.x = clampedX;
        contextMenu.y = flipped ? Math.max(8, localY - menuH) : localY;
        contextMenu.open = true;
    }

    function closeContextMenu() {
        contextMenu.open = false;
    }

    function runContextAction(action) {
        const tr = contextTrack;
        const idx = contextIndex;
        closeContextMenu();
        if (!tr) return;
        if (action === "play") {
            if (stackDepth === 0) activateRootItem(idx);
            else {
                frameCursor = idx;
                activateFrameItem();
            }
        } else if (action === "artist") {
            openArtistFromTrack(tr);
        } else if (action === "radio") {
            triggerRadioForTrack(tr);
        } else if (action === "like") {
            Tmus.toggleLike(tr.id);
        } else if (action === "dislike") {
            Tmus.toggleDislike(tr.id);
        } else if (action === "copy") {
            const label = Tmus.trackLabel(tr) || tr.title || "";
            if (label) Quickshell.execDetached(["wl-copy", "--", label]);
        }
    }

    // --- Reconciled NORMAL Mode Keyboard Router (local-linux-keyboard-ui) ---
    function handleKey(event) {
        if (contextMenu.open && contextMenu.handleKey(event))
            return;

        const ctrl = !!(event.modifiers & Qt.ControlModifier);
        const shift = !!(event.modifiers & Qt.ShiftModifier);
        const alt = !!(event.modifiers & Qt.AltModifier);
        const meta = !!(event.modifiers & Qt.MetaModifier);
        const bare = !ctrl && !alt && !meta;
        const plain = bare && !shift;
        const scan = event.nativeScanCode;
        const ch = (event.text || "").toLowerCase();

        // Allowlist: Ctrl+Up/Down MUST bubble to MediaShade volume control
        if (ctrl && !alt && !meta && (event.key === Qt.Key_Up || event.key === Qt.Key_Down)) {
            event.accepted = false;
            return;
        }

        // Escape: close menu -> pop stack -> root.back() (NEVER clears search or cancels in-flight request!)
        if (event.key === Qt.Key_Escape) {
            if (!event.isAutoRepeat) {
                if (stackDepth > 0)
                    popView();
                else
                    root.back();
            }
            event.accepted = true;
            return;
        }

        // Backspace: pop 1 view level, OR explicitly clear active root search
        if (event.key === Qt.Key_Backspace && bare) {
            if (!event.isAutoRepeat) {
                if (stackDepth > 0)
                    popView();
                else if (searching)
                    clearSearchExplicit();
            }
            event.accepted = true;
            return;
        }

        // Vertical navigation (hold-repeat enabled): Down/Up, J/K (scans 44/45, RU о/л)
        if (event.key === Qt.Key_Down || (plain && (event.key === Qt.Key_J || scan === 44 || ch === "о"))) {
            moveVertical(1);
            event.accepted = true;
            return;
        }
        if (event.key === Qt.Key_Up || (plain && (event.key === Qt.Key_K || scan === 45 || ch === "л"))) {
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
        if (event.key === Qt.Key_End && !event.isAutoRepeat) {
            moveVertical(99999);
            event.accepted = true;
            return;
        }

        // Horizontal navigation: Left / Right
        if (event.key === Qt.Key_Left && bare) {
            moveHorizontal(-1, event.isAutoRepeat);
            event.accepted = true;
            return;
        }
        if (event.key === Qt.Key_Right && bare) {
            moveHorizontal(1, event.isAutoRepeat);
            event.accepted = true;
            return;
        }

        // Tab / Shift+Tab: Root (Queue<->Library) | Search (Artists<->Tracks) | Artist (sub-tabs)
        if (event.key === Qt.Key_Tab || event.key === Qt.Key_Backtab) {
            if (!event.isAutoRepeat) {
                const rev = event.key === Qt.Key_Backtab || shift;
                if (activeViewType === "artist") {
                    setArtistSubTab((frameSubTab + (rev ? 2 : 1)) % 3);
                } else if (stackDepth === 0 && searching) {
                    if (searchArtists.length > 0 && rootRows.length > 0)
                        searchZone = searchZone === "artists" ? "tracks" : "artists";
                } else if (stackDepth === 0) {
                    switchRootTab(rootTab === "library" ? "queue" : "library");
                }
            }
            event.accepted = true;
            return;
        }

        // 1 / 2 / 3 (scans 10/11/12): direct Artist sub-tab jump
        if (plain && activeViewType === "artist" && (
            event.key === Qt.Key_1 || scan === 10 ||
            event.key === Qt.Key_2 || scan === 11 ||
            event.key === Qt.Key_3 || scan === 12
        )) {
            if (!event.isAutoRepeat) {
                const idx = (event.key === Qt.Key_1 || scan === 10) ? 0
                    : (event.key === Qt.Key_2 || scan === 11) ? 1 : 2;
                setArtistSubTab(idx);
            }
            event.accepted = true;
            return;
        }

        // Return / Enter: primary activate
        if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
            if (!event.isAutoRepeat) {
                if (stackDepth === 0) activateRootItem(rootCursor);
                else activateFrameItem();
            }
            event.accepted = true;
            return;
        }

        // A (scan 38, RU ф): Open Artist Profile for selected track
        if (plain && (event.key === Qt.Key_A || scan === 38 || ch === "ф")) {
            if (!event.isAutoRepeat) {
                if (stackDepth === 0 && searching && searchZone === "artists") {
                    activateRootItem(artistStripCursor);
                } else {
                    const tr = currentTrackForAction();
                    if (tr) openArtistFromTrack(tr);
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

        // / (scan 61, RU .) or Ctrl+F (scan 41, RU а): enter SEARCH mode
        if ((bare && (event.key === Qt.Key_Slash || scan === 61 || ch === ".")) ||
            (ctrl && !alt && !meta && (event.key === Qt.Key_F || scan === 41 || ch === "а"))) {
            if (!event.isAutoRepeat)
                openSearchMode();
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

        // D (scan 40, RU в): Toggle Dislike (MUST stay Dislike)
        if (plain && (event.key === Qt.Key_D || scan === 40 || ch === "в")) {
            if (!event.isAutoRepeat) {
                const tr = currentTrackForAction();
                if (tr) Tmus.toggleDislike(tr.id);
            }
            event.accepted = true;
            return;
        }

        // C (scan 54, RU с): Cycle catalog provider (stop debounce to avoid double-fire)
        if (plain && (event.key === Qt.Key_C || scan === 54 || ch === "с")) {
            if (!event.isAutoRepeat) {
                searchDebounce.stop();
                Tmus.cycleSource();
            }
            event.accepted = true;
            return;
        }

        // G (scan 42, RU п): Jump to currently playing track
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

        // Menu / Shift+F10: Context menu for selected track
        if (event.key === Qt.Key_Menu || (shift && event.key === Qt.Key_F10)) {
            if (!event.isAutoRepeat) {
                const tr = currentTrackForAction();
                if (tr)
                    openTrackContextMenu(tr, stackDepth === 0 ? rootCursor : frameCursor, root.width - 230, 140);
            }
            event.accepted = true;
            return;
        }
    }

    Keys.onPressed: event => root.handleKey(event)

    // --- Reactive Sync with Tmus Singleton ---
    onRootRowsChanged: clampRootCursors()
    onSearchArtistsChanged: clampRootCursors()

    onActiveChanged: {
        resetMouseTracking();
        closeContextMenu();
        if (!active) {
            // Flush uncommitted search text before hiding so background search finishes cleanly
            const pendingQ = header.searchText.trim();
            if (searchDebounce.running || (pendingQ.length > 0 && pendingQ !== (Tmus.query ?? ""))) {
                searchDebounce.stop();
                if (pendingQ.length > 0)
                    Tmus.search(pendingQ);
            } else {
                searchDebounce.stop();
            }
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
        rootTab = Tmus.tab === "library" ? "library" : "queue";
        if (stackDepth === 0 && !searching) {
            if (rootTab === "library") Tmus.refreshLibrary();
            else Tmus.refreshQueue();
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

        function onTabChanged() {
            if (Tmus.tab === "queue" || Tmus.tab === "library") {
                if (root.stackDepth === 0) {
                    root.rootTab = Tmus.tab;
                    root.rootCursor = 0;
                    root.noteKeyboardNav();
                    if (root.active) {
                        if (Tmus.tab === "library") Tmus.refreshLibrary();
                        else Tmus.refreshQueue();
                        rootList.scheduleRestore();
                    }
                }
            }
        }
        function onSourceChanged() {
            if (!root.active) return;
            searchDebounce.stop();
            root.rootCursor = 0;
            root.artistStripCursor = 0;
            root.noteKeyboardNav();
            if (root.query.length > 0)
                Tmus.search(root.query);
            else if (root.rootTab === "library")
                Tmus.refreshLibrary();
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
            // and clicking outside search cleanly transitions SEARCH -> NORMAL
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
                spacing: root.compact ? 8 : 10

                // 1. Header: Tabs / Breadcrumbs + Source Switcher + Mode-Aware Search Capsule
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
                    showSourceSwitcher: root.stackDepth === 0 && (root.searching || root.rootTab === "library")
                    canJumpPlaying: root.canJumpPlaying
                    playingInView: root.playingInView
                    countText: root.countText
                    placeholderText: root.stackDepth > 0
                        ? "Search tracks, artists…"
                        : "Search tracks, artists…  ( / )"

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

                    onSearchFocusEntered: {
                        root.closeContextMenu();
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
                        }
                    }
                    onCommitSearch: {
                        // CRITICAL FIX: Enter in search commits & switches to NORMAL — NEVER plays track #1!
                        searchDebounce.stop();
                        const q = header.searchText.trim();
                        if (q.length > 0) {
                            if (root.stackDepth > 0)
                                root.viewStack = [];
                            if (q !== (Tmus.query ?? ""))
                                Tmus.search(q);
                            root.searchZone = root.searchArtists.length > 0 ? "artists" : "tracks";
                            root.artistStripCursor = 0;
                            root.rootCursor = 0;
                        }
                        root.persistSessionState();
                        root.forceActiveFocus();
                    }
                    onQuickPlayFirst: {
                        // Ctrl+Enter: play first track ONLY if fresh & loaded
                        const q = header.searchText.trim();
                        if (!Tmus.searchLoading && root.searchTracks.length > 0 && q.length > 0 && q === (Tmus.query ?? "")) {
                            root.searchZone = "tracks";
                            root.rootCursor = 0;
                            root.playContextList(root.searchTracks, 0);
                            root.forceActiveFocus();
                        }
                    }
                    onExitSearch: {
                        // Esc in SEARCH: flush pending query if needed and blur -> NORMAL, preserving query & results!
                        const q = header.searchText.trim();
                        if (searchDebounce.running || (q.length > 0 && q !== (Tmus.query ?? ""))) {
                            searchDebounce.stop();
                            if (q.length > 0)
                                Tmus.search(q);
                        }
                        root.persistSessionState();
                        root.forceActiveFocus();
                    }
                    onMoveIntoResults: {
                        searchDebounce.stop();
                        const q = header.searchText.trim();
                        if (q.length > 0 && q !== (Tmus.query ?? ""))
                            Tmus.search(q);
                        if (q.length > 0 && root.stackDepth > 0)
                            root.viewStack = [];
                        root.searchZone = (q.length > 0 && root.searchArtists.length > 0) ? "artists" : "tracks";
                        root.artistStripCursor = 0;
                        root.rootCursor = 0;
                        root.persistSessionState();
                        root.forceActiveFocus();
                    }
                    onClearSearch: root.clearSearchExplicit()
                }

                // 2. View Stage (animated push/pop container)
                Item {
                    id: viewStageWrap

                    width: parent.width
                    implicitHeight: root.activeViewType === "root"
                        ? rootViewCol.implicitHeight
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
                            duration: 190
                            easing.type: Easing.BezierSpline
                            easing.bezierCurve: Theme.emphasizedDecel
                        }
                        NumberAnimation {
                            id: viewFadeAnim
                            target: viewStage
                            property: "opacity"
                            to: 1
                            duration: 180
                            easing.type: Easing.OutCubic
                        }

                        // VIEW A: Root (Queue | Library | Dual-Zone Search Results)
                        Column {
                            id: rootViewCol

                            visible: root.activeViewType === "root"
                            width: parent.width
                            spacing: root.compact ? 6 : 8

                            // Matching Artists Horizontal Strip (Search only)
                            TmusArtistStrip {
                                id: artistStrip

                                visible: root.searching && root.searchArtists.length > 0
                                width: parent.width
                                artists: root.searchArtists
                                focusedZone: root.searching && root.searchZone === "artists"
                                cursor: root.artistStripCursor
                                compact: root.compact
                                reducedMotion: root.reducedMotion

                                onCursorHovered: idx => {
                                    root.searchZone = "artists";
                                    root.artistStripCursor = idx;
                                }
                                onArtistActivated: art => {
                                    const target = root.extractArtistSummary(art);
                                    if (target)
                                        root.pushArtist(target.provider, target.artistId, target.name, false, false);
                                }
                            }

                            // Section Header for Tracks in Search mode
                            Item {
                                visible: root.searching && (root.searchTracks.length > 0 || !!Tmus.searchLoading)
                                width: parent.width
                                height: 16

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
                                    text: "click artist or press A for profile"
                                    font.pixelSize: 10
                                    font.weight: Font.Normal
                                    color: Qt.alpha(Theme.subtext, 0.68)
                                }
                            }

                            // Primary Track / Playlist List Viewport (stable min height prevents 48px jump!)
                            Item {
                                id: rootListWrap

                                readonly property real targetHeight: {
                                    if (root.searching && artistStrip.visible)
                                        return Math.max((root.rowHeight + 2) * (root.compact ? 3 : 5), root.baseListHeight - artistStrip.implicitHeight - 28);
                                    return root.baseListHeight;
                                }

                                width: parent.width
                                height: targetHeight

                                // Skeleton during async Search or Library load
                                TmusSkeleton {
                                    visible: root.rootRows.length === 0 && (
                                        (root.searching && !!Tmus.searchLoading) ||
                                        (!root.searching && root.rootTab === "library" && !!Tmus.libraryLoading)
                                    )
                                    width: parent.width
                                    mode: "tracks"
                                    compact: root.compact
                                    reducedMotion: root.reducedMotion
                                }

                                // Empty / Error State
                                Column {
                                    anchors.centerIn: parent
                                    spacing: 8
                                    visible: root.rootRows.length === 0 && !(
                                        (root.searching && !!Tmus.searchLoading) ||
                                        (!root.searching && root.rootTab === "library" && !!Tmus.libraryLoading)
                                    )

                                    Icon {
                                        anchors.horizontalCenter: parent.horizontalCenter
                                        text: root.searching ? "search_off" : (root.rootTab === "library" ? "library_music" : "queue_music")
                                        font.pixelSize: 28
                                        color: Qt.alpha(Theme.subtext, 0.55)
                                    }

                                    Label {
                                        anchors.horizontalCenter: parent.horizontalCenter
                                        text: {
                                            if (root.searching)
                                                return (Tmus.searchError || Tmus.lastError) ? ("Search failed: " + (Tmus.searchError || Tmus.lastError)) : "No matching tracks";
                                            if (root.rootTab === "library")
                                                return Tmus.libraryError ? ("Library error: " + Tmus.libraryError) : "No playlists in library";
                                            return "Queue is empty — press / to search";
                                        }
                                        font.pixelSize: 13
                                        color: Theme.subtext
                                    }
                                }

                                // Scroll edge hairlines
                                Rectangle {
                                    anchors.top: parent.top
                                    width: parent.width
                                    height: 1
                                    z: 3
                                    color: Qt.alpha(Theme.text, 0.10)
                                    opacity: rootList.count > 0 && !rootList.atYBeginning ? 1 : 0
                                    Behavior on opacity { NumberAnimation { duration: 140 } }
                                }
                                Rectangle {
                                    anchors.bottom: parent.bottom
                                    width: parent.width
                                    height: 1
                                    z: 3
                                    color: Qt.alpha(Theme.text, 0.10)
                                    opacity: rootList.count > 0 && !rootList.atYEnd ? 1 : 0
                                    Behavior on opacity { NumberAnimation { duration: 140 } }
                                }

                                ListView {
                                    id: rootList

                                    readonly property var tracks: root.rootRows
                                    property string trackedKey: root.searching ? "" : root.rootTab
                                    property bool restoring: false
                                    property bool hadUserScroll: false
                                    property int pendingIndex: -1
                                    property real pendingOffset: -1
                                    property int settledCount: 0

                                    function currentScrollOffset() {
                                        if (count <= 0) return 0;
                                        const cy = contentY;
                                        const oy = originY;
                                        return Math.max(0, cy - oy);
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
                                        if (root.rootRows !== tracks || trackedKey === "" || count !== settledCount) return;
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
                                        if (root.searching || root.rootTab !== "queue" || Tmus.queueIndex < 0)
                                            return false;
                                        if (!root.queueScrollManual)
                                            return true;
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
                                        if (pendingIndex < 0 && pendingOffset < 0)
                                            return;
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
                                    visible: tracks.length > 0
                                    clip: true
                                    spacing: 2
                                    model: (root.active || root.visible) ? tracks.length : 0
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
                                        opacity: hovered || pressed || rootList.moving ? 1 : 0.32
                                        Behavior on opacity { NumberAnimation { duration: 150 } }
                                        onPressedChanged: {
                                            if (pressed) rootList.noteUserScroll();
                                            else rootList.flushUserScroll();
                                        }
                                        background: null
                                        contentItem: Rectangle {
                                            implicitWidth: 4
                                            radius: 2
                                            color: rootVbar.pressed ? Theme.accent : Qt.alpha(Theme.subtext, rootVbar.hovered ? 0.7 : 0.42)
                                        }
                                    }

                                    delegate: TmusTrackRow {
                                        required property int index
                                        readonly property var itemEntry: rootList.tracks[index] ?? ({})
                                        readonly property var itemTrack: root.trackOf(itemEntry)
                                        readonly property string itemKey: Tmus.keyOf(itemTrack?.id)
                                        readonly property bool isLibRow: !root.searching && root.rootTab === "library"
                                        readonly property bool isPlayingItem: !isLibRow && (
                                            (!root.searching && root.rootTab === "queue" && index === Tmus.queueIndex) ||
                                            (Tmus.trackId.length > 0 && itemKey === Tmus.trackId)
                                        )

                                        width: rootList.width
                                        rowHeight: root.rowHeight
                                        numberWidth: root.numberWidth
                                        entry: itemEntry
                                        rowIndex: index
                                        selected: (!root.searching || root.searchZone === "tracks") && index === root.rootCursor
                                        playing: isPlayingItem
                                        isPlayingAudio: Tmus.playing
                                        compact: root.compact
                                        reducedMotion: root.reducedMotion
                                        rateable: !isLibRow
                                        showProviderBadge: (Tmus.source ?? "") === "" || (!root.searching && root.rootTab === "queue")
                                        showArtistAction: !isLibRow
                                        subtitleOverride: isLibRow ? (itemEntry.subtitle || "Playlist") : ""
                                        rating: { void Tmus.ratingsVersion; return isLibRow ? "none" : Tmus.ratingOf(itemTrack?.id); }

                                        onHovered: (item, x, y) => root.hoverRootRow(item, x, y, index)
                                        onActivated: {
                                            root.rootCursor = index;
                                            if (root.searching) root.searchZone = "tracks";
                                            root.activateRootItem(index);
                                        }
                                        onArtistClicked: root.openArtistFromTrack(itemTrack)
                                        onRadioClicked: root.triggerRadioForTrack(itemTrack)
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

                        // VIEW B: Artist Profile View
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
                            listHeight: Math.max(root.compact ? 190 : 270, root.baseListHeight - (root.compact ? 120 : 146))

                            onSubTabSelected: tab => root.setArtistSubTab(tab)
                            onPlayAll: shuffle => {
                                if (typeof Tmus.playArtistAll === "function")
                                    Tmus.playArtistAll(shuffle);
                                else if (Tmus.artistProfile?.top_tracks?.length > 0)
                                    root.playContextList(Tmus.artistProfile.top_tracks, 0);
                            }
                            onStartRadio: root.triggerArtistRadio()
                            onTrackActivated: idx => {
                                root.frameCursor = idx;
                                root.activateFrameItem();
                            }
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
                                if (target)
                                    root.pushArtist(target.provider, target.artistId, target.name, false, false);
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

                        // VIEW C: Release / Album / Playlist Detail View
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
                            listHeight: Math.max(root.compact ? 200 : 280, root.baseListHeight - (root.compact ? 68 : 78))

                            onPlayAll: {
                                if (isRel && typeof Tmus.playRelease === "function")
                                    Tmus.playRelease("");
                                else if (!isRel && Tmus.playlistId)
                                    Tmus.send(["play-playlist", Tmus.playlistId]);
                                else if (tracks.length > 0)
                                    root.playContextList(tracks, 0);
                            }
                            onArtistClicked: {
                                // If we came from an artist profile directly beneath us, pop back to it!
                                if (root.stackDepth >= 2 && root.viewStack[root.stackDepth - 2].type === "artist")
                                    root.popView();
                                else if (tracks.length > 0)
                                    root.openArtistFromTrack(tracks[0]);
                            }
                            onTrackActivated: idx => {
                                root.frameCursor = idx;
                                root.activateFrameItem();
                            }
                            onTrackArtist: tr => root.openArtistFromTrack(tr)
                            onTrackRadio: tr => root.triggerRadioForTrack(tr)
                            onTrackLike: tr => Tmus.cycleRate(tr?.id)
                            onTrackContextMenu: (tr, idx, gx, gy) => {
                                root.frameCursor = idx;
                                const p = releaseView.mapToItem(root, gx, gy);
                                root.openTrackContextMenu(tr, idx, p.x, p.y);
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

                // 3. Focus-Gated, Mode-Reactive Keycap Footer
                TmusKeyFooter {
                    width: parent.width
                    shown: root.hasKeyboardFocus
                    compact: root.compact
                    hints: root.footerHints
                    statusNote: root.footerStatusNote
                }
            }
        }
    }

    // Track Right-Click / Menu Context Popover
    TmusContextMenu {
        id: contextMenu

        z: 20
        reducedMotion: root.reducedMotion
        onTriggered: action => root.runContextAction(action)
        onClosed: root.closeContextMenu()
    }

    // Keyboard navigation priority guard against tiny pointer jitter
    Timer {
        id: keyboardLock
        interval: 200
    }

    // Search debounce (strictly guarded against inactive/cleared state)
    Timer {
        id: searchDebounce
        interval: 320
        onTriggered: {
            if (!root.active)
                return;
            const q = header.searchText.trim();
            if (!q.length)
                return;
            Tmus.search(q);
        }
    }
}
