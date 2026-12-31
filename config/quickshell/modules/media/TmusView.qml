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
    property bool persistSession: !compact
    property bool hideMiniPlayer: false
    property real maxHeight: 0
    signal back
    signal closeRequested
    signal typing

    // Exposed to MediaPopout & MediaShade
    readonly property bool inSearchMode: header.searchActiveFocus || localFilterInput.activeFocus || playlistPicker.open
    readonly property bool hasTransientOverlay: contextMenu.open || playlistPicker.open
    readonly property bool hasKeyboardFocus: root.activeFocus || header.searchActiveFocus || localFilterInput.activeFocus || playlistPicker.open
    readonly property bool reducedMotion: Theme.speed <= 0 || Settings.motion === "fade"
    readonly property bool suggestMatchesInput: {
        if (!header.searchActiveFocus)
            return false;
        const cur = header.searchText.trim().toLowerCase();
        const sq = (Tmus.suggestQuery || "").trim().toLowerCase();
        if (cur.length < 2 || sq.length < 2)
            return false;
        if ((Tmus.suggestSource || "") !== (Tmus.source || ""))
            return false;
        return cur === sq;
    }

    readonly property bool typingActive: active && inSearchMode
    onTypingActiveChanged: Sfx.typingIn("tmus", typingActive)

    readonly property bool _activePersistent: active && persistSession
    on_ActivePersistentChanged: {
        if (Tmus.hasActivePersistentView !== undefined)
            Tmus.hasActivePersistentView = _activePersistent;
    }

    // Vim `gg` pending chord state (450ms window)
    property bool gPending: false
    function cancelGChord() {
        gPending = false;
        gChordTimer.stop();
    }

    Component.onDestruction: {
        Sfx.typingIn("tmus", false);
        if (persistSession) {
            if (Tmus.hasActivePersistentView !== undefined)
                Tmus.hasActivePersistentView = false;
            if (root.active && root.sessionRestored && TmusRouter.ready) {
                persistSessionState(true);
                TmusRouter.flush();
            }
        }
    }

    // --- View Stack & Navigation State ---
    property var viewStack: []
    readonly property int stackDepth: viewStack.length
    readonly property var topFrame: stackDepth > 0 ? viewStack[stackDepth - 1] : null
    readonly property string activeViewType: topFrame ? topFrame.type : "root"

    // Root tab: "foryou" | "queue" | "library"
    property string rootTab: persistSession
        ? TmusRouter.activeTab
        : (Tmus.tab === "library" ? "library" : (Tmus.tab === "foryou" ? "foryou" : "queue"))
    readonly property string query: header.searchText.trim()
    readonly property bool searching: query.length > 0 && stackDepth === 0

    // Search Scope: "all" | "tracks" | "artists" | "albums" | "playlists"
    property string searchScope: "all"
    readonly property var searchArtists: Tmus.searchArtists ?? []
    readonly property var searchTracks: Tmus.searchTracks ?? Tmus.results ?? []
    readonly property var searchAlbums: Tmus.searchAlbums ?? []
    readonly property var searchPlaylists: Tmus.searchPlaylists ?? []

    // Search launchpad keyboard state & one-shot flags
    property bool launchpadActive: false
    property int launchpadCursor: -1
    property bool pendingQuickPlayFirst: false
    property bool pendingSearchInitialZone: false
    property string lastSearchedQuery: ""
    property bool suppressNextQueueRestore: false

    // Inline local filter (`f` key)
    property bool localFilterOpen: false
    readonly property string localFilterText: localFilterInput.text

    // Root rows with optional shuffle order & local filter (Queue / Library / Search)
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
        const isQueue = stackDepth === 0 && !searching && rootTab === "queue";
        const filterable = stackDepth === 0 && !searching && (rootTab === "queue" || rootTab === "library");
        const q = (localFilterOpen && filterable) ? localFilterText.trim().toLowerCase() : "";
        const useOrder = isQueue && !!Tmus.shuffle && Array.isArray(Tmus.queueOrder) && Tmus.queueOrder.length === list.length;
        const out = [];
        for (let i = 0; i < list.length; ++i) {
            const origIdx = useOrder ? Number(Tmus.queueOrder[i]) : i;
            if (origIdx < 0 || origIdx >= list.length)
                continue;
            const entry = list[origIdx] ?? ({});
            if (q.length > 0) {
                const t = entry.track ? entry.track : entry;
                const hay = (String(t.title || entry.title || "") + " " + String(Array.isArray(t.artists) ? t.artists.join(" ") : (t.artists || ""))).toLowerCase();
                if (!hay.includes(q)) continue;
            }
            out.push({ entry: entry, origIndex: origIdx });
        }
        return out;
    }

    // Focus zone within Search Results (All scope): "artists" | "tracks"
    property string searchZone: "tracks"
    property int artistStripCursor: 0
    property int rootCursor: 0
    property string rootSelectedKey: ""
    property var rootCursors: ({ queue: 0, library: 0, search: 0 })

    // For You tab state (parent-controlled for full session persistence)
    property int forYouSubTab: 0
    property bool forYouDiscover: false
    property string forYouZone: "tracks"
    property int forYouArtistCursor: 0
    property int forYouCursor: 0
    property string forYouSelectedKey: ""
    property var forYouCursors: ({ mix: 0, discover: 0, home: 0, vault: 0 })
    property var forYouSelectedKeys: ({ mix: "", discover: "", home: "", vault: "" })
    property var forYouScrollMemory: ({ mix: 0, discover: 0, home: 0, vault: 0, artistsX: 0 })

    // Active pushed-frame cursor / sub-tab / filters
    property int frameCursor: 0
    property string frameSelectedKey: ""
    property string pendingFrameSelectedKey: ""
    property int pendingFrameCursor: -1
    property int frameSubTab: 0
    property string scFeedKind: "reposts"
    property string frameReleaseKindFilter: "all"
    property var frameSubTabState: ({})

    // Saved root snapshot when pushing depth 0 -> 1
    property int savedRootCursor: 0
    property string savedRootSelectedKey: ""
    property int savedArtistCursor: 0
    property string savedSearchZone: "tracks"
    property real savedRootScroll: 0
    property bool savedFromSearch: false

    // Scroll & playing tracking (compatible with MediaShade IPC diagnostics)
    property var scrollMemory: ({})
    property bool queueScrollManual: false
    property string queueManualTrackKey: ""
    readonly property string playingTrackKey: Tmus.trackId || ""
    readonly property bool canJumpPlaying: Tmus.queueIndex >= 0 && (Tmus.queue ? Tmus.queue.length > 0 : false)
    readonly property int playingDisplayIndex: {
        if (stackDepth > 0 || searching || rootTab !== "queue" || localFilterOpen || Tmus.queueIndex < 0)
            return -1;
        for (let i = 0; i < rootDisplayRows.length; ++i) {
            if (rootDisplayRows[i].origIndex === Tmus.queueIndex)
                return i;
        }
        return -1;
    }
    readonly property real scrollOffset: rootList.scrollOffset

    function activeScrollOffset() {
        if (stackDepth > 0 && topFrame) {
            return topFrame.type === "artist"
                ? artistView.currentScrollOffset()
                : releaseView.currentScrollOffset();
        }
        if (!searching && rootTab === "foryou") {
            const cur = typeof forYouView.currentScrollOffsets === "function" ? forYouView.currentScrollOffsets() : null;
            const fk = forYouModeKey(forYouSubTab, forYouDiscover);
            return (cur && typeof cur[fk] === "number") ? cur[fk] : (forYouScrollMemory[fk] ?? 0);
        }
        if (rootListWrap.isGridScope)
            return searchGrid.currentScrollOffset();
        return rootList.currentScrollOffset();
    }
    readonly property bool playingInView: {
        if (playingDisplayIndex < 0 || !canJumpPlaying || rootList.height <= 0)
            return false;
        const top = rootList.scrollOffset;
        const step = rowHeight + rowSpacing;
        const rowTop = playingDisplayIndex * step;
        const rowBottom = rowTop + rowHeight;
        return rowTop >= top - 2 && rowBottom <= top + rootList.height + 2;
    }

    // Dimensions
    readonly property int rowHeight: compact ? 46 : 58
    readonly property int rowSpacing: compact ? 2 : 4
    readonly property int visibleRows: compact ? 5 : 7
    readonly property int numberWidth: Math.max(22, String(Math.max(1, rawRootRows ? rawRootRows.length : 1)).length * 9 + 4)
    readonly property real baseListHeight: {
        const ideal = (rowHeight + rowSpacing) * visibleRows;
        if (!compact && maxHeight > 0)
            return Math.min(ideal, Math.max((rowHeight + rowSpacing) * 3, maxHeight - 140));
        return ideal;
    }

    // Mouse hover vs keyboard lock
    property bool mouseActive: false
    property point lastCursor: Qt.point(-1, -1)
    property string _lastHoverTag: ""

    // Context menu & collab picker mode
    property string menuMode: "track" // "track" | "playlist" | "collab" | "alt"
    property var contextTrack: null
    property var contextPlaylist: null
    property int contextIndex: -1
    property int contextOrigIndex: -1
    property bool awaitingArtistResolve: false

    implicitHeight: outerCard.implicitHeight

    // --- Public API (called by MediaShade.qml & MediaPopout.qml) ---
    function dismissTransientOverlay() {
        if (playlistPicker.open) {
            playlistPicker.dismiss();
            root.forceActiveFocus();
            return true;
        }
        if (contextMenu.open) {
            closeContextMenu();
            root.forceActiveFocus();
            return true;
        }
        return false;
    }

    function openSearchMode() {
        cancelGChord();
        closeContextMenu();
        closeLocalFilter();
        launchpadActive = false;
        launchpadCursor = -1;
        // Save outgoing route's latest scroll/cursor BEFORE search text is edited so Alt+Left restores it exactly!
        if (persistSession && sessionRestored && TmusRouter.ready)
            persistSessionState(false, { replaceHistory: true });
        root.typing();
        header.focusSearch(true);
    }

    function focusSearch() {
        openSearchMode();
    }

    function openCurrentTrackArtist() {
        cancelGChord();
        closeContextMenu();
        if (Tmus.track) {
            openArtistFromTrack(Tmus.track, false);
        } else if (Players.current?.trackArtist) {
            Tmus.openArtistForTrack({
                artists: [Players.current.trackArtist],
                id: { provider: Tmus.trackProvider || Tmus.source || "ytmusic", id: "" }
            }, root.persistSession);
        }
    }

    function forYouModeKey(sub, disc) {
        if (sub === 0) return disc ? "discover" : "mix";
        if (sub === 1) return "home";
        return "vault";
    }

    function syncForYouScrollMemory(fromDeactivate) {
        if (!(root.active || !!fromDeactivate) || !root.visible || stackDepth > 0 || searching || rootTab !== "foryou" || !forYouView.visible)
            return;
        if (typeof forYouView.currentScrollOffsets !== "function")
            return;
        const cur = forYouView.currentScrollOffsets();
        if (!cur || typeof cur !== "object")
            return;
        const next = Object.assign({}, forYouScrollMemory);
        const activeKey = forYouModeKey(forYouSubTab, forYouDiscover);
        if (forYouSubTab === 0) {
            if (forYouView.activeTrackCount() > 0 && typeof cur[activeKey] === "number")
                next[activeKey] = cur[activeKey];
            if (forYouView.artistsForYou.length > 0 && typeof cur.artistsX === "number")
                next.artistsX = cur.artistsX;
        } else if (forYouSubTab === 1) {
            if (Tmus.homeShelves && Tmus.homeShelves.length > 0 && typeof cur.home === "number")
                next.home = cur.home;
        } else if (forYouSubTab === 2) {
            if (forYouView.activeTrackCount() > 0 && typeof cur.vault === "number")
                next.vault = cur.vault;
        }
        forYouScrollMemory = next;
    }

    // --- Helpers ---
    function resetMouseTracking() {
        mouseActive = false;
        lastCursor = Qt.point(-1, -1);
        _lastHoverTag = "";
        keyboardLock.stop();
    }

    function noteKeyboardNav() {
        mouseActive = false;
        keyboardLock.restart();
    }

    function cursorMoved(item, x, y) {
        if (contextMenu.open || playlistPicker.open)
            return false;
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

    function _noteHoverTag(tag) {
        if (tag !== _lastHoverTag) {
            _lastHoverTag = tag;
            Sfx.play("hoverPop");
        }
    }

    // Passive mouse hover NEVER mutates persisted selection cursors (rootCursor / frameCursor / forYouCursor).
    // Selection remains strictly keyboard/click-driven so moving the mouse toward Close never hijacks track position.
    function hoverRootRow(item, x, y, index) {
        if (!cursorMoved(item, x, y))
            return;
        if (index >= 0 && index < rootDisplayRows.length)
            _noteHoverTag("root:" + (searching ? ("search:" + searchScope) : rootTab) + ":" + index);
    }

    function hoverForYouRow(item, x, y, index) {
        if (!cursorMoved(item, x, y))
            return;
        if (index >= 0)
            _noteHoverTag("fy:" + forYouSubTab + ":" + (forYouDiscover ? 1 : 0) + ":" + index);
    }

    function hoverForYouArtist(item, x, y, index) {
        if (!cursorMoved(item, x, y))
            return;
        if (index >= 0 && index < forYouView.artistsForYou.length)
            _noteHoverTag("fyArt:" + index);
    }

    function hoverSearchArtist(item, x, y, index) {
        if (!cursorMoved(item, x, y))
            return;
        if (index >= 0 && index < searchArtists.length)
            _noteHoverTag("sArt:" + index);
    }

    function hoverFrameItem(item, x, y, index) {
        if (!cursorMoved(item, x, y))
            return;
        if (index >= 0)
            _noteHoverTag("frame:" + activeViewType + ":" + frameSubTab + ":" + index);
    }

    function trackOf(entry) {
        return entry && entry.track ? entry.track : (entry ?? ({}));
    }

    function keyOfEntry(entry) {
        const t = trackOf(entry);
        return Tmus.keyOf(t?.id || t);
    }

    function currentRootKeyAt(idx) {
        if (!rootDisplayRows || idx < 0 || idx >= rootDisplayRows.length)
            return "";
        return keyOfEntry(rootDisplayRows[idx]?.entry);
    }

    function currentForYouKeyAt(idx) {
        const list = forYouView.activeTrackList();
        if (!list || idx < 0 || idx >= list.length)
            return "";
        return keyOfEntry(list[idx]);
    }

    function currentFrameItemsAndKeyFn() {
        if (activeViewType === "artist") {
            if (frameSubTab === artistView.tabTracks) {
                return {
                    items: artistView.displayedTopTracks ?? [],
                    keyFn: row => Tmus.keyOf(row?.track?.id || row?.track)
                };
            }
            if (artistView.isSoundCloud && frameSubTab === artistView.tabScFeed) {
                return {
                    items: Tmus.artistFeedTracks ?? [],
                    keyFn: tr => keyOfEntry(tr)
                };
            }
            if (frameSubTab === artistView.tabReleases) {
                return {
                    items: artistView.filteredReleases ?? [],
                    keyFn: rel => Tmus.keyOf(rel?.id || rel)
                };
            }
            if (frameSubTab === artistView.tabRelated) {
                return {
                    items: Tmus.artistProfile?.related_artists ?? [],
                    keyFn: art => Tmus.keyOf(art)
                };
            }
            return { items: [], keyFn: null };
        }
        if (activeViewType === "release" || activeViewType === "playlist") {
            return {
                items: releaseView.displayedRows ?? [],
                keyFn: row => Tmus.keyOf(row?.track?.id || row?.track)
            };
        }
        return { items: [], keyFn: null };
    }

    function currentFrameKeyAt(idx) {
        const spec = currentFrameItemsAndKeyFn();
        if (!spec.items || idx < 0 || idx >= spec.items.length || !spec.keyFn)
            return "";
        return spec.keyFn(spec.items[idx], idx) || "";
    }

    function captureRootSelectionKey() {
        const k = currentRootKeyAt(rootCursor);
        if (k)
            rootSelectedKey = k;
    }

    function captureForYouSelectionKey() {
        const k = currentForYouKeyAt(forYouCursor);
        if (k) {
            forYouSelectedKey = k;
            const fk = forYouModeKey(forYouSubTab, forYouDiscover);
            const nextMap = Object.assign({}, forYouSelectedKeys);
            nextMap[fk] = k;
            forYouSelectedKeys = nextMap;
        }
    }

    function captureFrameSelectionKey() {
        clearPendingFrameSelection();
        const k = currentFrameKeyAt(frameCursor);
        if (k)
            frameSelectedKey = k;
    }

    function clearPendingFrameSelection() {
        pendingFrameSelectedKey = "";
        pendingFrameCursor = -1;
    }

    function activeFrameHasMoreOrLoading() {
        if (activeViewType === "playlist")
            return !!(Tmus.playlistNext || Tmus.playlistLoading || Tmus.playlistLoadingMore);
        if (activeViewType === "release")
            return !!(Tmus.releaseNext || Tmus.releaseLoading || Tmus.releaseMoreLoading);
        return false;
    }

    function isCurrentlyOnSearchRoute() {
        if (root.stackDepth > 0)
            return false;
        if (root.persistSession && TmusRouter.ready)
            return TmusRouter.currentRouteUrl.startsWith("/search");
        return root.lastSearchedQuery.length > 0;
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
            Tmus.openArtistForTrack(track, root.persistSession);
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
        contextPlaylist = null;
        contextMenu.headerText = "SELECT ARTIST";
        contextMenu.items = items;
        contextMenu.current = 0;
        root.forceActiveFocus();
        placeContextMenu(-1, -1, 224);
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
        contextPlaylist = null;
        contextMenu.headerText = "MATCHES ON OTHER SERVICE";
        contextMenu.items = items;
        contextMenu.current = 0;
        root.forceActiveFocus();
        placeContextMenu(-1, -1, 290);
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
        if (contextMenu.open) {
            const base = [
                { key: "j/k", label: "move" },
                { key: "Enter", label: "select" }
            ];
            if (menuMode === "collab" || menuMode === "alt")
                base.push({ key: "1-9", label: "quick" });
            base.push({ key: "Esc", label: "close" });
            return base;
        }
        if (localFilterOpen && localFilterInput.activeFocus) {
            return [
                { key: "Enter", label: "list" },
                { key: "Ctrl+j/k", label: "move" },
                { key: "Esc", label: "clear filter" }
            ];
        }
        if (launchpadActive && stackDepth === 0 && !searching) {
            return [
                { key: "j/k", label: "move" },
                { key: "Enter", label: "open" },
                { key: "Esc", label: "back" }
            ];
        }
        if (inSearchMode) {
            if (!searching && stackDepth === 0 && launchpad.visible) {
                return [
                    { key: "↓/Ctrl+j", label: "launchpad" },
                    { key: "Enter", label: "search" },
                    { key: "Tab", label: "source" },
                    { key: "Esc", label: "normal" }
                ];
            }
            const isContainer = searchScope === "albums" || searchScope === "playlists";
            return [
                { key: "Enter", label: "browse" },
                { key: "Ctrl+j/k", label: "move" },
                { key: "Ctrl+l", label: isContainer ? "open" : "artist" },
                { key: "Tab", label: "source" },
                { key: "Ctrl+U", label: "clear" },
                { key: "Esc", label: "normal" }
            ];
        }
        const escHint = localFilterOpen
            ? { key: "Esc", label: "clear filter" }
            : { key: "Esc", label: "close" };
        if (activeViewType === "artist") {
            const isTrackTab = frameSubTab === artistView.tabTracks || (artistView.isSoundCloud && frameSubTab === artistView.tabScFeed);
            const isGrid = !compact && (frameSubTab === artistView.tabReleases || frameSubTab === artistView.tabRelated);
            return [
                { key: isGrid ? "hjkl" : "j/k", label: "move" },
                { key: "Enter", label: isTrackTab ? "play" : "open" },
                { key: "Ctrl+h", label: "back" },
                { key: "v", label: "SC↔YTM" },
                { key: "y", label: "link" },
                escHint
            ];
        }
        if (activeViewType === "release" || activeViewType === "playlist") {
            return [
                { key: "j/k", label: "move" },
                { key: "Enter", label: "play" },
                { key: "Ctrl+l", label: "artist" },
                { key: "Ctrl+h", label: "back" },
                { key: "Ctrl+r", label: "refresh" },
                { key: "y", label: "link" },
                escHint
            ];
        }
        if (searching) {
            const isArtistSel = searchScope === "artists" || (searchScope === "all" && searchZone === "artists");
            const isContainer = searchScope === "albums" || searchScope === "playlists";
            const isGrid = !compact && (searchScope === "artists" || searchScope === "albums");
            const availScopes = 1
                + (searchTracks.length > 0 ? 1 : 0)
                + (searchArtists.length > 0 ? 1 : 0)
                + (searchAlbums.length > 0 ? 1 : 0)
                + (searchPlaylists.length > 0 ? 1 : 0);
            const out = [
                { key: isGrid ? "hjkl" : (searchScope === "all" && searchZone === "artists" ? "h/l" : "j/k"), label: "move" },
                { key: "Enter", label: isArtistSel ? "artist" : (isContainer ? "open" : "play") },
                { key: "Ctrl+l", label: isContainer ? "open" : "artist" }
            ];
            if (availScopes > 1)
                out.push({ key: "1-" + availScopes, label: "scope" });
            out.push({ key: "Bksp", label: "clear" });
            out.push(escHint);
            return out;
        }
        if (rootTab === "foryou") {
            if (forYouSubTab === 0 && forYouZone === "artists") {
                return [
                    { key: "h/l", label: "move" },
                    { key: "Enter", label: "artist" },
                    { key: "1-3", label: "tab" },
                    { key: "y", label: "link" },
                    escHint
                ];
            }
            if (forYouSubTab === 1 && forYouView.activeTrackCount() === 0) {
                return [
                    { key: "1-3", label: "tab" },
                    { key: "Ctrl+r", label: "refresh" },
                    { key: "/", label: "search" },
                    escHint
                ];
            }
            return [
                { key: "j/k", label: "move" },
                { key: "Enter", label: "play" },
                { key: "Ctrl+l", label: "artist" },
                { key: "1-3", label: "tab" },
                { key: "p", label: "playlist" },
                escHint
            ];
        }
        if (rootTab === "library") {
            return [
                { key: "j/k", label: "move" },
                { key: "Enter", label: "open" },
                { key: "f", label: "filter" },
                { key: "/", label: "search" },
                { key: "Tab", label: "switch" },
                escHint
            ];
        }
        return [
            { key: "j/k", label: "move" },
            { key: "Enter", label: "play" },
            { key: "Ctrl+l", label: "artist" },
            { key: "x", label: "rm" },
            { key: "p", label: "playlist" },
            escHint
        ];
    }

    readonly property string footerStatusNote: {
        if (!Tmus.streaming)
            return "tmusd offline — reconnecting…";
        if (root.gPending)
            return "g…  (press g again for top)";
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

    // --- Canonical Session Persistence across MediaShade hide / LazyLoader cool / Reload ---
    property bool restoringSession: false
    property bool sessionRestored: false
    property bool _syncingStack: false
    property bool _navTransaction: false
    property bool _applyingRouterNav: false

    function persistSessionState(fromDeactivate, routerOpts) {
        if (!persistSession || restoringSession || _syncingStack || _navTransaction)
            return;
        // Strict guard: never write to TmusRouter before sessionRestored && TmusRouter.ready
        if (!sessionRestored || !TmusRouter.ready)
            return;
        if (!root.active && !fromDeactivate)
            return;
        const canReadLive = (root.active || !!fromDeactivate) && root.visible;

        if (canReadLive && stackDepth === 0) {
            if (!searching && rootTab === "foryou") {
                syncForYouScrollMemory(!!fromDeactivate);
                const fk = forYouModeKey(forYouSubTab, forYouDiscover);
                const nextFyC = Object.assign({}, forYouCursors);
                nextFyC[fk] = forYouCursor;
                forYouCursors = nextFyC;
                const fyKey = currentForYouKeyAt(forYouCursor);
                if (fyKey) {
                    forYouSelectedKey = fyKey;
                    const nextFyK = Object.assign({}, forYouSelectedKeys);
                    nextFyK[fk] = fyKey;
                    forYouSelectedKeys = nextFyK;
                }
            } else {
                const rk = searching ? "search" : rootTab;
                const nextRC = Object.assign({}, rootCursors);
                nextRC[rk] = rootCursor;
                rootCursors = nextRC;
                const rKey = currentRootKeyAt(rootCursor);
                if (rKey)
                    rootSelectedKey = rKey;
                if (rootListWrap.isGridScope) {
                    if (searchGrid.visible && searchGrid.count > 0 && !searchGrid.restoring && searchGrid.pendingOffset < 0) {
                        const nextSM = Object.assign({}, scrollMemory);
                        nextSM.searchGrid = searchGrid.currentScrollOffset();
                        scrollMemory = nextSM;
                    }
                } else if (rootList.visible && rootList.count > 0 && !rootList.restoring && rootList.pendingIndex < 0 && rootList.pendingOffset < 0) {
                    const nextSM = Object.assign({}, scrollMemory);
                    nextSM[rk] = rootList.currentScrollOffset();
                    scrollMemory = nextSM;
                }
            }
        }

        const copy = viewStack.slice();
        if (copy.length > 0) {
            const top = Object.assign({}, copy[copy.length - 1]);
            const hasPendingFrame = (top.type === "playlist" || top.type === "release")
                && (pendingFrameSelectedKey.length > 0 || pendingFrameCursor >= 0);
            if (hasPendingFrame) {
                // Preserve deep-paginated target identity & cursor while waiting for remaining pages
                top.cursor = pendingFrameCursor >= 0 ? pendingFrameCursor : (top.cursor ?? 0);
                top.selectedKey = pendingFrameSelectedKey || frameSelectedKey || top.selectedKey || "";
            } else {
                const liveFrameKey = canReadLive ? (currentFrameKeyAt(frameCursor) || frameSelectedKey) : frameSelectedKey;
                if (liveFrameKey)
                    frameSelectedKey = liveFrameKey;
                top.cursor = frameCursor;
                top.selectedKey = frameSelectedKey || top.selectedKey || "";
            }
            top.subTab = frameSubTab;
            top.scFeedKind = scFeedKind;
            top.releaseKindFilter = frameReleaseKindFilter;
            const stMap = Object.assign({}, top.subTabState ?? ({}), frameSubTabState);
            if (canReadLive && currentFrameCount() > 0 && !hasPendingFrame) {
                const isArt = top.type === "artist";
                const viewVisible = isArt ? artistView.visible : releaseView.visible;
                const viewPending = isArt ? artistView.pendingScrollOffset : releaseView.pendingScrollOffset;
                if (viewVisible && !(viewPending >= 0)) {
                    const curOff = isArt ? artistView.currentScrollOffset() : releaseView.currentScrollOffset();
                    top.scrollOffset = curOff;
                    stMap[String(frameSubTab)] = {
                        cursor: frameCursor,
                        selectedKey: top.selectedKey,
                        scrollOffset: curOff
                    };
                }
            }
            top.subTabState = stMap;
            copy[copy.length - 1] = top;

            // Atomic in-place writeback so <10s reopen & hidden-event saves never read stale 0!
            _syncingStack = true;
            try {
                frameSubTabState = stMap;
                viewStack = copy;
            } finally {
                _syncingStack = false;
            }
        }

        const isSearchingRoot = stackDepth === 0 && header.searchText.trim().length > 0;
        const rkCur = isSearchingRoot ? "search" : rootTab;
        const fkCur = forYouModeKey(forYouSubTab, forYouDiscover);
        const curScrollVal = (!isSearchingRoot && rootTab === "foryou")
            ? (forYouScrollMemory[fkCur] ?? 0)
            : (scrollMemory[rkCur] ?? savedRootScroll ?? 0);
        const curCursorVal = (!isSearchingRoot && rootTab === "foryou")
            ? forYouCursor
            : rootCursor;
        const curSelectedVal = (!isSearchingRoot && rootTab === "foryou")
            ? (forYouSelectedKey || forYouSelectedKeys[fkCur] || "")
            : rootSelectedKey;

        const wsPatch = {
            stack: copy,
            searchText: header.searchText,
            searchScope: searchScope,
            searchZone: searchZone,
            artistStripCursor: artistStripCursor,
            cursor: curCursorVal,
            selectedKey: curSelectedVal,
            scrollOffset: curScrollVal,
            scrollGridOffset: scrollMemory.searchGrid ?? 0,
            rootSnapshot: {
                cursor: savedRootCursor,
                selectedKey: savedRootSelectedKey,
                artistCursor: savedArtistCursor,
                searchZone: savedSearchZone,
                scroll: savedRootScroll,
                gridScroll: scrollMemory.searchGrid ?? 0,
                fromSearch: savedFromSearch
            },
            forYouSubTab: forYouSubTab,
            forYouDiscover: forYouDiscover,
            forYouZone: forYouZone,
            forYouArtistCursor: forYouArtistCursor,
            forYouCursors: Object.assign({}, forYouCursors),
            forYouSelectedKeys: Object.assign({}, forYouSelectedKeys),
            forYouScroll: Object.assign({}, forYouScrollMemory),
            queueScrollManual: queueScrollManual,
            queueManualTrackKey: queueManualTrackKey
        };

        const opts = Object.assign({}, routerOpts || ({}));
        if (fromDeactivate) {
            opts.flush = true;
            if (!opts.recordReason)
                opts.replaceHistory = true;
        }

        _applyingRouterNav = true;
        try {
            TmusRouter.updateWorkspace(rootTab, wsPatch, opts);
        } finally {
            _applyingRouterNav = false;
        }
    }

    function restoreSessionState(forceReload) {
        if (!persistSession)
            return;
        if (!TmusRouter.ready)
            return;
        if (sessionRestored && !forceReload)
            return;
        restoringSession = true;
        _navTransaction = true;
        try {
            const tab = TmusRouter.activeTab;
            const ws = TmusRouter.currentWorkspace;
            const wsFy = TmusRouter.workspaces?.foryou ?? ws;
            const wsQ = TmusRouter.workspaces?.queue ?? ws;
            const wsLib = TmusRouter.workspaces?.library ?? ws;

            rootTab = tab;
            if (Tmus.tab !== tab)
                Tmus.tab = tab;

            const savedText = typeof ws.searchText === "string" ? ws.searchText : "";
            if (forceReload || (header.searchText.length === 0 && savedText.length > 0)) {
                header.searchText = savedText;
                lastSearchedQuery = savedText.trim();
            }
            searchScope = typeof ws.searchScope === "string" && ws.searchScope.length > 0 ? ws.searchScope : "all";
            searchZone = ws.searchZone === "artists" ? "artists" : "tracks";
            artistStripCursor = typeof ws.artistStripCursor === "number" && ws.artistStripCursor >= 0 ? ws.artistStripCursor : 0;

            const isWsSearching = savedText.trim().length > 0;
            rootCursors = {
                queue: wsQ.cursor ?? 0,
                library: wsLib.cursor ?? 0,
                search: isWsSearching ? (ws.cursor ?? 0) : 0
            };
            scrollMemory = {
                queue: wsQ.scrollOffset ?? 0,
                library: wsLib.scrollOffset ?? 0,
                search: isWsSearching ? (ws.scrollOffset ?? 0) : 0,
                searchGrid: ws.scrollGridOffset ?? 0
            };
            queueScrollManual = !!wsQ.queueScrollManual;
            queueManualTrackKey = typeof wsQ.queueManualTrackKey === "string" ? wsQ.queueManualTrackKey : "";

            forYouSubTab = Math.max(0, Math.min(2, wsFy.forYouSubTab ?? 0));
            forYouDiscover = !!wsFy.forYouDiscover;
            forYouZone = wsFy.forYouZone === "artists" ? "artists" : "tracks";
            forYouArtistCursor = wsFy.forYouArtistCursor ?? 0;
            forYouCursors = Object.assign({ mix: 0, discover: 0, home: 0, vault: 0 }, wsFy.forYouCursors || ({}));
            forYouSelectedKeys = Object.assign({ mix: "", discover: "", home: "", vault: "" }, wsFy.forYouSelectedKeys || ({}));
            forYouScrollMemory = Object.assign({ mix: 0, discover: 0, home: 0, vault: 0, artistsX: 0 }, wsFy.forYouScroll || ({}));

            const fk = forYouModeKey(forYouSubTab, forYouDiscover);
            forYouCursor = forYouCursors[fk] ?? 0;
            forYouSelectedKey = forYouSelectedKeys[fk] ?? "";

            const srcStack = Array.isArray(ws.stack) ? ws.stack : [];
            if ((viewStack.length === 0 || forceReload) && srcStack.length > 0) {
                viewStack = srcStack.slice();
                const top = viewStack[viewStack.length - 1];
                frameSubTab = top.subTab ?? 0;
                frameCursor = top.cursor ?? 0;
                frameSelectedKey = typeof top.selectedKey === "string" ? top.selectedKey : "";
                if ((top.type === "playlist" || top.type === "release") && (frameSelectedKey.length > 0 || frameCursor > 0)) {
                    pendingFrameSelectedKey = frameSelectedKey;
                    pendingFrameCursor = frameCursor;
                } else {
                    clearPendingFrameSelection();
                }
                scFeedKind = top.scFeedKind || "reposts";
                frameReleaseKindFilter = top.releaseKindFilter || "all";
                frameSubTabState = top.subTabState ? Object.assign({}, top.subTabState) : ({});
                if (top.type === "artist")
                    artistView.restoreScrollOffset(top.scrollOffset ?? 0, frameSubTab);
                else
                    releaseView.restoreScrollOffset(top.scrollOffset ?? 0);
            } else if (forceReload && srcStack.length === 0) {
                viewStack = [];
                frameSubTab = 0;
                frameCursor = 0;
                frameSelectedKey = "";
                clearPendingFrameSelection();
                scFeedKind = "reposts";
                frameReleaseKindFilter = "all";
                frameSubTabState = ({});
            }

            const snap = ws.rootSnapshot;
            const fromSearch = snap && typeof snap.fromSearch === "boolean"
                ? snap.fromSearch
                : isWsSearching;
            const rk = fromSearch ? "search" : rootTab;
            rootCursor = typeof ws.cursor === "number" ? ws.cursor : (rootCursors[rk] ?? 0);
            rootSelectedKey = typeof ws.selectedKey === "string" ? ws.selectedKey : "";

            if (snap && typeof snap === "object") {
                savedRootCursor = typeof snap.cursor === "number" ? snap.cursor : rootCursor;
                savedRootSelectedKey = typeof snap.selectedKey === "string" ? snap.selectedKey : rootSelectedKey;
                savedArtistCursor = typeof snap.artistCursor === "number" ? snap.artistCursor : artistStripCursor;
                savedSearchZone = typeof snap.searchZone === "string" && snap.searchZone.length > 0 ? snap.searchZone : searchZone;
                savedRootScroll = typeof snap.scroll === "number" ? snap.scroll : (scrollMemory[rk] ?? 0);
                savedFromSearch = fromSearch;
            } else {
                savedRootScroll = scrollMemory[rk] ?? 0;
                savedRootCursor = rootCursor;
                savedRootSelectedKey = rootSelectedKey;
                savedArtistCursor = artistStripCursor;
                savedSearchZone = searchZone;
                savedFromSearch = fromSearch;
            }

            if (stackDepth === 0 && !searching && rootTab === "foryou" && typeof forYouView.restoreScrollOffsets === "function")
                forYouView.restoreScrollOffsets(forYouScrollMemory);
            clampRootCursors();
            clampFrameCursor();
            sessionRestored = true;
        } finally {
            _navTransaction = false;
            restoringSession = false;
        }
    }

    // Re-hydrate singleton data & scroll offsets on EVERY active:true (survives >10s cool, restarts, and MediaPopout swaps)
    function hydrateRestoredView() {
        if (!root.active)
            return;
        if (stackDepth > 0 && topFrame) {
            if (topFrame.type === "artist") {
                if (typeof Tmus.openArtist === "function" && (Tmus.artistKey !== topFrame.key || !Tmus.artistProfile))
                    Tmus.openArtist(topFrame.provider, topFrame.artistId, topFrame.title || "", false);
                if (topFrame.provider === "soundcloud" && frameSubTab === 1 && typeof Tmus.loadArtistFeed === "function") {
                    const feedEmpty = !(Tmus.artistFeedTracks && Tmus.artistFeedTracks.length > 0);
                    if (Tmus.artistFeedKey !== topFrame.key || Tmus.artistFeedKind !== scFeedKind || feedEmpty)
                        Tmus.loadArtistFeed(topFrame.key, scFeedKind, false);
                }
                artistView.restoreScrollOffset(topFrame.scrollOffset ?? 0, frameSubTab);
            } else if (topFrame.type === "release") {
                // Always call Tmus.openRelease() so TTL freshness is verified
                const relMeta = topFrame.meta || (topFrame.key ? { id: topFrame.key, title: topFrame.title || "" } : null);
                if (typeof Tmus.openRelease === "function" && relMeta)
                    Tmus.openRelease(relMeta, false);
                releaseView.restoreScrollOffset(topFrame.scrollOffset ?? 0);
            } else if (topFrame.type === "playlist") {
                // Always call Tmus.openPlaylist() so playlistLikedVersion / playlistsStructureVersion freshness is verified!
                const plMeta = topFrame.meta || (topFrame.key ? { id: topFrame.key, title: topFrame.title || "" } : null);
                if (plMeta)
                    Tmus.openPlaylist(plMeta);
                releaseView.restoreScrollOffset(topFrame.scrollOffset ?? 0);
            }
            return;
        }
        const q = query;
        if (q.length > 0) {
            const allEmpty = searchTracks.length === 0 && searchArtists.length === 0
                && searchAlbums.length === 0 && searchPlaylists.length === 0;
            if (Tmus.query !== q || (allEmpty && !Tmus.searchLoading))
                Tmus.search(q);
            if (rootListWrap.isGridScope)
                searchGrid.scheduleRestore(scrollMemory.searchGrid ?? 0);
            else
                rootList.scheduleRestore();
            return;
        }
        if (rootTab === "foryou") {
            if (forYouSubTab === 1 && typeof Tmus.refreshHome === "function")
                Tmus.refreshHome(false);
            else if (typeof Tmus.refreshRecommend === "function")
                Tmus.refreshRecommend(false);
            if (typeof forYouView.restoreScrollOffsets === "function")
                forYouView.restoreScrollOffsets(forYouScrollMemory);
        } else if (rootTab === "library") {
            Tmus.refreshLibrary();
            rootList.scheduleRestore();
        } else {
            Tmus.refreshQueue();
            rootList.scheduleRestore();
        }
    }

    function clearSearchExplicit() {
        searchDebounce.stop();
        suggestDebounce.stop();
        _navTransaction = true;
        try {
            header.searchText = "";
            header.searchExpanded = false;
            searchScope = "all";
            lastSearchedQuery = "";
            pendingQuickPlayFirst = false;
            pendingSearchInitialZone = false;
            launchpadActive = false;
            launchpadCursor = -1;
            if (typeof Tmus.clearSearch === "function")
                Tmus.clearSearch();
            else
                Tmus.search("");
            searchZone = "tracks";
            artistStripCursor = 0;
            const nextSM = Object.assign({}, scrollMemory);
            nextSM.search = 0;
            nextSM.searchGrid = 0;
            scrollMemory = nextSM;
            rootCursor = rootCursors[rootTab] ?? 0;
            rootSelectedKey = "";
        } finally {
            _navTransaction = false;
        }
        persistSessionState(false, { recordReason: "searchClear" });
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

    Component.onCompleted: restoreSessionState(false)

    onViewStackChanged: {
        if (_syncingStack || _navTransaction) return;
        cancelGChord();
        closeContextMenu();
        persistSessionState();
    }
    onRootTabChanged: { cancelGChord(); closeContextMenu(); }
    onSearchZoneChanged: if (!_navTransaction) persistSessionState()
    onRootCursorChanged: if (!_navTransaction) persistSessionState()
    onForYouCursorChanged: if (!_navTransaction) persistSessionState()
    onForYouSubTabChanged: if (!_navTransaction) persistSessionState()
    onForYouDiscoverChanged: if (!_navTransaction) persistSessionState()
    onFrameCursorChanged: if (!_navTransaction && stackDepth > 0) persistSessionState()
    onFrameSubTabChanged: if (!_navTransaction && stackDepth > 0) persistSessionState()
    onLocalFilterTextChanged: { clampRootCursors(); clampFrameCursor(); }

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
            captureRootSelectionKey();
            savedRootCursor = rootCursor;
            savedRootSelectedKey = rootSelectedKey;
            savedArtistCursor = artistStripCursor;
            savedSearchZone = searchZone;
            savedFromSearch = searching;
            if (!searching && rootTab === "foryou") {
                syncForYouScrollMemory();
                captureForYouSelectionKey();
                const fk = forYouModeKey(forYouSubTab, forYouDiscover);
                const nextFyC = Object.assign({}, forYouCursors);
                nextFyC[fk] = forYouCursor;
                forYouCursors = nextFyC;
            } else {
                const rk = searching ? "search" : rootTab;
                const nextRC = Object.assign({}, rootCursors);
                nextRC[rk] = rootCursor;
                rootCursors = nextRC;
                const off = rootListWrap.isGridScope
                    ? searchGrid.currentScrollOffset()
                    : rootList.currentScrollOffset();
                savedRootScroll = off;
                const nextSM = Object.assign({}, scrollMemory);
                nextSM[rootListWrap.isGridScope ? "searchGrid" : rk] = off;
                scrollMemory = nextSM;
            }
            return;
        }
        captureFrameSelectionKey();
        const next = viewStack.slice();
        const top = Object.assign({}, next[next.length - 1]);
        top.cursor = frameCursor;
        top.selectedKey = frameSelectedKey || top.selectedKey || "";
        top.subTab = frameSubTab;
        top.scFeedKind = scFeedKind;
        top.releaseKindFilter = frameReleaseKindFilter;
        const curOff = top.type === "artist"
            ? artistView.currentScrollOffset()
            : releaseView.currentScrollOffset();
        top.scrollOffset = curOff;
        const stMap = Object.assign({}, frameSubTabState);
        stMap[String(frameSubTab)] = {
            cursor: frameCursor,
            selectedKey: top.selectedKey,
            scrollOffset: curOff
        };
        top.subTabState = stMap;
        next[next.length - 1] = top;
        viewStack = next;
    }

    function pushArtist(provider, artistId, name, forceRefresh, skipFetch) {
        if (!provider || !artistId) return;
        cancelGChord();
        closeContextMenu();
        closeLocalFilter();
        launchpadActive = false;
        launchpadCursor = -1;
        header.searchExpanded = false;
        const key = provider + ":" + artistId;
        if (topFrame && topFrame.type === "artist" && topFrame.key === key) {
            if (!skipFetch && forceRefresh && typeof Tmus.openArtist === "function")
                Tmus.openArtist(provider, artistId, name || topFrame.title, true);
            root.forceActiveFocus();
            return;
        }
        // Flush outgoing frame's live viewport to current history entry before pushing
        persistSessionState(false, { replaceHistory: true });
        _navTransaction = true;
        try {
            snapshotCurrentFrame();
            const frame = {
                type: "artist",
                key: key,
                provider: provider,
                artistId: String(artistId),
                title: name || "Artist",
                subTab: 0,
                cursor: 0,
                selectedKey: "",
                scrollOffset: 0,
                scFeedKind: "reposts",
                releaseKindFilter: "all",
                subTabState: ({})
            };
            viewStack = viewStack.concat([frame]);
            frameSubTab = 0;
            frameCursor = 0;
            frameSelectedKey = "";
            clearPendingFrameSelection();
            scFeedKind = "reposts";
            frameReleaseKindFilter = "all";
            frameSubTabState = ({});
            if (typeof artistView.resetScroll === "function")
                artistView.resetScroll();
        } finally {
            _navTransaction = false;
        }
        persistSessionState(false, { recordReason: "push" });
        animateViewTransition(1);
        if (!skipFetch && typeof Tmus.openArtist === "function")
            Tmus.openArtist(provider, String(artistId), name || "", !!forceRefresh);
        root.forceActiveFocus();
    }

    function pushRelease(releaseObj, artistName) {
        if (!releaseObj) return;
        cancelGChord();
        closeContextMenu();
        closeLocalFilter();
        launchpadActive = false;
        launchpadCursor = -1;
        header.searchExpanded = false;
        persistSessionState(false, { replaceHistory: true });
        _navTransaction = true;
        try {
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
                selectedKey: "",
                scrollOffset: 0,
                scFeedKind: "reposts",
                releaseKindFilter: "all",
                subTabState: ({})
            };
            viewStack = viewStack.concat([frame]);
            frameSubTab = 0;
            frameCursor = 0;
            frameSelectedKey = "";
            clearPendingFrameSelection();
            frameReleaseKindFilter = "all";
            frameSubTabState = ({});
            if (typeof releaseView.resetScroll === "function")
                releaseView.resetScroll();
        } finally {
            _navTransaction = false;
        }
        persistSessionState(false, { recordReason: "push" });
        animateViewTransition(1);
        if (typeof Tmus.openRelease === "function")
            Tmus.openRelease(releaseObj, false);
        else
            Tmus.openPlaylist(releaseObj);
        root.forceActiveFocus();
    }

    function pushPlaylist(entry) {
        if (!entry) return;
        cancelGChord();
        closeContextMenu();
        closeLocalFilter();
        launchpadActive = false;
        launchpadCursor = -1;
        header.searchExpanded = false;
        persistSessionState(false, { replaceHistory: true });
        _navTransaction = true;
        try {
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
                selectedKey: "",
                scrollOffset: 0,
                scFeedKind: "reposts",
                releaseKindFilter: "all",
                subTabState: ({})
            };
            viewStack = viewStack.concat([frame]);
            frameSubTab = 0;
            frameCursor = 0;
            frameSelectedKey = "";
            clearPendingFrameSelection();
            frameReleaseKindFilter = "all";
            frameSubTabState = ({});
            if (typeof releaseView.resetScroll === "function")
                releaseView.resetScroll();
        } finally {
            _navTransaction = false;
        }
        persistSessionState(false, { recordReason: "push" });
        animateViewTransition(1);
        Tmus.openPlaylist(entry);
        root.forceActiveFocus();
    }

    function popToDepth(targetDepth) {
        cancelGChord();
        closeContextMenu();
        closeLocalFilter();
        header.searchExpanded = false;
        if (targetDepth >= stackDepth) return;
        // Flush outgoing frame viewport to current history entry before popping
        persistSessionState(false, { replaceHistory: true });
        const clamped = Math.max(0, targetDepth);
        let restoredTop = null;
        _navTransaction = true;
        try {
            viewStack = viewStack.slice(0, clamped);
            if (clamped === 0) {
                if (root.persistSession && Tmus.tab === "tracks")
                    Tmus.tab = rootTab;
                rootCursor = savedRootCursor;
                rootSelectedKey = savedRootSelectedKey;
                artistStripCursor = savedArtistCursor;
                searchZone = savedSearchZone;
                frameSubTab = 0;
                frameCursor = 0;
                frameSelectedKey = "";
                clearPendingFrameSelection();
                frameSubTabState = ({});
                clampRootCursors();
            } else {
                restoredTop = viewStack[clamped - 1];
                frameSubTab = restoredTop.subTab ?? 0;
                frameCursor = restoredTop.cursor ?? 0;
                frameSelectedKey = typeof restoredTop.selectedKey === "string" ? restoredTop.selectedKey : "";
                if ((restoredTop.type === "playlist" || restoredTop.type === "release") && (frameSelectedKey.length > 0 || frameCursor > 0)) {
                    pendingFrameSelectedKey = frameSelectedKey;
                    pendingFrameCursor = frameCursor;
                } else {
                    clearPendingFrameSelection();
                }
                scFeedKind = restoredTop.scFeedKind || "reposts";
                frameReleaseKindFilter = restoredTop.releaseKindFilter || "all";
                frameSubTabState = restoredTop.subTabState ? Object.assign({}, restoredTop.subTabState) : ({});
            }
        } finally {
            _navTransaction = false;
        }

        persistSessionState(false, { recordReason: "pop" });
        animateViewTransition(-1);

        if (clamped === 0) {
            if (root.active) {
                if (searching) {
                    const allEmpty = searchTracks.length === 0 && searchArtists.length === 0
                        && searchAlbums.length === 0 && searchPlaylists.length === 0;
                    if (Tmus.query !== query || (allEmpty && !Tmus.searchLoading))
                        Tmus.search(query);
                } else if (rootTab === "foryou") {
                    if (forYouSubTab === 1) {
                        if ((!Tmus.homeShelves || Tmus.homeShelves.length === 0) && !Tmus.homeLoading && typeof Tmus.refreshHome === "function")
                            Tmus.refreshHome(false);
                    } else if (!Tmus.recommendFeed && !Tmus.recommendLoading && typeof Tmus.refreshRecommend === "function") {
                        Tmus.refreshRecommend(false);
                    }
                } else if (rootTab === "library") {
                    if ((!Tmus.library || Tmus.library.length === 0) && !Tmus.libraryLoading)
                        Tmus.refreshLibrary();
                } else if (!Tmus.queue || Tmus.queue.length === 0) {
                    Tmus.refreshQueue();
                }
            }
            if (!searching && rootTab === "foryou") {
                if (typeof forYouView.restoreScrollOffsets === "function")
                    forYouView.restoreScrollOffsets(forYouScrollMemory);
            } else if (rootListWrap.isGridScope) {
                const gridOff = scrollMemory.searchGrid ?? savedRootScroll ?? 0;
                searchGrid.scheduleRestore(gridOff);
            } else {
                rootList.scheduleRestore();
            }
        } else if (restoredTop) {
            if (restoredTop.type === "artist") {
                if (typeof Tmus.openArtist === "function" && Tmus.artistKey !== restoredTop.key)
                    Tmus.openArtist(restoredTop.provider, restoredTop.artistId, restoredTop.title, false);
                artistView.restoreScrollOffset(restoredTop.scrollOffset ?? 0, frameSubTab);
            } else if (restoredTop.type === "release") {
                if (typeof Tmus.openRelease === "function" && Tmus.releaseId !== restoredTop.key)
                    Tmus.openRelease(restoredTop.meta, false);
                releaseView.restoreScrollOffset(restoredTop.scrollOffset ?? 0);
            } else if (restoredTop.type === "playlist") {
                const plMeta = restoredTop.meta || (restoredTop.key ? { id: restoredTop.key, title: restoredTop.title || "" } : null);
                if (plMeta)
                    Tmus.openPlaylist(plMeta);
                releaseView.restoreScrollOffset(restoredTop.scrollOffset ?? 0);
            }
            clampFrameCursor();
        }
        root.forceActiveFocus();
    }

    function popView() {
        if (stackDepth > 0)
            popToDepth(stackDepth - 1);
    }

    // --- Cursor & Scroll Management (identity-based & non-destructive on len === 0 so async hydration preserves saved cursors) ---
    function clampRootCursors() {
        const tLen = rootDisplayRows ? rootDisplayRows.length : 0;
        if (tLen > 0) {
            const resolved = TmusRouter.resolveSelectionIndex(
                rootDisplayRows,
                rootSelectedKey,
                rootCursor,
                row => keyOfEntry(row?.entry)
            );
            if (resolved !== rootCursor)
                rootCursor = resolved;
            if (!rootSelectedKey) {
                const k = currentRootKeyAt(resolved);
                if (k) rootSelectedKey = k;
            }
        }

        const aLen = searchArtists ? searchArtists.length : 0;
        if (aLen > 0) {
            artistStripCursor = Math.max(0, Math.min(aLen - 1, artistStripCursor));
        } else if (!Tmus.searchLoading && searchZone === "artists") {
            searchZone = "tracks";
        }

        const fyArtLen = forYouView.artistsForYou ? forYouView.artistsForYou.length : 0;
        if (fyArtLen > 0) {
            forYouArtistCursor = Math.max(0, Math.min(fyArtLen - 1, forYouArtistCursor));
        } else if (!Tmus.recommendLoading && forYouZone === "artists") {
            forYouZone = "tracks";
        }

        const fyList = forYouView.activeTrackList();
        const fyLen = fyList ? fyList.length : 0;
        if (fyLen > 0) {
            const fk = forYouModeKey(forYouSubTab, forYouDiscover);
            const matchKey = forYouSelectedKey || forYouSelectedKeys[fk] || "";
            const resolvedFy = TmusRouter.resolveSelectionIndex(
                fyList,
                matchKey,
                forYouCursor,
                tr => keyOfEntry(tr)
            );
            if (resolvedFy !== forYouCursor)
                forYouCursor = resolvedFy;
            if (!forYouSelectedKey) {
                const fkVal = currentForYouKeyAt(resolvedFy);
                if (fkVal) forYouSelectedKey = fkVal;
            }
        }
    }

    function currentFrameCount() {
        if (activeViewType === "artist")
            return artistView.itemCountForTab(frameSubTab);
        if (activeViewType === "release" || activeViewType === "playlist")
            return releaseView.visibleCount();
        return 0;
    }

    function clampFrameCursor() {
        const spec = currentFrameItemsAndKeyFn();
        const n = spec.items ? spec.items.length : 0;
        const isPaged = activeViewType === "playlist" || activeViewType === "release";
        const hasPending = isPaged && (pendingFrameSelectedKey.length > 0 || pendingFrameCursor >= 0);

        if (hasPending) {
            let foundIdx = -1;
            if (n > 0 && pendingFrameSelectedKey.length > 0 && spec.keyFn) {
                for (let i = 0; i < n; ++i) {
                    if (spec.keyFn(spec.items[i], i) === pendingFrameSelectedKey) {
                        foundIdx = i;
                        break;
                    }
                }
            }
            if (foundIdx >= 0) {
                frameSelectedKey = pendingFrameSelectedKey;
                clearPendingFrameSelection();
                if (foundIdx !== frameCursor)
                    frameCursor = foundIdx;
                return;
            }
            // If more pages may still arrive (or page is loading), DO NOT overwrite saved identity/cursor in TmusRouter!
            if (activeFrameHasMoreOrLoading()) {
                if (n > 0) {
                    const visClamped = Math.max(0, Math.min(n - 1, pendingFrameCursor >= 0 ? pendingFrameCursor : frameCursor));
                    if (visClamped !== frameCursor) {
                        const prevTx = _navTransaction;
                        _navTransaction = true;
                        try {
                            frameCursor = visClamped;
                        } finally {
                            _navTransaction = prevTx;
                        }
                    }
                }
                return;
            }
            // All pages exhausted (or track removed): resolve fallback once and clear pending state
            const fbIdx = pendingFrameCursor >= 0 ? pendingFrameCursor : frameCursor;
            clearPendingFrameSelection();
            if (n > 0) {
                const resolved = Math.max(0, Math.min(n - 1, fbIdx));
                if (resolved !== frameCursor)
                    frameCursor = resolved;
                const k = currentFrameKeyAt(resolved);
                frameSelectedKey = k || "";
            }
            return;
        }

        if (n > 0) {
            const resolved = TmusRouter.resolveSelectionIndex(
                spec.items,
                frameSelectedKey,
                frameCursor,
                spec.keyFn
            );
            if (resolved !== frameCursor)
                frameCursor = resolved;
            if (!frameSelectedKey) {
                const k = currentFrameKeyAt(resolved);
                if (k) frameSelectedKey = k;
            }
        }
    }

    function jumpToTop() {
        noteKeyboardNav();
        if (stackDepth === 0) {
            if (!searching && rootTab === "foryou" && forYouSubTab === 0 && forYouZone === "artists") {
                forYouArtistCursor = 0;
                return;
            }
            if (searching && searchScope === "all" && searchZone === "artists") {
                artistStripCursor = 0;
                return;
            }
        }
        moveVertical(-99999);
    }

    function moveVertical(delta) {
        noteKeyboardNav();
        if (stackDepth === 0) {
            if (!searching && rootTab === "foryou") {
                if (forYouSubTab === 0 && forYouView.artistsForYou.length > 0) {
                    if (forYouZone === "artists") {
                        const fn = forYouView.activeTrackCount();
                        if (delta > 0 && fn > 0) {
                            forYouZone = "tracks";
                            forYouCursor = delta >= 99999 ? (fn - 1) : Math.min(fn - 1, Math.max(0, delta - 1));
                            captureForYouSelectionKey();
                            forYouView.positionAtCursor();
                        } else if (delta <= -99999) {
                            forYouArtistCursor = 0;
                        }
                        return;
                    }
                    if (delta === -1 && forYouCursor === 0) {
                        forYouZone = "artists";
                        return;
                    }
                }
                const fn = forYouView.activeTrackCount();
                if (fn <= 0) return;
                forYouCursor = Math.max(0, Math.min(fn - 1, forYouCursor + delta));
                captureForYouSelectionKey();
                forYouView.positionAtCursor();
                return;
            }

            if (searching && searchScope === "all" && searchArtists.length > 0) {
                if (searchZone === "artists") {
                    if (delta > 0 && rootDisplayRows.length > 0) {
                        searchZone = "tracks";
                        const len = rootDisplayRows.length;
                        rootCursor = delta >= 99999 ? (len - 1) : Math.min(len - 1, Math.max(0, delta - 1));
                        captureRootSelectionKey();
                        rootList.noteUserScroll();
                        rootList.positionViewAtIndex(rootCursor, ListView.Contain);
                    } else if (delta <= -99999) {
                        artistStripCursor = 0;
                    }
                    return;
                }
                if (delta === -1 && rootCursor === 0) {
                    searchZone = "artists";
                    return;
                }
            }

            if (searching && (searchScope === "artists" || searchScope === "albums")) {
                const gn = rootDisplayRows.length;
                if (gn <= 0) return;
                const stepG = compact ? delta : delta * 2;
                rootCursor = Math.max(0, Math.min(gn - 1, rootCursor + stepG));
                captureRootSelectionKey();
                searchGrid.noteUserScroll();
                searchGrid.positionViewAtIndex(rootCursor, GridView.Contain);
                return;
            }

            if (!rootDisplayRows || !rootDisplayRows.length) return;
            if (!searching && rootTab === "queue") {
                queueScrollManual = true;
                queueManualTrackKey = playingTrackKey;
            }
            const next = Math.max(0, Math.min(rootDisplayRows.length - 1, rootCursor + delta));
            rootCursor = next;
            captureRootSelectionKey();
            rootList.noteUserScroll();
            rootList.positionViewAtIndex(rootCursor, ListView.Contain);
            return;
        }

        const n = currentFrameCount();
        if (n <= 0) return;
        clearPendingFrameSelection();
        const isGrid = activeViewType === "artist" && (frameSubTab === artistView.tabReleases || frameSubTab === artistView.tabRelated) && !compact;
        const step = isGrid ? delta * 2 : delta;
        frameCursor = Math.max(0, Math.min(n - 1, frameCursor + step));
        captureFrameSelectionKey();
        if (activeViewType === "artist") artistView.positionAtCursor();
        else releaseView.positionAtCursor();
    }

    function isHorizontalItemZone() {
        if (stackDepth === 0) {
            if (!searching && rootTab === "foryou" && forYouSubTab === 0 && forYouZone === "artists")
                return true;
            if (searching && searchScope === "all" && searchZone === "artists")
                return true;
            if (!compact && searching && (searchScope === "artists" || searchScope === "albums"))
                return true;
            return false;
        }
        if (!compact && activeViewType === "artist" && (frameSubTab === artistView.tabReleases || frameSubTab === artistView.tabRelated))
            return true;
        return false;
    }

    function moveHorizontal(delta, isAutoRepeat, allowTabEdgeCycle) {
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
                    const col = rootCursor % 2;
                    if (delta > 0 && col === 0 && rootCursor + 1 < gn) {
                        rootCursor += 1;
                        captureRootSelectionKey();
                        searchGrid.noteUserScroll();
                        searchGrid.positionViewAtIndex(rootCursor, GridView.Contain);
                    } else if (delta < 0 && col === 1) {
                        rootCursor -= 1;
                        captureRootSelectionKey();
                        searchGrid.noteUserScroll();
                        searchGrid.positionViewAtIndex(rootCursor, GridView.Contain);
                    }
                }
            }
            return;
        }
        if (activeViewType === "artist") {
            const isGrid = (frameSubTab === artistView.tabReleases || frameSubTab === artistView.tabRelated) && !compact;
            if (isGrid) {
                const n = currentFrameCount();
                if (n > 0) {
                    const col = frameCursor % 2;
                    if (delta > 0 && col === 0 && frameCursor + 1 < n) {
                        frameCursor += 1;
                        captureFrameSelectionKey();
                        artistView.positionAtCursor();
                        return;
                    } else if (delta < 0 && col === 1) {
                        frameCursor -= 1;
                        captureFrameSelectionKey();
                        artistView.positionAtCursor();
                        return;
                    }
                }
                if (allowTabEdgeCycle && !isAutoRepeat)
                    setArtistSubTab((frameSubTab + delta + artistView.tabCount) % artistView.tabCount);
                return;
            }
            if (!isAutoRepeat)
                setArtistSubTab((frameSubTab + delta + artistView.tabCount) % artistView.tabCount);
        }
    }

    function setForYouSubTab(nextTab) {
        const clamped = Math.max(0, Math.min(2, nextTab));
        if (forYouSubTab === clamped) return;
        _navTransaction = true;
        try {
            syncForYouScrollMemory();
            captureForYouSelectionKey();
            const prevKey = forYouModeKey(forYouSubTab, forYouDiscover);
            const nextFyC = Object.assign({}, forYouCursors);
            nextFyC[prevKey] = forYouCursor;
            forYouCursors = nextFyC;

            forYouSubTab = clamped;
            const nextKey = forYouModeKey(clamped, forYouDiscover);
            forYouCursor = forYouCursors[nextKey] ?? 0;
            forYouSelectedKey = forYouSelectedKeys[nextKey] ?? "";
            forYouZone = "tracks";
            clampRootCursors();
        } finally {
            _navTransaction = false;
        }
        if (typeof forYouView.restoreScrollOffsets === "function")
            forYouView.restoreScrollOffsets(forYouScrollMemory);
        if (clamped === 1 && typeof Tmus.refreshHome === "function")
            Tmus.refreshHome(false);
        else if ((clamped === 0 || clamped === 2) && typeof Tmus.refreshRecommend === "function")
            Tmus.refreshRecommend(false);
        persistSessionState();
    }

    function setForYouDiscoverMode(disc) {
        const nextDisc = !!disc;
        if (forYouDiscover === nextDisc) return;
        _navTransaction = true;
        try {
            syncForYouScrollMemory();
            captureForYouSelectionKey();
            const prevKey = forYouModeKey(0, forYouDiscover);
            const nextFyC = Object.assign({}, forYouCursors);
            nextFyC[prevKey] = forYouCursor;
            forYouCursors = nextFyC;

            forYouDiscover = nextDisc;
            const nextKey = forYouModeKey(0, nextDisc);
            forYouCursor = forYouCursors[nextKey] ?? 0;
            forYouSelectedKey = forYouSelectedKeys[nextKey] ?? "";
            forYouZone = "tracks";
            clampRootCursors();
        } finally {
            _navTransaction = false;
        }
        if (typeof forYouView.restoreScrollOffsets === "function")
            forYouView.restoreScrollOffsets(forYouScrollMemory);
        persistSessionState();
    }

    function setArtistSubTab(nextTab) {
        const clamped = Math.max(0, Math.min(artistView.tabCount - 1, nextTab));
        if (frameSubTab === clamped) return;
        let savedOff = 0;
        _navTransaction = true;
        try {
            captureFrameSelectionKey();
            const stMap = Object.assign({}, frameSubTabState);
            stMap[String(frameSubTab)] = {
                cursor: frameCursor,
                selectedKey: frameSelectedKey,
                scrollOffset: artistView.currentScrollOffset()
            };
            frameSubTabState = stMap;

            frameSubTab = clamped;
            const saved = stMap[String(clamped)];
            frameCursor = saved && typeof saved.cursor === "number" ? saved.cursor : 0;
            frameSelectedKey = saved && typeof saved.selectedKey === "string" ? saved.selectedKey : "";
            savedOff = saved && typeof saved.scrollOffset === "number" ? saved.scrollOffset : 0;
        } finally {
            _navTransaction = false;
        }
        if (artistView.isSoundCloud && clamped === artistView.tabScFeed && topFrame?.key && typeof Tmus.loadArtistFeed === "function")
            Tmus.loadArtistFeed(topFrame.key, scFeedKind, false);
        clampFrameCursor();
        if (savedOff > 0)
            artistView.restoreScrollOffset(savedOff, clamped);
        else
            artistView.positionAtCursor();
        persistSessionState();
    }

    function switchRootTab(target) {
        cancelGChord();
        noteKeyboardNav();
        closeContextMenu();
        closeLocalFilter();
        header.resetArmedStates();
        launchpadActive = false;
        launchpadCursor = -1;
        searchDebounce.stop();
        suggestDebounce.stop();

        const order = ["foryou", "queue", "library"];
        const next = target || order[(order.indexOf(rootTab) + 1) % order.length];

        if (persistSession && TmusRouter.ready) {
            // Save outgoing workspace live viewport BEFORE switching (NEVER wipes outgoing drill-in stack!)
            persistSessionState(false, { replaceHistory: true });
            let switched = false;
            _applyingRouterNav = true;
            try {
                switched = TmusRouter.switchTab(next);
            } finally {
                _applyingRouterNav = false;
            }
            if (switched) {
                restoreSessionState(true);
                if (root.active)
                    hydrateRestoredView();
            }
            root.forceActiveFocus();
            return;
        }

        // Non-persistent compact mode (MediaPopout): local in-memory tab switch
        if (stackDepth === 0) {
            if (!searching && rootTab === "foryou") {
                syncForYouScrollMemory();
                const fk = forYouModeKey(forYouSubTab, forYouDiscover);
                const nextFyC = Object.assign({}, forYouCursors);
                nextFyC[fk] = forYouCursor;
                forYouCursors = nextFyC;
            } else if (!searching) {
                const nextRC = Object.assign({}, rootCursors);
                nextRC[rootTab] = rootCursor;
                rootCursors = nextRC;
                if (rootList.visible && rootList.count > 0 && !rootList.restoring) {
                    const nextSM = Object.assign({}, scrollMemory);
                    nextSM[rootTab] = rootList.currentScrollOffset();
                    scrollMemory = nextSM;
                }
            }
        }
        if (header.searchText.length > 0 || (Tmus.query && Tmus.query.length > 0)) {
            header.searchText = "";
            lastSearchedQuery = "";
            if (typeof Tmus.clearSearch === "function") Tmus.clearSearch();
            else Tmus.search("");
        }
        viewStack = [];
        searchScope = "all";
        rootTab = next;
        if (next === "foryou") {
            const fk = forYouModeKey(forYouSubTab, forYouDiscover);
            forYouCursor = forYouCursors[fk] ?? 0;
        } else {
            rootCursor = rootCursors[next] ?? 0;
        }
        rootSelectedKey = "";
        clampRootCursors();
        root.forceActiveFocus();
        if (root.active) {
            if (next === "foryou") {
                if (forYouSubTab === 1 && typeof Tmus.refreshHome === "function") Tmus.refreshHome(false);
                else if (typeof Tmus.refreshRecommend === "function") Tmus.refreshRecommend(false);
                if (typeof forYouView.restoreScrollOffsets === "function")
                    forYouView.restoreScrollOffsets(forYouScrollMemory);
            } else if (next === "library") {
                Tmus.refreshLibrary();
                rootList.scheduleRestore();
            } else {
                Tmus.refreshQueue();
                rootList.scheduleRestore();
            }
        }
    }

    function jumpToPlaying() {
        if (Tmus.queueIndex < 0) return;
        cancelGChord();
        noteKeyboardNav();
        closeContextMenu();
        closeLocalFilter();
        launchpadActive = false;
        launchpadCursor = -1;
        searchDebounce.stop();
        suggestDebounce.stop();

        if (persistSession && TmusRouter.ready) {
            // Save outgoing workspace & history entry WITHOUT wiping previous tab's stack,
            // so Alt+Left / TmusRouter.goBack() returns right back to the playlist/artist!
            persistSessionState(false, { replaceHistory: true });
            const targetIdx = playingDisplayIndex >= 0 ? playingDisplayIndex : Tmus.queueIndex;
            _applyingRouterNav = true;
            try {
                TmusRouter.jumpToPlaying(playingTrackKey, targetIdx);
            } finally {
                _applyingRouterNav = false;
            }
            restoreSessionState(true);
            Tmus.refreshQueue();
            root.forceActiveFocus();
            rootList.scheduleRestore();
            return;
        }

        queueScrollManual = false;
        queueManualTrackKey = playingTrackKey;
        if (header.searchText.length > 0 || (Tmus.query && Tmus.query.length > 0)) {
            header.searchText = "";
            lastSearchedQuery = "";
            if (typeof Tmus.clearSearch === "function") Tmus.clearSearch();
            else Tmus.search("");
        }
        viewStack = [];
        rootTab = "queue";
        Tmus.refreshQueue();
        rootCursor = playingDisplayIndex >= 0 ? playingDisplayIndex : Tmus.queueIndex;
        rootSelectedKey = playingTrackKey;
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
            if (typeof Tmus.enqueueCmd === "function") {
                const prevShuffle = Tmus.shuffle;
                Tmus.shuffle = true;
                Tmus.enqueueCmd(["shuffle", "on"], {
                    errFallback: "Failed to enable shuffle",
                    onError: function(msg) {
                        Tmus.shuffle = prevShuffle;
                        Tmus.toast(msg, "error_outline");
                    }
                });
                Tmus.enqueueCmd(["play-context", ids.join(","), "--start", String(randStart)], {
                    errFallback: "Failed to play tracks"
                });
            } else {
                Tmus.send(["shuffle", "on"]);
                Tmus.send(["play-context", ids.join(","), "--start", String(randStart)]);
            }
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
            else {
                Tmus.send(["radio", Tmus.keyOf(prof.radio_seed)]);
                toast.show("Started artist radio: " + (prof.name || ""), "radio");
            }
            return;
        }
        const first = (prof.top_tracks ?? [])[0];
        if (first) triggerRadioForTrack(first);
    }

    function triggerCrossProvider() {
        if (activeViewType === "artist") {
            const prof = Tmus.artistProfile;
            const prov = prof?.id?.provider ?? topFrame?.provider ?? "";
            if (prof?.name && prov && typeof Tmus.openArtistOnOtherProvider === "function")
                Tmus.openArtistOnOtherProvider(prof.name, prov, root.persistSession);
            return;
        }
        const tr = currentTrackForAction();
        if (tr && typeof Tmus.findAltOnOtherProvider === "function")
            Tmus.findAltOnOtherProvider(tr);
    }

    function moveQueueItem(displayIdx, delta) {
        if (stackDepth !== 0 || searching || rootTab !== "queue" || localFilterOpen)
            return;
        const targetDisplay = Math.max(0, Math.min(rootDisplayRows.length - 1, displayIdx + delta));
        if (targetDisplay === displayIdx)
            return;
        const fromOrig = rootDisplayRows[displayIdx]?.origIndex ?? displayIdx;
        const toOrig = rootDisplayRows[targetDisplay]?.origIndex ?? targetDisplay;
        if (typeof Tmus.queueMove === "function" && fromOrig !== toOrig) {
            queueScrollManual = true;
            queueManualTrackKey = playingTrackKey;
            Tmus.queueMove(fromOrig, toOrig);
            rootCursor = targetDisplay;
            rootList.noteUserScroll();
            rootList.positionViewAtIndex(rootCursor, ListView.Contain);
        }
    }

    function positionContextMenuAtCursor(menuW, menuH) {
        let targetY = 160;
        if (stackDepth === 0) {
            if (!searching && rootTab === "foryou") {
                targetY = forYouView.mapToItem(root, 0, forYouView.cursorVisualY()).y;
            } else {
                const it = rootList.itemAtIndex(rootCursor);
                if (it) targetY = it.mapToItem(root, 0, it.height).y;
            }
        } else if (activeViewType === "artist") {
            targetY = artistView.mapToItem(root, 0, artistView.cursorVisualY()).y;
        } else {
            targetY = releaseView.mapToItem(root, 0, releaseView.cursorVisualY()).y;
        }
        const w = menuW || contextMenu.menuWidth || 224;
        const h = menuH || Math.min(contextMenu.expectedHeight(), Math.max(160, root.height - 16));
        const clampedX = Math.max(8, root.width - w - 20);
        const fitsBelow = targetY + h <= root.height - 8;
        const fitsAbove = targetY - rowHeight >= h + 8;
        const flipped = !fitsBelow && fitsAbove;
        contextMenu.flipped = flipped;
        contextMenu.x = clampedX;
        const rawY = flipped ? (targetY - h - rowHeight) : targetY;
        contextMenu.y = Math.max(8, Math.min(rawY, Math.max(8, root.height - h - 8)));
    }

    function placeContextMenu(localX, localY, menuW) {
        const w = menuW || 224;
        const maxH = Math.max(160, root.height - 16);
        const menuH = Math.min(contextMenu.expectedHeight(), maxH);
        if (localX < 0 || localY < 0) {
            positionContextMenuAtCursor(w, menuH);
            return;
        }
        const clampedX = Math.max(8, Math.min(localX, root.width - w - 8));
        const fitsBelow = localY + menuH <= root.height - 8;
        const fitsAbove = localY >= menuH + 8;
        const flipped = !fitsBelow && fitsAbove;
        contextMenu.flipped = flipped;
        contextMenu.x = clampedX;
        const rawY = flipped ? (localY - menuH) : localY;
        contextMenu.y = Math.max(8, Math.min(rawY, Math.max(8, root.height - menuH - 8)));
    }

    function openTrackContextMenu(track, displayIdx, origIdx, localX, localY) {
        if (!track) return;
        menuMode = "track";
        contextTrack = track;
        contextPlaylist = null;
        contextIndex = displayIdx;
        contextOrigIndex = origIdx >= 0 ? origIdx : displayIdx;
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

        if (stackDepth === 0 && !searching && rootTab === "queue") {
            if (!localFilterOpen && displayIdx > 0)
                items.push({ action: "queue_move_up", icon: "arrow_upward", text: "Move up", hint: "⇧K" });
            if (!localFilterOpen && displayIdx >= 0 && displayIdx < rootDisplayRows.length - 1)
                items.push({ action: "queue_move_down", icon: "arrow_downward", text: "Move down", hint: "⇧J" });
            items.push({ action: "queue_rm", icon: "delete_outline", text: "Remove from queue", hint: "X" });
        } else if (activeViewType === "playlist" && typeof Tmus.isLocalPlaylist === "function" && Tmus.isLocalPlaylist(topFrame?.meta)) {
            items.push({ action: "pl_rm", icon: "playlist_remove", text: "Remove from playlist", hint: "X" });
        }

        contextMenu.headerText = "";
        contextMenu.items = items;
        contextMenu.current = 0;
        root.forceActiveFocus();
        placeContextMenu(localX, localY, 224);
        contextMenu.open = true;
    }

    function openPlaylistContextMenu(pl, displayIdx, localX, localY) {
        if (!pl) return;
        menuMode = "playlist";
        contextTrack = null;
        contextPlaylist = pl;
        contextIndex = displayIdx;
        contextOrigIndex = displayIdx;
        const isLocal = typeof Tmus.isLocalPlaylist === "function" && Tmus.isLocalPlaylist(pl);
        const items = [
            { action: "pl_open", icon: "folder_open", text: "Open playlist", hint: "Enter" },
            { action: "pl_play", icon: "play_arrow", text: "Play playlist", hint: "" },
            { action: "pl_copy_link", icon: "link", text: "Copy link", hint: "Y" },
            { action: "pl_open_ext", icon: "open_in_new", text: "Open in browser", hint: "O" }
        ];
        if (isLocal) {
            items.push({ action: "pl_rename", icon: "edit", text: "Rename playlist", hint: "" });
            items.push({ action: "pl_delete", icon: "delete_outline", text: "Delete playlist", hint: "", dangerous: true });
        }
        contextMenu.headerText = "";
        contextMenu.items = items;
        contextMenu.current = 0;
        root.forceActiveFocus();
        placeContextMenu(localX, localY, 224);
        contextMenu.open = true;
    }

    function closeContextMenu() {
        contextMenu.open = false;
    }

    function runContextAction(action, payload) {
        const tr = contextTrack;
        const pl = contextPlaylist;
        const idx = contextIndex;
        const origIdx = contextOrigIndex;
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
        if (pl && action.startsWith("pl_")) {
            const plKey = Tmus.keyOf(pl.id);
            if (action === "pl_open") {
                pushPlaylist(pl);
            } else if (action === "pl_play" && plKey) {
                Tmus.send(["play-playlist", plKey]);
            } else if (action === "pl_copy_link") {
                copyShareLinkFor(pl, "playlist");
            } else if (action === "pl_open_ext") {
                const url = typeof Tmus.shareUrlFor === "function" ? Tmus.shareUrlFor(pl, "playlist") : (pl.page_url || "");
                if (url && typeof Tmus.openExternal === "function") Tmus.openExternal(url);
            } else if (action === "pl_rename" && plKey && typeof playlistPicker.openForRename === "function") {
                playlistPicker.openForRename(plKey, pl.title || "");
            } else if (action === "pl_delete" && plKey && typeof Tmus.deletePlaylist === "function") {
                Tmus.deletePlaylist(plKey, pl.title || "");
            }
            return;
        }
        if (!tr) return;
        if (action === "play") {
            if (stackDepth === 0) {
                if (!searching && rootTab === "queue") {
                    Tmus.send(["queue-goto", String(origIdx)]);
                } else {
                    activateRootItem(idx);
                }
            } else if (activeViewType === "artist") {
                if (frameSubTab === artistView.tabTracks) {
                    const tracks = Tmus.artistProfile?.top_tracks ?? [];
                    if (tracks.length > 0) playContextList(tracks, origIdx, false);
                } else if (artistView.isSoundCloud && frameSubTab === artistView.tabScFeed) {
                    const feed = Tmus.artistFeedTracks ?? [];
                    if (feed.length > 0) playContextList(feed, origIdx, false);
                }
            } else if (activeViewType === "release") {
                if (typeof Tmus.playRelease === "function") Tmus.playRelease(Tmus.keyOf(tr.id));
                else playContextList(Tmus.releaseTracks ?? [], origIdx, false);
            } else if (activeViewType === "playlist") {
                Tmus.send(["play-playlist", Tmus.playlistId, "--track", Tmus.keyOf(tr.id)]);
            }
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
        } else if (action === "queue_rm") {
            if (typeof Tmus.queueRemove === "function") Tmus.queueRemove(origIdx);
        } else if (action === "queue_move_up") {
            moveQueueItem(idx, -1);
        } else if (action === "queue_move_down") {
            moveQueueItem(idx, 1);
        } else if (action === "pl_rm") {
            const plKey = Tmus.keyOf(topFrame?.meta?.id || Tmus.playlistId);
            if (plKey && typeof Tmus.removeFromPlaylist === "function")
                Tmus.removeFromPlaylist(plKey, origIdx, tr.title || "");
        }
    }

    function refreshActiveView() {
        cancelGChord();
        closeContextMenu();
        if (activeViewType === "playlist") {
            if (frameCursor === 0)
                frameSelectedKey = "";
            if (typeof Tmus.refreshPlaylist === "function")
                Tmus.refreshPlaylist();
            else
                Tmus.loadPlaylist(false, true, true, true);
            return;
        }
        if (activeViewType === "release") {
            if (frameCursor === 0)
                frameSelectedKey = "";
            if (typeof Tmus.refreshRelease === "function")
                Tmus.refreshRelease();
            else if (typeof Tmus.openRelease === "function" && topFrame?.meta)
                Tmus.openRelease(topFrame.meta, true, true);
            return;
        }
        if (activeViewType === "artist" && topFrame) {
            if (typeof Tmus.openArtist === "function")
                Tmus.openArtist(topFrame.provider, topFrame.artistId, topFrame.title || "", true);
            if (topFrame.provider === "soundcloud" && frameSubTab === 1 && typeof Tmus.loadArtistFeed === "function")
                Tmus.loadArtistFeed(topFrame.key, scFeedKind, true);
            toast.show("Refreshing artist…", "refresh");
            return;
        }
        if (stackDepth === 0 && searching) {
            if (query.length > 0)
                Tmus.search(query);
            return;
        }
        if (stackDepth === 0 && rootTab === "foryou") {
            if (forYouSubTab === 1 && typeof Tmus.refreshHome === "function")
                Tmus.refreshHome(true);
            else if (typeof Tmus.refreshRecommend === "function")
                Tmus.refreshRecommend(true);
            return;
        }
        if (stackDepth === 0 && rootTab === "library") {
            Tmus.refreshLibrary(true);
            return;
        }
        if (stackDepth === 0 && rootTab === "queue") {
            Tmus.refreshQueue();
            Tmus.refreshRatings();
            toast.show("Queue synced", "refresh");
        }
    }

    // --- Complete Conflict-Free NORMAL Mode Keyboard Router (local-linux-keyboard-ui) ---
    function handleKey(event) {
        if (playlistPicker.open) {
            cancelGChord();
            if (typeof playlistPicker.handleExternalKey === "function")
                playlistPicker.handleExternalKey(event);
            else
                event.accepted = true;
            return;
        }
        if (contextMenu.open && contextMenu.handleKey(event)) {
            cancelGChord();
            return;
        }
        // Strict text-input isolation: never let unhandled keys from search/local filter fire NORMAL shortcuts
        if (header.searchActiveFocus || localFilterInput.activeFocus) {
            cancelGChord();
            return;
        }

        const ctrl = !!(event.modifiers & Qt.ControlModifier);
        const shift = !!(event.modifiers & Qt.ShiftModifier);
        const alt = !!(event.modifiers & Qt.AltModifier);
        const meta = !!(event.modifiers & Qt.MetaModifier);
        const noMod = !ctrl && !alt && !meta;
        const plain = noMod && !shift;
        const scan = event.nativeScanCode;
        const ch = (event.text || "").toLowerCase();

        // Cancel pending `gg` chord on any key other than plain `g` (and ignore bare modifier presses)
        const isModifierOnly = event.key === Qt.Key_Shift || event.key === Qt.Key_Control
            || event.key === Qt.Key_Alt || event.key === Qt.Key_Meta || event.key === Qt.Key_AltGr;
        const isPlainG = plain && (event.key === Qt.Key_G || scan === 42 || ch === "п");
        if (gPending && !isPlainG && !isModifierOnly)
            cancelGChord();

        // Allowlist: Ctrl+Up/Down bubbles to MediaShade volume control
        if (ctrl && !alt && !meta && !shift && (event.key === Qt.Key_Up || event.key === Qt.Key_Down)) {
            event.accepted = false;
            return;
        }

        // Launchpad keyboard navigation when user pressed Down from empty Search
        if (launchpadActive && stackDepth === 0 && !searching) {
            const lpCount = typeof launchpad.itemCount === "function" ? launchpad.itemCount() : 0;
            if (lpCount <= 0) {
                launchpadActive = false;
                launchpadCursor = -1;
            } else {
                if (event.key === Qt.Key_Escape || (ctrl && !alt && !meta && !shift && (event.key === Qt.Key_H || scan === 43 || ch === "р"))) {
                    if (!event.isAutoRepeat) {
                        launchpadActive = false;
                        launchpadCursor = -1;
                    }
                    event.accepted = true;
                    return;
                }
                if ((plain && (event.key === Qt.Key_Down || event.key === Qt.Key_Right || event.key === Qt.Key_J || scan === 44 || ch === "о" || event.key === Qt.Key_L || scan === 46 || ch === "д"))
                    || (ctrl && !alt && !meta && !shift && (event.key === Qt.Key_J || scan === 44 || ch === "о"))) {
                    launchpadCursor = Math.min(lpCount - 1, Math.max(0, launchpadCursor + 1));
                    event.accepted = true;
                    return;
                }
                if ((plain && (event.key === Qt.Key_Up || event.key === Qt.Key_K || scan === 45 || ch === "л"))
                    || (ctrl && !alt && !meta && !shift && (event.key === Qt.Key_K || scan === 45 || ch === "л"))) {
                    if (launchpadCursor <= 0) {
                        launchpadActive = false;
                        launchpadCursor = -1;
                        header.focusSearch(false);
                    } else {
                        launchpadCursor = launchpadCursor - 1;
                    }
                    event.accepted = true;
                    return;
                }
                if (plain && (event.key === Qt.Key_Left || event.key === Qt.Key_H || scan === 43 || ch === "р")) {
                    launchpadCursor = Math.max(0, launchpadCursor - 1);
                    event.accepted = true;
                    return;
                }
                if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter
                    || (ctrl && !alt && !meta && !shift && (event.key === Qt.Key_L || scan === 46 || ch === "д"))) {
                    if (!event.isAutoRepeat && launchpadCursor >= 0 && typeof launchpad.activateAt === "function")
                        launchpad.activateAt(launchpadCursor);
                    event.accepted = true;
                    return;
                }
                // Strict modal isolation: never let keys fall through to hidden Queue/Library/ForYou behind Launchpad
                event.accepted = true;
                return;
            }
        }

        // Browser temporal history: Alt+Left (back) / Alt+Right (forward) in NORMAL browse mode only
        if (alt && !ctrl && !meta && !shift && (event.key === Qt.Key_Left || event.key === Qt.Key_Right)) {
            if (root.active && root.persistSession && !event.isAutoRepeat) {
                if (event.key === Qt.Key_Left && TmusRouter.canGoBack) {
                    persistSessionState(false, { replaceHistory: true });
                    TmusRouter.goBack();
                } else if (event.key === Qt.Key_Right && TmusRouter.canGoForward) {
                    persistSessionState(false, { replaceHistory: true });
                    TmusRouter.goForward();
                }
            }
            event.accepted = true;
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

        // Ctrl+R (scan 27, RU к) or F5: force-refresh active view (playlist / release / artist / For You / library / queue)
        if ((ctrl && !alt && !meta && !shift && (event.key === Qt.Key_R || scan === 27 || ch === "к"))
                || (plain && event.key === Qt.Key_F5)) {
            if (!event.isAutoRepeat)
                refreshActiveView();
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

        // Ctrl+G (scan 42, RU Ctrl+п): Jump to playing track in Queue
        if (ctrl && !alt && !meta && !shift && (event.key === Qt.Key_G || scan === 42 || ch === "п")) {
            if (!event.isAutoRepeat && canJumpPlaying)
                jumpToPlaying();
            event.accepted = true;
            return;
        }

        // Escape: clear active local filter -> close overlay (NEVER pops viewStack; preserves session!)
        if (event.key === Qt.Key_Escape) {
            if (!event.isAutoRepeat) {
                if (localFilterOpen)
                    closeLocalFilter();
                else
                    root.closeRequested();
            }
            event.accepted = true;
            return;
        }

        // Q (scan 24, RU й): flip back to Now Playing cover (preserves session)
        if (plain && (event.key === Qt.Key_Q || scan === 24 || ch === "й")) {
            if (!event.isAutoRepeat)
                root.back();
            event.accepted = true;
            return;
        }

        // Backspace (plain only): pop 1 view level OR explicitly clear root search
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
            if (!event.isAutoRepeat) {
                const down = event.key === Qt.Key_J || scan === 44 || ch === "о";
                moveQueueItem(rootCursor, down ? 1 : -1);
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
        if (plain && event.key === Qt.Key_PageDown) {
            moveVertical(visibleRows);
            event.accepted = true;
            return;
        }
        if (plain && event.key === Qt.Key_PageUp) {
            moveVertical(-visibleRows);
            event.accepted = true;
            return;
        }
        if (plain && event.key === Qt.Key_Home) {
            if (!event.isAutoRepeat)
                jumpToTop();
            event.accepted = true;
            return;
        }
        if ((plain && event.key === Qt.Key_End) || (noMod && shift && (event.key === Qt.Key_G || scan === 42 || ch === "п"))) {
            if (!event.isAutoRepeat)
                moveVertical(99999);
            event.accepted = true;
            return;
        }

        // Horizontal navigation (plain only): Left / Right (with grid-edge sub-tab cycle), plus h/l (scans 43/46, RU р/д) on horizontal strips & 2-col grids
        if (plain && event.key === Qt.Key_Left) {
            moveHorizontal(-1, event.isAutoRepeat, true);
            event.accepted = true;
            return;
        }
        if (plain && event.key === Qt.Key_Right) {
            moveHorizontal(1, event.isAutoRepeat, true);
            event.accepted = true;
            return;
        }
        if (plain && isHorizontalItemZone() && (event.key === Qt.Key_H || scan === 43 || ch === "р")) {
            moveHorizontal(-1, event.isAutoRepeat, false);
            event.accepted = true;
            return;
        }
        if (plain && isHorizontalItemZone() && (event.key === Qt.Key_L || scan === 46 || ch === "д")) {
            moveHorizontal(1, event.isAutoRepeat, false);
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

        // 1 / 2 / 3 / 4 / 5 (scans 10..14): direct sub-tab jump in Artist Profile, For You, or Search Scopes
        if (plain && (
            activeViewType === "artist"
            || (stackDepth === 0 && !searching && rootTab === "foryou")
            || (stackDepth === 0 && searching)
        ) && (
            (event.key >= Qt.Key_1 && event.key <= Qt.Key_5) || (scan >= 10 && scan <= 14)
        )) {
            if (!event.isAutoRepeat) {
                const idx = (event.key >= Qt.Key_1 && event.key <= Qt.Key_5) ? (event.key - Qt.Key_1) : (scan - 10);
                if (activeViewType === "artist" && idx < artistView.tabCount) {
                    setArtistSubTab(idx);
                } else if (stackDepth === 0 && searching) {
                    const scopes = [
                        { id: "all", avail: true },
                        { id: "tracks", avail: searchTracks.length > 0 },
                        { id: "artists", avail: searchArtists.length > 0 },
                        { id: "albums", avail: searchAlbums.length > 0 },
                        { id: "playlists", avail: searchPlaylists.length > 0 }
                    ].filter(sc => sc.avail);
                    if (idx >= 0 && idx < scopes.length) {
                        searchScope = scopes[idx].id;
                        rootCursor = 0;
                        rootSelectedKey = "";
                        searchZone = "tracks";
                        searchGrid.contentY = searchGrid.originY;
                        persistSessionState(false, { replaceHistory: true });
                    }
                } else if (stackDepth === 0 && idx < 3) {
                    setForYouSubTab(idx);
                }
            }
            event.accepted = true;
            return;
        }

        // Shift+Enter: Play Next! | Plain Enter: Primary Activate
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

        // X (scan 53, RU ч) or Delete: Remove track from Queue or local Playlist
        if (plain && (event.key === Qt.Key_X || scan === 53 || ch === "ч" || event.key === Qt.Key_Delete)) {
            if (!event.isAutoRepeat) {
                if (stackDepth === 0 && !searching && rootTab === "queue") {
                    const rowObj = rootDisplayRows[rootCursor];
                    if (rowObj && typeof Tmus.queueRemove === "function")
                        Tmus.queueRemove(rowObj.origIndex);
                } else if (activeViewType === "playlist" && typeof Tmus.isLocalPlaylist === "function" && Tmus.isLocalPlaylist(topFrame?.meta)) {
                    const tr = releaseView.trackAtCursor(frameCursor);
                    const origIdx = releaseView.origIndexAtCursor(frameCursor);
                    const plKey = Tmus.keyOf(topFrame?.meta?.id || Tmus.playlistId);
                    if (tr && plKey && typeof Tmus.removeFromPlaylist === "function")
                        Tmus.removeFromPlaylist(plKey, origIdx, tr.title || "");
                }
            }
            event.accepted = true;
            return;
        }

        // A (scan 38, RU ф): Open Artist Profile for selected track OR artist card
        if (plain && (event.key === Qt.Key_A || scan === 38 || ch === "ф")) {
            if (!event.isAutoRepeat) {
                if (stackDepth === 0 && searching && searchScope === "all" && searchZone === "artists") {
                    activateRootItem(artistStripCursor);
                } else if (stackDepth === 0 && !searching && rootTab === "foryou" && forYouSubTab === 0 && forYouZone === "artists") {
                    activateRootItem(forYouArtistCursor);
                } else if (stackDepth === 0 && searching && searchScope === "artists") {
                    activateRootItem(rootCursor);
                } else if (activeViewType === "artist" && frameSubTab === artistView.tabRelated) {
                    activateFrameItem();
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

        // / (scan 61 covers both US / and RU ., without breaking US . key!) or Ctrl+F (scan 41, RU а): enter global SEARCH mode
        if ((plain && (event.key === Qt.Key_Slash || scan === 61)) ||
            (ctrl && !alt && !meta && !shift && (event.key === Qt.Key_F || scan === 41 || ch === "а"))) {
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

        // M (scan 58, RU ь): Toggle Mix/Discover on For You Taste Mix, otherwise Cycle Loop Mode
        if (plain && (event.key === Qt.Key_M || scan === 58 || ch === "ь")) {
            if (!event.isAutoRepeat) {
                if (stackDepth === 0 && !searching && rootTab === "foryou" && forYouSubTab === 0)
                    setForYouDiscoverMode(!forYouDiscover);
                else if (typeof Tmus.cycleLoop === "function")
                    Tmus.cycleLoop();
            }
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

        // Y (scan 29, RU н): Copy Direct YTM/SC Shareable Link; Shift+Y: Copy "Artist — Title"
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

        // Vim `gg` (double-tap plain `g`, scan 42, RU п, 450ms): Jump to top of list (Shift+G = bottom, Ctrl+G = jump to playing)
        if (isPlainG) {
            if (!event.isAutoRepeat) {
                if (gPending) {
                    cancelGChord();
                    jumpToTop();
                } else {
                    gPending = true;
                    gChordTimer.restart();
                }
            }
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

        // Menu / Shift+F10: Context menu anchored to cursor row Y (tracks + library playlists)
        if ((plain && event.key === Qt.Key_Menu) || (noMod && shift && event.key === Qt.Key_F10)) {
            if (!event.isAutoRepeat) {
                const tr = currentTrackForAction();
                if (tr) {
                    let dispIdx = stackDepth === 0 ? rootCursor : frameCursor;
                    let origIdx = dispIdx;
                    if (stackDepth === 0) {
                        if (!searching && rootTab === "foryou") origIdx = forYouCursor;
                        else origIdx = rootDisplayRows[rootCursor]?.origIndex ?? rootCursor;
                    } else if (activeViewType === "artist" && frameSubTab === artistView.tabTracks) {
                        origIdx = artistView.currentTopTrackRowAt(frameCursor)?.origIndex ?? frameCursor;
                    } else if (activeViewType === "release" || activeViewType === "playlist") {
                        origIdx = releaseView.origIndexAtCursor(frameCursor);
                    }
                    openTrackContextMenu(tr, dispIdx, origIdx, -1, -1);
                } else if (stackDepth === 0 && ((!searching && rootTab === "library") || (searching && searchScope === "playlists"))) {
                    const rowObj = rootDisplayRows[rootCursor];
                    if (rowObj && rowObj.entry)
                        openPlaylistContextMenu(rowObj.entry, rootCursor, -1, -1);
                }
            }
            event.accepted = true;
            return;
        }
    }

    Keys.onPressed: event => root.handleKey(event)

    // --- Reactive Sync with Tmus Singleton ---
    onRootDisplayRowsChanged: {
        closeContextMenu();
        clampRootCursors();
    }
    onSearchArtistsChanged: clampRootCursors()

    onActiveChanged: {
        cancelGChord();
        resetMouseTracking();
        closeContextMenu();
        if (!active) {
            const pendingQ = header.searchText.trim();
            const needPendingSearch = searchDebounce.running || (pendingQ.length > 0 && pendingQ !== (Tmus.query ?? ""));
            searchDebounce.stop();
            suggestDebounce.stop();
            // Persist live state BEFORE firing any pending search (which clears result arrays synchronously)
            persistSessionState(true);
            if (needPendingSearch && pendingQ.length > 0)
                Tmus.search(pendingQ);
            if (playlistPicker.open)
                playlistPicker.dismiss();
            closeLocalFilter();
            header.blurSearch();
            localFilterInput.focus = false;
            header.resetArmedStates();
            launchpadActive = false;
            launchpadCursor = -1;
            pendingQuickPlayFirst = false;
            header.searchExpanded = false;
            rootList.pendingIndex = -1;
            rootList.pendingOffset = -1;
            searchGrid.pendingOffset = -1;
            return;
        }
        restoreSessionState(true);
        if (queueScrollManual && queueManualTrackKey !== playingTrackKey)
            queueScrollManual = false;
        Tmus.refreshRatings();
        Tmus.refreshSource();
        if (!persistSession) {
            rootTab = Tmus.tab === "library" ? "library" : (Tmus.tab === "foryou" ? "foryou" : "queue");
        }
        hydrateRestoredView();
    }

    onPlayingTrackKeyChanged: {
        if (queueScrollManual && queueManualTrackKey !== playingTrackKey)
            queueScrollManual = false;
        if (active && stackDepth === 0 && !searching && rootTab === "queue" && !rootList.isUserScrolling())
            rootList.scheduleRestore();
    }

    Connections {
        target: TmusRouter

        function onHydrated() {
            if (!root.persistSession)
                return;
            root.restoreSessionState(true);
            if (root.active)
                root.hydrateRestoredView();
        }

        function onRouteChanged(reason) {
            if (!root.persistSession || root._applyingRouterNav)
                return;
            // Ignore "hydrate" here because onHydrated() already runs restoreSessionState + hydrateRestoredView once.
            if (reason === "historyBack" || reason === "historyForward"
                    || reason === "switchTab" || reason === "jumpToPlaying" || reason === "external") {
                root.restoreSessionState(true);
                if (root.active) {
                    if (reason === "historyBack")
                        root.animateViewTransition(-1);
                    else if (reason === "historyForward")
                        root.animateViewTransition(1);
                    root.hydrateRestoredView();
                    if (!root.inSearchMode)
                        root.forceActiveFocus();
                }
            }
        }
    }

    function _applySearchCompletion(completedQuery) {
        if (!root.active || !root.searching)
            return;
        if (completedQuery !== undefined && completedQuery !== null && String(completedQuery) !== root.query)
            return;
        // Auto-fallback to "all" if selected scope became empty on fresh results
        if (root.searchScope !== "all" && root.rawRootRows.length === 0
            && (root.searchTracks.length > 0 || root.searchArtists.length > 0 || root.searchAlbums.length > 0 || root.searchPlaylists.length > 0)) {
            root.searchScope = "all";
        }
        if (root.pendingQuickPlayFirst) {
            root.pendingQuickPlayFirst = false;
            if (root.searchTracks.length > 0) {
                root.searchZone = "tracks";
                root.rootCursor = 0;
                root.captureRootSelectionKey();
                root.playContextList(root.searchTracks, 0, false);
                return;
            }
        }
        if (root.pendingSearchInitialZone) {
            root.pendingSearchInitialZone = false;
            root.searchZone = (root.searchScope === "all" && root.searchArtists.length > 0) ? "artists" : "tracks";
        }
    }

    Connections {
        target: Tmus
        ignoreUnknownSignals: true

        function onToastRequested(text, icon) {
            if (root.active)
                toast.show(text, icon);
        }
        function onAltFound(track, matches) {
            if (!root.active)
                return;
            if (matches && matches.length > 0)
                root.openAltTracksPicker(track, matches);
        }
        function onQueueContentChanged(kind) {
            if (kind === "metadataOnly" || kind === "appendOnly") {
                root.suppressNextQueueRestore = true;
                Qt.callLater(() => { root.suppressNextQueueRestore = false; });
            }
        }
        function onSearchCompleted(gen, query) {
            root._applySearchCompletion(query);
        }
        function onSearchLoadingChanged() {
            if (!root.active || Tmus.searchLoading || !root.searching)
                return;
            if (Tmus.searchError && Tmus.searchError.length > 0) {
                root.pendingQuickPlayFirst = false;
                root.pendingSearchInitialZone = false;
            } else if (Tmus.query === root.query) {
                root._applySearchCompletion(Tmus.query);
            }
        }
        function onTabChanged() {
            if (!root.active || root.persistSession)
                return;
            if ((Tmus.tab === "queue" || Tmus.tab === "library" || Tmus.tab === "foryou") && root.stackDepth === 0 && !root.searching) {
                root.rootTab = Tmus.tab;
                root.rootCursor = root.rootCursors[Tmus.tab] ?? 0;
                root.noteKeyboardNav();
                if (Tmus.tab === "foryou") {
                    if (root.forYouSubTab === 1 && typeof Tmus.refreshHome === "function") Tmus.refreshHome(false);
                    else if (typeof Tmus.refreshRecommend === "function") Tmus.refreshRecommend(false);
                    if (typeof forYouView.restoreScrollOffsets === "function")
                        forYouView.restoreScrollOffsets(root.forYouScrollMemory);
                } else if (Tmus.tab === "library") {
                    Tmus.refreshLibrary();
                    rootList.scheduleRestore();
                } else if (Tmus.tab === "queue") {
                    Tmus.refreshQueue();
                    rootList.scheduleRestore();
                }
            }
        }
        function onSourceSwitched(src) {
            if (!root.active) return;
            searchDebounce.stop();
            root.rootCursor = 0;
            root.artistStripCursor = 0;
            root.forYouCursor = 0;
            root.forYouArtistCursor = 0;
            root.forYouZone = "tracks";
            root.forYouScrollMemory = ({ mix: 0, discover: 0, home: 0, vault: 0, artistsX: 0 });
            root.noteKeyboardNav();
            if (!header.showSourceSwitcher)
                toast.show("Source: " + Tmus.sourceLabel, "tune");
            if (root.query.length > 0) {
                root.pendingSearchInitialZone = true;
                Tmus.search(root.query);
                if (header.searchActiveFocus && root.query.length >= 2)
                    suggestDebounce.restart();
            } else if (root.rootTab === "foryou") {
                if (root.forYouSubTab === 1 && typeof Tmus.refreshHome === "function") Tmus.refreshHome(false);
                else if (typeof Tmus.refreshRecommend === "function") Tmus.refreshRecommend(false);
            } else if (root.rootTab === "library") {
                Tmus.refreshLibrary();
            }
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
            if (!root.active)
                return;
            root.awaitingArtistResolve = false;
            root.pushArtist(provider, artistId, name, false, true);
        }
        function onArtistProfileChanged() {
            if (!root.active)
                return;
            if (root.topFrame && root.topFrame.type === "artist"
                    && Tmus.artistKey === root.topFrame.key
                    && Tmus.artistProfile && Tmus.artistProfile.name
                    && root.topFrame.title !== Tmus.artistProfile.name) {
                const next = root.viewStack.slice();
                next[next.length - 1] = Object.assign({}, next[next.length - 1], { title: Tmus.artistProfile.name });
                root._syncingStack = true;
                try {
                    root.viewStack = next;
                } finally {
                    root._syncingStack = false;
                }
                root.persistSessionState();
            }
            root.clampFrameCursor();
        }
        function onReleaseTracksChanged() {
            if (root.active)
                root.clampFrameCursor();
        }
        function onReleaseLoadingChanged() {
            if (root.active && !Tmus.releaseLoading)
                root.clampFrameCursor();
        }
        function onReleaseMoreLoadingChanged() {
            if (root.active && !Tmus.releaseMoreLoading)
                root.clampFrameCursor();
        }
        function onPlaylistTracksChanged() {
            if (root.active)
                root.clampFrameCursor();
        }
        function onPlaylistLoadingChanged() {
            if (root.active && !Tmus.playlistLoading)
                root.clampFrameCursor();
        }
        function onPlaylistLoadingMoreChanged() {
            if (root.active && !Tmus.playlistLoadingMore)
                root.clampFrameCursor();
        }
        function onArtistFeedTracksChanged() {
            if (root.active)
                root.clampFrameCursor();
        }
        function onRecommendFeedChanged() {
            if (root.active)
                root.clampRootCursors();
        }
    }

    // --- Visual Surface: Frameless over MediaShade backdrop (!compact) | Flush (compact) ---
    Item {
        id: outerCard

        width: parent.width
        implicitHeight: mainCol.implicitHeight

        Rectangle {
            id: cardSurface

            anchors.fill: parent
            radius: 0
            color: "transparent"
            border.width: 0
            border.color: "transparent"

            // Absorb clicks on gaps/padding/header/footer so DropShade NEVER closes accidentally
            MouseArea {
                anchors.fill: parent
                onClicked: {
                    root.closeContextMenu();
                    root.forceActiveFocus();
                }
            }

            // Non-intrusive mouse side-button history navigation (Qt.BackButton / Qt.ForwardButton)
            // Only active in NORMAL browse mode; never blocks normal left/right clicks.
            TapHandler {
                id: backMouseHandler
                enabled: root.active && root.persistSession && !root.inSearchMode && !contextMenu.open && !playlistPicker.open && !root.launchpadActive
                acceptedButtons: Qt.BackButton
                gesturePolicy: TapHandler.ReleaseWithinBounds
                onTapped: {
                    if (TmusRouter.canGoBack) {
                        root.persistSessionState(false, { replaceHistory: true });
                        TmusRouter.goBack();
                    }
                }
            }

            TapHandler {
                id: forwardMouseHandler
                enabled: root.active && root.persistSession && !root.inSearchMode && !contextMenu.open && !playlistPicker.open && !root.launchpadActive
                acceptedButtons: Qt.ForwardButton
                gesturePolicy: TapHandler.ReleaseWithinBounds
                onTapped: {
                    if (TmusRouter.canGoForward) {
                        root.persistSessionState(false, { replaceHistory: true });
                        TmusRouter.goForward();
                    }
                }
            }

            Column {
                id: mainCol

                x: 0
                y: 0
                width: parent.width
                spacing: root.compact ? 8 : 12

                // 1. Header: [For You | Queue | Library] OR Breadcrumbs + Source / Queue Toolbar + Collapsible Search Capsule
                TmusHeader {
                    id: header

                    width: parent.width
                    compact: root.compact
                    reducedMotion: root.reducedMotion
                    hasKeyboardFocus: root.hasKeyboardFocus
                    filterMode: root.localFilterOpen && localFilterInput.activeFocus
                    queueEmpty: (Tmus.queue ? Tmus.queue.length : 0) === 0
                    showLibraryNew: root.stackDepth === 0 && !root.searching && root.rootTab === "library"
                    libraryRefreshing: !!Tmus.libraryLoading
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
                    ghostSuggestion: (root.suggestMatchesInput && Tmus.suggestQueries && Tmus.suggestQueries.length > 0) ? String(Tmus.suggestQueries[0]) : ""
                    placeholderText: "Search tracks, artists, albums…  ( / )"

                    onRootTabSelected: tabName => root.switchRootTab(tabName)
                    onPopOne: root.popView()
                    onPopToDepth: depth => root.popToDepth(depth)
                    onSourceSelected: src => {
                        searchDebounce.stop();
                        Tmus.setSource(src);
                        root.forceActiveFocus();
                    }
                    onSourceCycled: {
                        searchDebounce.stop();
                        Tmus.cycleSource();
                        if (!header.searchActiveFocus)
                            root.forceActiveFocus();
                    }
                    onSourceCycledReverse: {
                        searchDebounce.stop();
                        const cur = Tmus.source || "";
                        const prev = cur === "" ? "soundcloud" : (cur === "soundcloud" ? "ytmusic" : "");
                        Tmus.setSource(prev);
                        if (!header.searchActiveFocus)
                            root.forceActiveFocus();
                    }
                    onJumpPlayingClicked: root.jumpToPlaying()
                    onCloseClicked: root.closeRequested()
                    onExpandSearchClicked: root.openSearchMode()
                    onShuffleClicked: {
                        if (typeof Tmus.toggleShuffle === "function") Tmus.toggleShuffle();
                        root.forceActiveFocus();
                    }
                    onLoopClicked: {
                        if (typeof Tmus.cycleLoop === "function") Tmus.cycleLoop();
                        root.forceActiveFocus();
                    }
                    onSaveQueueClicked: playlistPicker.openForQueueSave()
                    onClearQueueClicked: {
                        if (typeof Tmus.queueClear === "function") Tmus.queueClear();
                        root.forceActiveFocus();
                    }
                    onNewPlaylistClicked: {
                        if (typeof playlistPicker.openForNewPlaylist === "function")
                            playlistPicker.openForNewPlaylist();
                    }
                    onRefreshLibraryClicked: {
                        Tmus.refreshLibrary(true);
                        root.forceActiveFocus();
                    }

                    onSearchFocusEntered: {
                        root.closeContextMenu();
                        root.closeLocalFilter();
                        root.launchpadActive = false;
                        root.launchpadCursor = -1;
                        // Capture outgoing route's latest scroll/cursor BEFORE searchText can change
                        if (root.persistSession && root.sessionRestored && TmusRouter.ready)
                            root.persistSessionState(false, { replaceHistory: true });
                        root.typing();
                    }
                    onSearchEdited: txt => {
                        const q = (txt || "").trim();
                        root.launchpadActive = false;
                        root.launchpadCursor = -1;
                        if (!q.length) {
                            root.clearSearchExplicit();
                        } else {
                            const enteringSearch = !root.isCurrentlyOnSearchRoute();
                            root._navTransaction = true;
                            try {
                                if (q !== root.lastSearchedQuery) {
                                    root.searchScope = "all";
                                    root.rootCursor = 0;
                                    root.rootSelectedKey = "";
                                    root.artistStripCursor = 0;
                                    root.pendingSearchInitialZone = true;
                                    root.lastSearchedQuery = q;
                                    const nextSM = Object.assign({}, root.scrollMemory);
                                    nextSM.search = 0;
                                    nextSM.searchGrid = 0;
                                    root.scrollMemory = nextSM;
                                }
                                if (root.stackDepth > 0) {
                                    root.viewStack = [];
                                    root.clearPendingFrameSelection();
                                }
                            } finally {
                                root._navTransaction = false;
                            }
                            // FIRST transition from a non-search route into Search pushes a new history entry so Alt+Left returns to the previous route!
                            // Subsequent edits while already on Search replace in place (never spamming history).
                            root.persistSessionState(false, enteringSearch ? { recordReason: "search" } : { replaceHistory: true });
                            searchDebounce.restart();
                            if (q.length >= 2) suggestDebounce.restart();
                            else if (typeof Tmus.requestSuggest === "function") Tmus.requestSuggest("");
                        }
                    }
                    onCommitSearch: {
                        searchDebounce.stop();
                        suggestDebounce.stop();
                        root.launchpadActive = false;
                        root.launchpadCursor = -1;
                        const q = header.searchText.trim();
                        if (q.length > 0) {
                            const enteringSearch = !root.isCurrentlyOnSearchRoute();
                            root._navTransaction = true;
                            try {
                                if (root.stackDepth > 0) {
                                    root.viewStack = [];
                                    root.clearPendingFrameSelection();
                                }
                                if (q !== (Tmus.query ?? "")) {
                                    root.searchScope = "all";
                                    root.pendingSearchInitialZone = true;
                                    root.lastSearchedQuery = q;
                                    Tmus.search(q);
                                } else {
                                    root.searchZone = (root.searchScope === "all" && root.searchArtists.length > 0) ? "artists" : "tracks";
                                }
                                root.artistStripCursor = 0;
                                root.rootCursor = 0;
                                root.rootSelectedKey = "";
                            } finally {
                                root._navTransaction = false;
                            }
                            root.persistSessionState(false, { recordReason: enteringSearch ? "search" : "searchCommit" });
                        } else {
                            if (root.stackDepth > 0)
                                header.searchExpanded = false;
                            root.persistSessionState(false, { replaceHistory: true });
                        }
                        root.forceActiveFocus();
                    }
                    onQuickPlayFirst: {
                        const q = header.searchText.trim();
                        if (!q.length)
                            return;
                        const enteringSearch = !root.isCurrentlyOnSearchRoute();
                        if (!Tmus.searchLoading && root.searchTracks.length > 0 && q === (Tmus.query ?? "")) {
                            root._navTransaction = true;
                            try {
                                if (root.stackDepth > 0) {
                                    root.viewStack = [];
                                    root.clearPendingFrameSelection();
                                }
                                root.searchZone = "tracks";
                                root.rootCursor = 0;
                                root.captureRootSelectionKey();
                            } finally {
                                root._navTransaction = false;
                            }
                            if (enteringSearch)
                                root.persistSessionState(false, { recordReason: "search" });
                            root.playContextList(root.searchTracks, 0, false);
                            root.forceActiveFocus();
                        } else {
                            searchDebounce.stop();
                            suggestDebounce.stop();
                            root._navTransaction = true;
                            try {
                                root.pendingQuickPlayFirst = true;
                                if (root.stackDepth > 0) {
                                    root.viewStack = [];
                                    root.clearPendingFrameSelection();
                                }
                                if (q !== (Tmus.query ?? "")) {
                                    root.searchScope = "all";
                                    root.lastSearchedQuery = q;
                                    Tmus.search(q);
                                }
                            } finally {
                                root._navTransaction = false;
                            }
                            root.persistSessionState(false, enteringSearch ? { recordReason: "search" } : { replaceHistory: true });
                            root.forceActiveFocus();
                        }
                    }
                    onExitSearch: {
                        root.launchpadActive = false;
                        root.launchpadCursor = -1;
                        const q = header.searchText.trim();
                        const enteringSearch = q.length > 0 && !root.isCurrentlyOnSearchRoute();
                        if (searchDebounce.running || (q.length > 0 && q !== (Tmus.query ?? ""))) {
                            searchDebounce.stop();
                            if (q.length > 0) Tmus.search(q);
                        }
                        if (root.stackDepth > 0 || !q.length)
                            header.searchExpanded = false;
                        root.persistSessionState(false, q.length > 0 ? { recordReason: enteringSearch ? "search" : "searchCommit" } : { replaceHistory: true });
                        root.forceActiveFocus();
                    }
                    onMoveIntoResults: {
                        searchDebounce.stop();
                        const q = header.searchText.trim();
                        if (!q.length && root.stackDepth === 0 && typeof launchpad.itemCount === "function" && launchpad.itemCount() > 0) {
                            root.launchpadActive = true;
                            root.launchpadCursor = 0;
                            root.forceActiveFocus();
                            return;
                        }
                        const enteringSearch = q.length > 0 && !root.isCurrentlyOnSearchRoute();
                        root._navTransaction = true;
                        try {
                            if (q.length > 0 && q !== (Tmus.query ?? "")) {
                                root.searchScope = "all";
                                root.pendingSearchInitialZone = true;
                                root.lastSearchedQuery = q;
                                Tmus.search(q);
                            }
                            if (q.length > 0 && root.stackDepth > 0) {
                                root.viewStack = [];
                                root.clearPendingFrameSelection();
                            }
                            root.searchZone = (q.length > 0 && root.searchScope === "all" && root.searchArtists.length > 0) ? "artists" : "tracks";
                            root.artistStripCursor = 0;
                            root.rootCursor = 0;
                            root.rootSelectedKey = "";
                        } finally {
                            root._navTransaction = false;
                        }
                        root.persistSessionState(false, q.length > 0 ? { recordReason: enteringSearch ? "search" : "searchCommit" } : { replaceHistory: true });
                        root.forceActiveFocus();
                    }
                    onClearSearch: root.clearSearchExplicit()
                    onCtrlDrillIn: {
                        // Ranger Ctrl+L right from SEARCH mode!
                        const q = header.searchText.trim();
                        if (!q.length && root.stackDepth === 0 && launchpad.visible) {
                            const lpCount = typeof launchpad.itemCount === "function" ? launchpad.itemCount() : 0;
                            if (lpCount > 0) {
                                root.launchpadActive = true;
                                root.launchpadCursor = Math.max(0, Math.min(lpCount - 1, root.launchpadCursor));
                                root.forceActiveFocus();
                            }
                            return;
                        }
                        if (searchDebounce.running || (q.length > 0 && q !== (Tmus.query ?? ""))) {
                            searchDebounce.stop();
                            if (q.length > 0) {
                                root.pendingSearchInitialZone = true;
                                root.lastSearchedQuery = q;
                                Tmus.search(q);
                            }
                            root.forceActiveFocus();
                            return;
                        }
                        root.forceActiveFocus();
                        if (!Tmus.searchLoading)
                            root.rangerDrillIn();
                    }
                    onCtrlDrillOut: {
                        // Ranger Ctrl+H from SEARCH mode: ONLY blur -> NORMAL (matches Esc; never double-pops!)
                        root.launchpadActive = false;
                        root.launchpadCursor = -1;
                        const q = header.searchText.trim();
                        if (searchDebounce.running || (q.length > 0 && q !== (Tmus.query ?? ""))) {
                            searchDebounce.stop();
                            if (q.length > 0) Tmus.search(q);
                        }
                        if (root.stackDepth > 0 || !q.length)
                            header.searchExpanded = false;
                        root.persistSessionState(false, q.length > 0 ? { recordReason: "searchCommit" } : { replaceHistory: true });
                        root.forceActiveFocus();
                    }
                    onCtrlMoveVertical: delta => {
                        const q = header.searchText.trim();
                        if (!q.length && root.stackDepth === 0 && launchpad.visible) {
                            const lpCount = typeof launchpad.itemCount === "function" ? launchpad.itemCount() : 0;
                            if (lpCount > 0 && delta > 0) {
                                root.launchpadActive = true;
                                root.launchpadCursor = 0;
                                root.forceActiveFocus();
                            }
                            return;
                        }
                        root.moveVertical(delta);
                    }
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
                            const alt = !!(event.modifiers & Qt.AltModifier);
                            const meta = !!(event.modifiers & Qt.MetaModifier);
                            const shift = !!(event.modifiers & Qt.ShiftModifier);
                            const scan = event.nativeScanCode;
                            const ch = (event.text || "").toLowerCase();

                            // Allowlist: Ctrl+Up/Down bubbles to MediaShade volume
                            if (ctrl && !alt && !meta && (event.key === Qt.Key_Up || event.key === Qt.Key_Down)) {
                                event.accepted = false;
                                return;
                            }
                            if (event.key === Qt.Key_Escape || (ctrl && !alt && !meta && !shift && (event.key === Qt.Key_H || scan === 43 || ch === "р"))) {
                                if (!event.isAutoRepeat) {
                                    root.closeLocalFilter();
                                    root.forceActiveFocus();
                                }
                                event.accepted = true;
                                return;
                            }
                            if (ctrl && !alt && !meta && !shift && (event.key === Qt.Key_U || scan === 30 || ch === "г")) {
                                if (!event.isAutoRepeat)
                                    localFilterInput.text = "";
                                event.accepted = true;
                                return;
                            }
                            if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Down) {
                                if (!event.isAutoRepeat)
                                    root.forceActiveFocus();
                                event.accepted = true;
                                return;
                            }
                            if (ctrl && !alt && !meta && !shift && (event.key === Qt.Key_L || scan === 46 || ch === "д")) {
                                if (!event.isAutoRepeat) {
                                    root.forceActiveFocus();
                                    root.rangerDrillIn();
                                }
                                event.accepted = true;
                                return;
                            }
                            if (ctrl && !alt && !meta && !shift && (event.key === Qt.Key_J || scan === 44 || ch === "о" || event.key === Qt.Key_N || scan === 57 || ch === "т")) {
                                root.moveVertical(1);
                                event.accepted = true;
                                return;
                            }
                            if (ctrl && !alt && !meta && !shift && (event.key === Qt.Key_K || scan === 45 || ch === "л" || event.key === Qt.Key_P || scan === 33 || ch === "з")) {
                                root.moveVertical(-1);
                                event.accepted = true;
                                return;
                            }
                            // Swallow navigation keys that TextInput ignores so they never leak
                            if (event.key === Qt.Key_Up || event.key === Qt.Key_Tab || event.key === Qt.Key_Backtab
                                || event.key === Qt.Key_PageUp || event.key === Qt.Key_PageDown
                                || event.key === Qt.Key_Menu || (shift && event.key === Qt.Key_F10)) {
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
                        ? rootStageCol.implicitHeight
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

                        // ROOT STAGE: Frameless Heading + Launchpad / Live Suggest Strip + Active Root Tab
                        Column {
                            id: rootStageCol

                            visible: root.activeViewType === "root"
                            width: parent.width
                            spacing: root.compact ? 6 : 10

                            // Frameless Editorial Heading (!compact root browsing: Library / Queue / For You)
                            Column {
                                id: rootHeading
                                visible: !root.compact && !root.searching && root.stackDepth === 0 && !launchpad.visible
                                width: parent.width
                                spacing: 3

                                Label {
                                    width: parent.width
                                    text: root.rootTab === "library"
                                        ? "Library"
                                        : (root.rootTab === "foryou" ? "For You" : "Queue")
                                    font.pixelSize: 28
                                    font.weight: Font.DemiBold
                                    color: Theme.text
                                    elide: Text.ElideRight
                                }

                                Label {
                                    width: parent.width
                                    text: {
                                        if (root.rootTab === "library") {
                                            const n = Tmus.library ? Tmus.library.length : 0;
                                            return n > 0 ? (n + (n === 1 ? " playlist" : " playlists")) : "Your playlists";
                                        }
                                        if (root.rootTab === "queue") {
                                            const n = Tmus.queue ? Tmus.queue.length : 0;
                                            if (n <= 0) return "Queue is empty";
                                            return Tmus.queueIndex >= 0
                                                ? ("Track " + (Tmus.queueIndex + 1) + " of " + n)
                                                : (n + (n === 1 ? " track" : " tracks"));
                                        }
                                        const src = Tmus.source === "ytmusic" ? "YouTube Music" : (Tmus.source === "soundcloud" ? "SoundCloud" : "YTM + SoundCloud");
                                        return "Taste mix & discovery · " + src;
                                    }
                                    font.pixelSize: 13
                                    color: Qt.alpha(Theme.text, 0.64)
                                    elide: Text.ElideRight
                                }
                            }

                            // Live Search Suggestions Strip (Tmus.suggestItems + suggestQueries, guarded by query+source match)
                            TmusSuggestStrip {
                                id: suggestStrip

                                visible: root.suggestMatchesInput && root.stackDepth === 0 && hasContent
                                width: parent.width
                                items: Tmus.suggestItems ?? []
                                queries: Tmus.suggestQueries ?? []
                                currentQuery: header.searchText
                                compact: root.compact
                                reducedMotion: root.reducedMotion

                                onArtistClicked: art => {
                                    root.pendingQuickPlayFirst = false;
                                    searchDebounce.stop();
                                    suggestDebounce.stop();
                                    if (typeof Tmus.cancelPendingSearch === "function") Tmus.cancelPendingSearch();
                                    const target = root.extractArtistSummary(art);
                                    if (target) {
                                        header.blurSearch();
                                        root.pushArtist(target.provider, target.artistId, target.name, false, false);
                                    }
                                }
                                onTrackClicked: tr => {
                                    root.pendingQuickPlayFirst = false;
                                    searchDebounce.stop();
                                    suggestDebounce.stop();
                                    const q = header.searchText.trim();
                                    header.blurSearch();
                                    // Keep search results synced to typed query while starting instant radio from hit track
                                    if (q.length > 0 && q !== (Tmus.query ?? "")) {
                                        root.lastSearchedQuery = q;
                                        Tmus.search(q);
                                        root.persistSessionState(false, { recordReason: "searchCommit" });
                                    }
                                    root.triggerRadioForTrack(tr);
                                    root.forceActiveFocus();
                                }
                                onReleaseClicked: rel => {
                                    root.pendingQuickPlayFirst = false;
                                    searchDebounce.stop();
                                    suggestDebounce.stop();
                                    if (typeof Tmus.cancelPendingSearch === "function") Tmus.cancelPendingSearch();
                                    header.blurSearch();
                                    root.pushRelease(rel, "");
                                }
                                onPlaylistClicked: pl => {
                                    root.pendingQuickPlayFirst = false;
                                    searchDebounce.stop();
                                    suggestDebounce.stop();
                                    if (typeof Tmus.cancelPendingSearch === "function") Tmus.cancelPendingSearch();
                                    header.blurSearch();
                                    root.pushPlaylist(pl);
                                }
                                onQueryClicked: q => {
                                    root.pendingQuickPlayFirst = false;
                                    searchDebounce.stop();
                                    suggestDebounce.stop();
                                    root._navTransaction = true;
                                    try {
                                        root.searchScope = "all";
                                        root.rootCursor = 0;
                                        root.rootSelectedKey = "";
                                        root.artistStripCursor = 0;
                                        root.pendingSearchInitialZone = true;
                                        root.lastSearchedQuery = q;
                                        header.searchText = q;
                                    } finally {
                                        root._navTransaction = false;
                                    }
                                    Tmus.search(q);
                                    root.persistSessionState(false, { recordReason: "searchCommit" });
                                    root.forceActiveFocus();
                                }
                            }

                            // Empty-Search Launchpad (shown when typing focus is active or launchpad keyboard-nav active & query empty)
                            TmusSearchLaunchpad {
                                id: launchpad

                                visible: !root.searching && (header.searchActiveFocus || root.launchpadActive) && root.stackDepth === 0
                                width: parent.width
                                recentArtists: Tmus.recentArtists ?? []
                                recentSearches: Tmus.recentSearches ?? []
                                fallbackArtists: Tmus.recommendFeed?.artists_for_you ?? []
                                keyboardActive: root.launchpadActive
                                cursor: root.launchpadCursor
                                compact: root.compact
                                reducedMotion: root.reducedMotion

                                onArtistClicked: art => {
                                    root.launchpadActive = false;
                                    root.launchpadCursor = -1;
                                    const target = root.extractArtistSummary(art);
                                    if (target) root.pushArtist(target.provider, target.artistId, target.name, false, false);
                                }
                                onSearchClicked: q => {
                                    searchDebounce.stop();
                                    suggestDebounce.stop();
                                    root.launchpadActive = false;
                                    root.launchpadCursor = -1;
                                    root._navTransaction = true;
                                    try {
                                        root.searchScope = "all";
                                        root.rootCursor = 0;
                                        root.rootSelectedKey = "";
                                        root.artistStripCursor = 0;
                                        root.pendingSearchInitialZone = true;
                                        root.lastSearchedQuery = q;
                                        header.searchText = q;
                                    } finally {
                                        root._navTransaction = false;
                                    }
                                    Tmus.search(q);
                                    root.persistSessionState(false, { recordReason: "searchCommit" });
                                    root.forceActiveFocus();
                                }
                                onSearchRemoved: q => {
                                    if (typeof Tmus.removeRecentSearch === "function") Tmus.removeRecentSearch(q);
                                    Qt.callLater(() => {
                                        const lpCount = typeof launchpad.itemCount === "function" ? launchpad.itemCount() : 0;
                                        if (lpCount <= 0) {
                                            root.launchpadActive = false;
                                            root.launchpadCursor = -1;
                                        } else if (root.launchpadCursor >= lpCount) {
                                            root.launchpadCursor = lpCount - 1;
                                        }
                                    });
                                }
                                onClearSearchesClicked: {
                                    if (typeof Tmus.clearRecentSearches === "function") Tmus.clearRecentSearches();
                                    Qt.callLater(() => {
                                        const lpCount = typeof launchpad.itemCount === "function" ? launchpad.itemCount() : 0;
                                        if (lpCount <= 0) {
                                            root.launchpadActive = false;
                                            root.launchpadCursor = -1;
                                        } else if (root.launchpadCursor >= lpCount) {
                                            root.launchpadCursor = lpCount - 1;
                                        }
                                    });
                                }
                                onArtistRemoved: art => {
                                    if (typeof Tmus.removeRecentArtist === "function") Tmus.removeRecentArtist(art);
                                    Qt.callLater(() => {
                                        const lpCount = typeof launchpad.itemCount === "function" ? launchpad.itemCount() : 0;
                                        if (lpCount <= 0) {
                                            root.launchpadActive = false;
                                            root.launchpadCursor = -1;
                                        } else if (root.launchpadCursor >= lpCount) {
                                            root.launchpadCursor = lpCount - 1;
                                        }
                                    });
                                }
                            }

                            // VIEW A0: "For You" Root Tab (Taste Mix | YTM Home | Vault · Gems)
                            TmusForYou {
                                id: forYouView

                                visible: !root.searching && root.rootTab === "foryou"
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
                                discoverMode: root.forYouDiscover
                                activeSource: Tmus.source ?? ""
                                keyboardLocked: keyboardLock.running
                                focusZone: root.forYouZone
                                artistCursor: root.forYouArtistCursor
                                cursor: root.forYouCursor
                                compact: root.compact
                                reducedMotion: root.reducedMotion
                                playingTrackId: Tmus.trackId ?? ""
                                isPlayingAudio: Tmus.playing
                                ratingsVersion: Tmus.ratingsVersion
                                listHeight: Math.max((root.rowHeight + root.rowSpacing) * (root.compact ? 3 : 4), root.baseListHeight - 32 - (rootHeading.visible ? rootHeading.implicitHeight + 10 : 0) - (launchpad.visible ? launchpad.implicitHeight + 8 : 0))

                                onSubTabSelected: tab => {
                                    root.setForYouSubTab(tab);
                                    root.forceActiveFocus();
                                }
                                onDiscoverModeSelected: disc => {
                                    root.setForYouDiscoverMode(disc);
                                    root.forceActiveFocus();
                                }
                                onRefreshRecommendRequested: {
                                    if (typeof Tmus.refreshRecommend === "function") Tmus.refreshRecommend(true);
                                    root.forceActiveFocus();
                                }
                                onRefreshHomeRequested: {
                                    if (typeof Tmus.refreshHome === "function") Tmus.refreshHome(true);
                                    root.forceActiveFocus();
                                }
                                onLoadMoreHomeRequested: {
                                    if (typeof Tmus.loadMoreHome === "function") Tmus.loadMoreHome();
                                    root.forceActiveFocus();
                                }
                                onArtistCursorHovered: (item, x, y, idx) => root.hoverForYouArtist(item, x, y, idx)
                                onArtistActivated: (art, idx) => {
                                    if (typeof idx === "number" && idx >= 0) {
                                        root.forYouZone = "artists";
                                        root.forYouArtistCursor = idx;
                                    }
                                    const target = root.extractArtistSummary(art);
                                    if (target) root.pushArtist(target.provider, target.artistId, target.name, false, false);
                                }
                                onRowSelected: idx => {
                                    root.forYouZone = "tracks";
                                    root.forYouCursor = idx;
                                    root.captureForYouSelectionKey();
                                    root.forceActiveFocus();
                                }
                                onTrackActivated: (tracksList, idx) => {
                                    root.forYouZone = "tracks";
                                    root.forYouCursor = idx;
                                    root.captureForYouSelectionKey();
                                    root.playContextList(tracksList, idx, false);
                                    root.forceActiveFocus();
                                }
                                onTrackArtist: tr => {
                                    root.openArtistFromTrack(tr, true);
                                    root.forceActiveFocus();
                                }
                                onTrackArtistRef: (tr, refObj) => {
                                    root.openArtistRef(tr, refObj);
                                    root.forceActiveFocus();
                                }
                                onTrackQueueNext: tr => {
                                    if (typeof Tmus.queueNext === "function") Tmus.queueNext(tr, tr.title || "");
                                    root.forceActiveFocus();
                                }
                                onTrackRadio: tr => {
                                    root.triggerRadioForTrack(tr);
                                    root.forceActiveFocus();
                                }
                                onTrackLike: tr => {
                                    Tmus.toggleLike(tr?.id);
                                    root.forceActiveFocus();
                                }
                                onTrackContextMenu: (tr, idx, gx, gy) => {
                                    root.forYouZone = "tracks";
                                    root.forYouCursor = idx;
                                    root.captureForYouSelectionKey();
                                    const p = forYouView.mapToItem(root, gx, gy);
                                    root.openTrackContextMenu(tr, idx, idx, p.x, p.y);
                                }
                                onShelfItemActivated: shItem => {
                                    if (!shItem) return;
                                    if (shItem.kind === "artist") {
                                        const target = root.extractArtistSummary(shItem);
                                        if (target) root.pushArtist(target.provider, target.artistId, target.name, false, false);
                                    } else if (shItem.kind === "album" || shItem.kind === "single" || shItem.kind === "ep") {
                                        root.pushRelease(shItem, "");
                                    } else if (shItem.kind === "playlist") {
                                        root.pushPlaylist(shItem);
                                    } else if (shItem.kind === "track" || shItem.track) {
                                        root.playContextList([shItem], 0, false);
                                        root.forceActiveFocus();
                                    }
                                }
                                onVaultPlayAll: shuffle => {
                                    const list = forYouView.activeTrackList();
                                    if (list.length > 0) root.playContextList(list, 0, shuffle);
                                    root.forceActiveFocus();
                                }
                                onRowHovered: (item, x, y, idx) => root.hoverForYouRow(item, x, y, idx)
                            }

                            // VIEW A1: Root Queue | Library | Search Results (with Scopes)
                            Column {
                                id: rootViewCol

                                visible: root.searching || root.rootTab !== "foryou"
                                width: parent.width
                                spacing: root.compact ? 6 : 8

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
                                                root.rootSelectedKey = "";
                                                root.searchZone = "tracks";
                                                searchGrid.contentY = searchGrid.originY;
                                                root.persistSessionState(false, { replaceHistory: true });
                                                root.forceActiveFocus();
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
                                keyboardLocked: keyboardLock.running
                                compact: root.compact
                                reducedMotion: root.reducedMotion

                                onCursorHovered: (item, x, y, idx) => root.hoverSearchArtist(item, x, y, idx)
                                onArtistActivated: (art, idx) => {
                                    if (typeof idx === "number" && idx >= 0) {
                                        root.searchZone = "artists";
                                        root.artistStripCursor = idx;
                                    }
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
                                    if (rootHeading.visible) h -= rootHeading.implicitHeight + 10;
                                    if (suggestStrip.visible) h -= suggestStrip.implicitHeight + 10;
                                    if (launchpad.visible) h -= launchpad.implicitHeight + 10;
                                    if (scopeBar.visible) h -= 30;
                                    if (artistStrip.visible) h -= artistStrip.implicitHeight + 24;
                                    return Math.max((root.rowHeight + root.rowSpacing) * (root.compact ? 2 : 3), h);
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

                                    property real pendingOffset: -1
                                    property bool restoring: false

                                    function currentScrollOffset() {
                                        if (pendingOffset >= 0) return pendingOffset;
                                        if (count <= 0) return 0;
                                        return Math.max(0, contentY - originY);
                                    }

                                    function noteUserScroll() {
                                        if (!root.active || !visible || restoring) return;
                                        pendingOffset = -1;
                                        gridScrollTimer.restart();
                                    }

                                    function saveCurrentScroll() {
                                        if (!root.active || !visible || restoring || pendingOffset >= 0 || count <= 0) return;
                                        const nextSM = Object.assign({}, root.scrollMemory);
                                        nextSM.searchGrid = Math.max(0, contentY - originY);
                                        root.scrollMemory = nextSM;
                                    }

                                    function scheduleRestore(off) {
                                        pendingOffset = Math.max(0, off || 0);
                                        applyPending();
                                        Qt.callLater(applyPending);
                                    }

                                    function applyPending() {
                                        if (pendingOffset < 0 || !root.active || !visible || height <= 0 || count <= 0 || contentHeight <= 0)
                                            return;
                                        const cols = root.compact ? 1 : 2;
                                        const estH = Math.ceil(count / cols) * cellHeight;
                                        const neededH = pendingOffset > 0 ? Math.min(estH, pendingOffset + height) : 0;
                                        if (pendingOffset > 0 && ((contentHeight <= height && estH > height) || contentHeight + 4 < neededH))
                                            return;
                                        restoring = true;
                                        try {
                                            const maxOff = Math.max(0, contentHeight - height);
                                            contentY = originY + Math.max(0, Math.min(pendingOffset, maxOff));
                                            pendingOffset = -1;
                                        } finally {
                                            restoring = false;
                                        }
                                    }

                                    anchors.fill: parent
                                    anchors.rightMargin: 8
                                    visible: rootListWrap.isGridScope && root.rootDisplayRows.length > 0
                                    clip: true
                                    boundsBehavior: Flickable.StopAtBounds
                                    cellWidth: Math.floor(width / (root.compact ? 1 : 2))
                                    cellHeight: 68
                                    model: rootListWrap.isGridScope ? root.rootDisplayRows.length : 0

                                    onCountChanged: if (root.active) applyPending()
                                    onHeightChanged: if (root.active) applyPending()
                                    onContentHeightChanged: if (root.active) applyPending()
                                    onVisibleChanged: if (visible && root.active) applyPending()
                                    onMovementStarted: noteUserScroll()
                                    onContentYChanged: {
                                        if (moving || dragging || flicking || gridScrollTimer.running)
                                            saveCurrentScroll();
                                    }

                                    Timer {
                                        id: gridScrollTimer
                                        interval: 380
                                        onTriggered: {
                                            searchGrid.saveCurrentScroll();
                                            root.persistSessionState();
                                        }
                                    }

                                    WheelHandler {
                                        target: null
                                        onWheel: event => {
                                            searchGrid.noteUserScroll();
                                            event.accepted = false;
                                        }
                                    }

                                    delegate: Item {
                                        required property int index
                                        readonly property var entry: root.rootDisplayRows[index]?.entry ?? ({})
                                        readonly property bool selected: index === root.rootCursor
                                        readonly property bool isArtist: root.searchScope === "artists"
                                        readonly property string imgUrl: entry.art_url ?? entry.avatar_url ?? ""

                                        width: searchGrid.cellWidth
                                        height: searchGrid.cellHeight

                                        Component.onCompleted: if (imgUrl) Art.fetch(imgUrl)
                                        onImgUrlChanged: if (imgUrl) Art.fetch(imgUrl)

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
                                            onPositionChanged: mouse => root.hoverRootRow(sgMouse, mouse.x, mouse.y, index)
                                            onClicked: {
                                                Sfx.tap("click");
                                                root.rootCursor = index;
                                                root.captureRootSelectionKey();
                                                root.activateRootItem(index);
                                                root.forceActiveFocus();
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
                                    property string trackedKey: root.searching ? "search" : root.rootTab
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
                                        if (!root.active || !visible || restoring || pendingIndex >= 0 || pendingOffset >= 0) return;
                                        if (root.rootDisplayRows !== tracks || trackedKey === "" || count <= 0 || count !== tracks.length) return;
                                        const nextSM = Object.assign({}, root.scrollMemory);
                                        nextSM[trackedKey] = currentScrollOffset();
                                        root.scrollMemory = nextSM;
                                        if (trackedKey === "queue") {
                                            root.queueScrollManual = true;
                                            root.queueManualTrackKey = root.playingTrackKey;
                                        }
                                    }

                                    function flushUserScroll() {
                                        if (!hadUserScroll) return;
                                        saveCurrentScroll();
                                        if (!moving && !rootVbar.pressed && !userScrollWindow.running) {
                                            hadUserScroll = false;
                                            root.persistSessionState();
                                        }
                                    }

                                    function shouldCenterPlaying() {
                                        if (root.searching || root.rootTab !== "queue" || root.localFilterOpen || root.playingDisplayIndex < 0)
                                            return false;
                                        if (!root.queueScrollManual) return true;
                                        return root.queueManualTrackKey !== root.playingTrackKey;
                                    }

                                    function scheduleRestore() {
                                        if (!root.active) return;
                                        if (root.suppressNextQueueRestore && !root.searching && root.rootTab === "queue") {
                                            root.suppressNextQueueRestore = false;
                                            return;
                                        }
                                        trackedKey = root.searching ? "search" : root.rootTab;
                                        hadUserScroll = false;
                                        userScrollWindow.stop();
                                        if (shouldCenterPlaying()) {
                                            pendingIndex = root.playingDisplayIndex;
                                            pendingOffset = -1;
                                            root.rootCursor = root.playingDisplayIndex;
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
                                        if (!root.active || !visible || height <= 0 || count <= 0 || count !== tracks.length || contentHeight <= 0)
                                            return;
                                        if (pendingIndex < 0 && pendingOffset < 0) return;
                                        const step = root.rowHeight + root.rowSpacing;
                                        const estContentH = Math.max(0, count * step - root.rowSpacing);
                                        if (pendingIndex < 0 && pendingOffset > 0) {
                                            const neededH = Math.min(estContentH, pendingOffset + height);
                                            if ((contentHeight <= height && estContentH > height) || contentHeight + 4 < neededH)
                                                return;
                                        }
                                        restoring = true;
                                        try {
                                            if (pendingIndex >= 0 && pendingIndex < count) {
                                                positionViewAtIndex(pendingIndex, ListView.Center);
                                                pendingIndex = -1;
                                            } else if (pendingOffset >= 0) {
                                                const maxOff = Math.max(0, contentHeight - height);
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
                                    spacing: root.rowSpacing
                                    model: !rootListWrap.isGridScope ? tracks.length : 0
                                    boundsBehavior: Flickable.StopAtBounds
                                    onTracksChanged: if (root.active) scheduleRestore()
                                    onCountChanged: {
                                        if (!restoring) settledCount = count;
                                        if (root.active) applyPending();
                                    }
                                    onHeightChanged: if (root.active) applyPending()
                                    onContentHeightChanged: if (root.active) applyPending()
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
                                        onRowSelected: {
                                            root.rootCursor = index;
                                            root.captureRootSelectionKey();
                                            if (root.searching && root.searchScope === "all") root.searchZone = "tracks";
                                            root.forceActiveFocus();
                                        }
                                        onActivated: {
                                            root.rootCursor = index;
                                            root.captureRootSelectionKey();
                                            if (root.searching && root.searchScope === "all") root.searchZone = "tracks";
                                            root.activateRootItem(index);
                                            root.forceActiveFocus();
                                        }
                                        onArtistClicked: {
                                            root.rootCursor = index;
                                            root.captureRootSelectionKey();
                                            root.openArtistFromTrack(itemTrack, true);
                                            root.forceActiveFocus();
                                        }
                                        onArtistRefClicked: refObj => {
                                            root.rootCursor = index;
                                            root.captureRootSelectionKey();
                                            root.openArtistRef(itemTrack, refObj);
                                            root.forceActiveFocus();
                                        }
                                        onQueueNextClicked: {
                                            root.rootCursor = index;
                                            root.captureRootSelectionKey();
                                            if (typeof Tmus.queueNext === "function") Tmus.queueNext(itemTrack, itemTrack.title || "");
                                            root.forceActiveFocus();
                                        }
                                        onRadioClicked: {
                                            root.rootCursor = index;
                                            root.captureRootSelectionKey();
                                            root.triggerRadioForTrack(itemTrack);
                                            root.forceActiveFocus();
                                        }
                                        onRemoveClicked: {
                                            root.rootCursor = index;
                                            root.captureRootSelectionKey();
                                            if (typeof Tmus.queueRemove === "function") Tmus.queueRemove(rowObj.origIndex);
                                            root.forceActiveFocus();
                                        }
                                        onLikeClicked: {
                                            root.rootCursor = index;
                                            root.captureRootSelectionKey();
                                            Tmus.toggleLike(itemTrack?.id);
                                            root.forceActiveFocus();
                                        }
                                        onContextMenuRequested: (lx, ly) => {
                                            root.rootCursor = index;
                                            root.captureRootSelectionKey();
                                            const p = mapToItem(root, lx, ly);
                                            if (isLibRow)
                                                root.openPlaylistContextMenu(itemEntry, index, p.x, p.y);
                                            else
                                                root.openTrackContextMenu(itemTrack, index, rowObj.origIndex, p.x, p.y);
                                        }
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
                            releaseKindFilter: root.frameReleaseKindFilter
                            listHeight: Math.max(root.compact ? 210 : 284, root.baseListHeight - (root.compact ? 95 : 108))

                            onSubTabSelected: tab => {
                                root.setArtistSubTab(tab);
                                root.forceActiveFocus();
                            }
                            onReleaseKindFilterSelected: kind => {
                                root.frameReleaseKindFilter = kind;
                                root.frameCursor = 0;
                                root.frameSelectedKey = "";
                                root.clampFrameCursor();
                                root.persistSessionState();
                                root.forceActiveFocus();
                            }
                            onFilterToggleClicked: root.toggleLocalFilter()
                            onScFeedKindSelected: kind => {
                                root.scFeedKind = kind;
                                root.frameCursor = 0;
                                root.frameSelectedKey = "";
                                if (root.topFrame?.key && typeof Tmus.loadArtistFeed === "function")
                                    Tmus.loadArtistFeed(root.topFrame.key, kind, false);
                                root.persistSessionState();
                                root.forceActiveFocus();
                            }
                            onScFeedRetryRequested: {
                                if (root.topFrame?.key && typeof Tmus.loadArtistFeed === "function")
                                    Tmus.loadArtistFeed(root.topFrame.key, root.scFeedKind, true);
                                root.forceActiveFocus();
                            }
                            onPlayAll: shuffle => {
                                if (typeof Tmus.playArtistAll === "function")
                                    Tmus.playArtistAll(shuffle);
                                else if (Tmus.artistProfile?.top_tracks?.length > 0)
                                    root.playContextList(Tmus.artistProfile.top_tracks, 0, shuffle);
                                root.forceActiveFocus();
                            }
                            onStartRadio: {
                                root.triggerArtistRadio();
                                root.forceActiveFocus();
                            }
                            onCrossProviderClicked: {
                                root.triggerCrossProvider();
                                root.forceActiveFocus();
                            }
                            onCopyLinkClicked: {
                                if (Tmus.artistProfile)
                                    root.copyShareLinkFor(Tmus.artistProfile, "artist");
                                root.forceActiveFocus();
                            }
                            onRowSelected: displayIdx => {
                                root.frameCursor = displayIdx;
                                root.captureFrameSelectionKey();
                                root.forceActiveFocus();
                            }
                            onTrackActivated: (origIdx, displayIdx) => {
                                if (typeof displayIdx === "number" && displayIdx >= 0) {
                                    root.frameCursor = displayIdx;
                                    root.captureFrameSelectionKey();
                                }
                                const tracks = Tmus.artistProfile?.top_tracks ?? [];
                                if (tracks.length > 0) root.playContextList(tracks, origIdx, false);
                                root.forceActiveFocus();
                            }
                            onFeedTrackActivated: idx => {
                                root.frameCursor = idx;
                                root.captureFrameSelectionKey();
                                const feed = Tmus.artistFeedTracks ?? [];
                                if (feed.length > 0) root.playContextList(feed, idx, false);
                                root.forceActiveFocus();
                            }
                            onTrackArtist: tr => {
                                root.openArtistFromTrack(tr, true);
                                root.forceActiveFocus();
                            }
                            onTrackArtistRef: (tr, refObj) => {
                                root.openArtistRef(tr, refObj);
                                root.forceActiveFocus();
                            }
                            onTrackQueueNext: tr => {
                                if (typeof Tmus.queueNext === "function") Tmus.queueNext(tr, tr.title || "");
                                root.forceActiveFocus();
                            }
                            onTrackRadio: tr => {
                                root.triggerRadioForTrack(tr);
                                root.forceActiveFocus();
                            }
                            onTrackLike: tr => {
                                Tmus.toggleLike(tr?.id);
                                root.forceActiveFocus();
                            }
                            onTrackContextMenu: (tr, displayIdx, origIdx, gx, gy) => {
                                root.frameCursor = displayIdx;
                                root.captureFrameSelectionKey();
                                const p = artistView.mapToItem(root, gx, gy);
                                root.openTrackContextMenu(tr, displayIdx, origIdx, p.x, p.y);
                            }
                            onReleaseActivated: (rel, idx) => {
                                if (typeof idx === "number" && idx >= 0)
                                    root.frameCursor = idx;
                                root.pushRelease(rel, Tmus.artistProfile?.name || root.topFrame?.title || "");
                            }
                            onRelatedActivated: (art, idx) => {
                                if (typeof idx === "number" && idx >= 0)
                                    root.frameCursor = idx;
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
                                root.forceActiveFocus();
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
                            editablePlaylist: !isRel && typeof Tmus.isLocalPlaylist === "function" && Tmus.isLocalPlaylist(root.topFrame?.meta)
                            tracks: isRel ? (Tmus.releaseTracks ?? []) : (Tmus.playlistTracks ?? [])
                            loading: isRel ? !!(Tmus.releaseLoading) : !!(Tmus.playlistLoading)
                            refreshing: isRel ? !!(Tmus.releaseRefreshing) : !!(Tmus.playlistRefreshing)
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
                                if (!isRel && Tmus.playlistId) {
                                    if (shuffle)
                                        Tmus.send(["shuffle", "on"]);
                                    Tmus.send(["play-playlist", Tmus.playlistId]);
                                } else if (isRel && typeof Tmus.playRelease === "function") {
                                    if (shuffle)
                                        Tmus.send(["shuffle", "on"]);
                                    Tmus.playRelease("");
                                } else if (tracks.length > 0) {
                                    root.playContextList(tracks, 0, shuffle);
                                }
                                root.forceActiveFocus();
                            }
                            onStartRadio: {
                                if (tracks.length > 0) root.triggerRadioForTrack(tracks[0]);
                                root.forceActiveFocus();
                            }
                            onFilterToggleClicked: root.toggleLocalFilter()
                            onRefreshRequested: {
                                root.refreshActiveView();
                                root.forceActiveFocus();
                            }
                            onCopyLinkClicked: {
                                if (meta) root.copyShareLinkFor(meta, isRel ? "release" : "playlist");
                                root.forceActiveFocus();
                            }
                            onArtistClicked: {
                                if (root.stackDepth >= 2 && root.viewStack[root.stackDepth - 2].type === "artist")
                                    root.popView();
                                else if (tracks.length > 0)
                                    root.openArtistFromTrack(tracks[0], false);
                                root.forceActiveFocus();
                            }
                            onRowSelected: displayIdx => {
                                root.frameCursor = displayIdx;
                                root.captureFrameSelectionKey();
                                root.forceActiveFocus();
                            }
                            onTrackActivated: (origIdx, displayIdx) => {
                                if (typeof displayIdx === "number" && displayIdx >= 0) {
                                    root.frameCursor = displayIdx;
                                    root.captureFrameSelectionKey();
                                }
                                const tr = tracks[origIdx];
                                if (!tr) return;
                                if (isRel && typeof Tmus.playRelease === "function")
                                    Tmus.playRelease(Tmus.keyOf(tr.id));
                                else if (!isRel && Tmus.playlistId)
                                    Tmus.send(["play-playlist", Tmus.playlistId, "--track", Tmus.keyOf(tr.id)]);
                                else
                                    root.playContextList(tracks, origIdx, false);
                                root.forceActiveFocus();
                            }
                            onTrackArtist: tr => {
                                root.openArtistFromTrack(tr, true);
                                root.forceActiveFocus();
                            }
                            onTrackArtistRef: (tr, refObj) => {
                                root.openArtistRef(tr, refObj);
                                root.forceActiveFocus();
                            }
                            onTrackQueueNext: tr => {
                                if (typeof Tmus.queueNext === "function") Tmus.queueNext(tr, tr.title || "");
                                root.forceActiveFocus();
                            }
                            onTrackRadio: tr => {
                                root.triggerRadioForTrack(tr);
                                root.forceActiveFocus();
                            }
                            onTrackLike: tr => {
                                Tmus.toggleLike(tr?.id);
                                root.forceActiveFocus();
                            }
                            onTrackContextMenu: (tr, displayIdx, origIdx, gx, gy) => {
                                root.frameCursor = displayIdx;
                                root.captureFrameSelectionKey();
                                const p = releaseView.mapToItem(root, gx, gy);
                                root.openTrackContextMenu(tr, displayIdx, origIdx, p.x, p.y);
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
                                root.refreshActiveView();
                                root.forceActiveFocus();
                            }
                        }
                    }
                }

                // 3. Sleek 40px Mini Now-Playing Strip (narrow MediaShade fallback only; hidden in Cover + List Stage)
                TmusMiniPlayer {
                    id: miniPlayer

                    visible: !root.compact && !root.hideMiniPlayer && !!Tmus.track && !!(Tmus.track.title)
                    width: parent.width
                    active: root.active
                    reducedMotion: root.reducedMotion
                    onArtistClicked: root.openCurrentTrackArtist()
                    onTrackClicked: root.jumpToPlaying()
                    onInteracted: root.forceActiveFocus()
                }

                // 4. Focus-Gated, Mode-Reactive Keycap Footer
                TmusKeyFooter {
                    id: keyFooter

                    width: parent.width
                    shown: root.hasKeyboardFocus
                    compact: root.compact
                    hints: root.footerHints
                    statusNote: root.footerStatusNote
                }
            }

            // Floating Micro-Toast Pill (non-interactive, anchored cleanly above footer & miniPlayer)
            TmusToast {
                id: toast
                z: 25
                maxWidth: Math.max(180, parent.width - 28)
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.bottom: parent.bottom
                anchors.bottomMargin: (root.compact ? 8 : 14) + (keyFooter.visible ? keyFooter.height + 6 : 0) + (miniPlayer.visible ? miniPlayer.height + 8 : 0)
                reducedMotion: root.reducedMotion
            }
        }
    }

    // Card-level transparent dismiss scrim for Context Menu (blocks click-through to underlying rows)
    MouseArea {
        anchors.fill: parent
        z: 19
        visible: contextMenu.open
        acceptedButtons: Qt.AllButtons
        onPressed: mouse => {
            mouse.accepted = true;
            root.closeContextMenu();
            root.forceActiveFocus();
        }
    }

    // Track Right-Click / Menu Context & Multi-Artist Collab Picker Popover
    TmusContextMenu {
        id: contextMenu

        z: 20
        maxHeight: Math.max(160, root.height - 16)
        menuWidth: root.menuMode === "alt" ? 290 : 224
        reducedMotion: root.reducedMotion
        onTriggered: (action, payload) => root.runContextAction(action, payload)
        onClosed: root.closeContextMenu()
    }

    // Inline Add-to-Playlist / Save-Queue / New / Rename Modal Sheet
    TmusPlaylistPicker {
        id: playlistPicker
        compact: root.compact
        reducedMotion: root.reducedMotion
        onOpened: {
            root.cancelGChord();
            root.typing();
        }
        onClosed: {
            if (root.active)
                root.forceActiveFocus();
        }
    }

    // Vim `gg` chord timeout (450ms)
    Timer {
        id: gChordTimer
        interval: 450
        onTriggered: root.gPending = false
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
