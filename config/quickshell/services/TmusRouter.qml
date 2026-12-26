pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io

// Single canonical owner of Tmus GUI navigation, per-tab preserved workspaces,
// temporal browser history (Alt+Left / Alt+Right / mouse back & forward),
// identity-based selection restoration, and disk persistence (tmus-session.json).
Singleton {
    id: root

    readonly property int maxHistoryEntries: 64
    readonly property int maxStackDepth: 16

    property bool ready: false
    property int sessionRevision: 0
    property string activeTab: "queue" // "foryou" | "queue" | "library"
    property var workspaces: ({
        foryou: _defaultWorkspace(),
        queue: _defaultWorkspace(),
        library: _defaultWorkspace()
    })
    property var history: []
    property int historyIndex: -1
    property string lastSaveError: ""

    readonly property bool canGoBack: historyIndex > 0
    readonly property bool canGoForward: historyIndex >= 0 && historyIndex < history.length - 1

    readonly property var currentWorkspace: (workspaces && workspaces[activeTab]) ? workspaces[activeTab] : _defaultWorkspace()
    readonly property var activeStack: Array.isArray(currentWorkspace.stack) ? currentWorkspace.stack : []
    readonly property int activeStackDepth: activeStack.length
    readonly property var activeTopFrame: activeStackDepth > 0 ? activeStack[activeStackDepth - 1] : null
    readonly property string activeSearchText: typeof currentWorkspace.searchText === "string" ? currentWorkspace.searchText : ""
    readonly property string activeSelectedKey: {
        const ws = currentWorkspace;
        const st = Array.isArray(ws.stack) ? ws.stack : [];
        if (st.length > 0) {
            const top = st[st.length - 1];
            return (top && typeof top.selectedKey === "string") ? top.selectedKey : "";
        }
        if ((ws.searchText || "").trim().length > 0)
            return typeof ws.selectedKey === "string" ? ws.selectedKey : "";
        if (activeTab === "foryou") {
            const fk = forYouModeKey(ws.forYouSubTab ?? 0, !!ws.forYouDiscover);
            const mapKey = ws.forYouSelectedKeys && typeof ws.forYouSelectedKeys[fk] === "string"
                ? ws.forYouSelectedKeys[fk] : "";
            return mapKey || (typeof ws.selectedKey === "string" ? ws.selectedKey : "");
        }
        return typeof ws.selectedKey === "string" ? ws.selectedKey : "";
    }
    readonly property string currentRouteUrl: _routeUrlFor(activeTab, currentWorkspace)
    readonly property string resumeLabel: {
        const top = activeTopFrame;
        if (top && typeof top.title === "string" && top.title.trim().length > 0)
            return top.title.trim();
        const q = activeSearchText.trim();
        if (q.length > 0)
            return "Search: " + q;
        if (activeTab === "foryou")
            return "For You";
        if (activeTab === "library")
            return "Library";
        return "Queue";
    }

    property bool _dirty: false
    property bool _writing: false
    property bool _flushRequested: false
    property string _pendingWriteJson: ""
    property string _lastWrittenJson: ""
    property int _nextEntryId: 1

    signal hydrated()
    signal routeChanged(string reason)
    signal openShadeRequested(string tabName)

    function requestOpenShade(tabName) {
        openShadeRequested(typeof tabName === "string" ? tabName : "");
    }

    // --- Primitive Sanitization Helpers ---
    function _nonNegNumber(val, fallback) {
        return (typeof val === "number" && isFinite(val) && val >= 0) ? val : (fallback || 0);
    }

    function _nonNegInt(val, fallback) {
        return Math.floor(_nonNegNumber(val, fallback));
    }

    function _validTab(tab) {
        return (tab === "foryou" || tab === "queue" || tab === "library") ? tab : "queue";
    }

    function _validScope(scope) {
        return (scope === "all" || scope === "tracks" || scope === "artists"
            || scope === "albums" || scope === "playlists") ? scope : "all";
    }

    function forYouModeKey(sub, disc) {
        if (sub === 0) return disc ? "discover" : "mix";
        if (sub === 1) return "home";
        return "vault";
    }

    function _keyOf(obj) {
        if (!obj) return "";
        if (typeof obj === "string") return obj.trim();
        if (obj.track) return _keyOf(obj.track);
        if (obj.artist) return _keyOf(obj.artist);
        if (obj.id && typeof obj.id === "object") return _keyOf(obj.id);
        if (typeof obj.provider === "string" && obj.provider.length > 0 && obj.id !== undefined && obj.id !== null)
            return obj.provider + ":" + String(obj.id);
        return "";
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
                    cursor: _nonNegInt(v.cursor, 0),
                    selectedKey: typeof v.selectedKey === "string" ? v.selectedKey : "",
                    scrollOffset: _nonNegNumber(v.scrollOffset, 0)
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
            : ((f.type === "artist" && prov && aid) ? (prov + ":" + aid) : _keyOf(f.meta));
        if (!key)
            return null;
        return {
            type: f.type,
            key: key,
            provider: prov,
            artistId: aid,
            title: typeof f.title === "string" ? f.title : "",
            meta: _slimMeta(f.meta),
            artistName: typeof f.artistName === "string" ? f.artistName : "",
            subTab: _nonNegInt(f.subTab, 0),
            cursor: _nonNegInt(f.cursor, 0),
            selectedKey: typeof f.selectedKey === "string" ? f.selectedKey : "",
            scrollOffset: _nonNegNumber(f.scrollOffset, 0),
            scFeedKind: f.scFeedKind === "likes" ? "likes" : "reposts",
            releaseKindFilter: (f.releaseKindFilter === "album" || f.releaseKindFilter === "single" || f.releaseKindFilter === "playlist")
                ? f.releaseKindFilter : "all",
            subTabState: _slimSubTabState(f.subTabState)
        };
    }

    function _cloneStack(arr) {
        const out = [];
        if (!Array.isArray(arr))
            return out;
        const start = Math.max(0, arr.length - root.maxStackDepth);
        for (let i = start; i < arr.length; ++i) {
            const slim = _slimFrame(arr[i]);
            if (slim)
                out.push(slim);
        }
        return out;
    }

    function _defaultWorkspace() {
        return {
            stack: [],
            searchText: "",
            searchScope: "all",
            searchZone: "tracks",
            artistStripCursor: 0,
            cursor: 0,
            selectedKey: "",
            scrollOffset: 0,
            scrollGridOffset: 0,
            rootSnapshot: {
                cursor: 0,
                selectedKey: "",
                artistCursor: 0,
                searchZone: "tracks",
                scroll: 0,
                gridScroll: 0,
                fromSearch: false
            },
            forYouSubTab: 0,
            forYouDiscover: false,
            forYouZone: "tracks",
            forYouArtistCursor: 0,
            forYouCursors: { mix: 0, discover: 0, home: 0, vault: 0 },
            forYouSelectedKeys: { mix: "", discover: "", home: "", vault: "" },
            forYouScroll: { mix: 0, discover: 0, home: 0, vault: 0, artistsX: 0 },
            queueScrollManual: false,
            queueManualTrackKey: ""
        };
    }

    function _normalizeWorkspace(raw) {
        const src = (raw && typeof raw === "object") ? raw : ({});
        const snap = (src.rootSnapshot && typeof src.rootSnapshot === "object") ? src.rootSnapshot : ({});
        const fyc = (src.forYouCursors && typeof src.forYouCursors === "object") ? src.forYouCursors : ({});
        const fyk = (src.forYouSelectedKeys && typeof src.forYouSelectedKeys === "object") ? src.forYouSelectedKeys : ({});
        const fys = (src.forYouScroll && typeof src.forYouScroll === "object") ? src.forYouScroll : ({});
        const searchText = typeof src.searchText === "string" ? src.searchText : "";
        const searchZone = src.searchZone === "artists" ? "artists" : "tracks";
        const cursor = _nonNegInt(src.cursor, 0);
        const selectedKey = typeof src.selectedKey === "string" ? src.selectedKey : "";
        const scrollOffset = _nonNegNumber(src.scrollOffset, 0);
        const scrollGridOffset = _nonNegNumber(src.scrollGridOffset, 0);
        const artistStripCursor = _nonNegInt(src.artistStripCursor, 0);

        return {
            stack: _cloneStack(src.stack),
            searchText: searchText,
            searchScope: _validScope(src.searchScope),
            searchZone: searchZone,
            artistStripCursor: artistStripCursor,
            cursor: cursor,
            selectedKey: selectedKey,
            scrollOffset: scrollOffset,
            scrollGridOffset: scrollGridOffset,
            rootSnapshot: {
                cursor: _nonNegInt(snap.cursor, cursor),
                selectedKey: typeof snap.selectedKey === "string" ? snap.selectedKey : selectedKey,
                artistCursor: _nonNegInt(snap.artistCursor, artistStripCursor),
                searchZone: snap.searchZone === "artists" ? "artists" : searchZone,
                scroll: _nonNegNumber(snap.scroll, scrollOffset),
                gridScroll: _nonNegNumber(snap.gridScroll, scrollGridOffset),
                fromSearch: typeof snap.fromSearch === "boolean" ? snap.fromSearch : (searchText.trim().length > 0)
            },
            forYouSubTab: Math.max(0, Math.min(2, _nonNegInt(src.forYouSubTab, 0))),
            forYouDiscover: !!src.forYouDiscover,
            forYouZone: src.forYouZone === "artists" ? "artists" : "tracks",
            forYouArtistCursor: _nonNegInt(src.forYouArtistCursor, 0),
            forYouCursors: {
                mix: _nonNegInt(fyc.mix, 0),
                discover: _nonNegInt(fyc.discover, 0),
                home: _nonNegInt(fyc.home, 0),
                vault: _nonNegInt(fyc.vault, 0)
            },
            forYouSelectedKeys: {
                mix: typeof fyk.mix === "string" ? fyk.mix : "",
                discover: typeof fyk.discover === "string" ? fyk.discover : "",
                home: typeof fyk.home === "string" ? fyk.home : "",
                vault: typeof fyk.vault === "string" ? fyk.vault : ""
            },
            forYouScroll: {
                mix: _nonNegNumber(fys.mix, 0),
                discover: _nonNegNumber(fys.discover, 0),
                home: _nonNegNumber(fys.home, 0),
                vault: _nonNegNumber(fys.vault, 0),
                artistsX: _nonNegNumber(fys.artistsX, 0)
            },
            queueScrollManual: !!src.queueScrollManual,
            queueManualTrackKey: typeof src.queueManualTrackKey === "string" ? src.queueManualTrackKey : ""
        };
    }

    function _routeUrlFor(tab, ws) {
        const t = _validTab(tab);
        const w = ws || _defaultWorkspace();
        const st = Array.isArray(w.stack) ? w.stack : [];
        if (st.length > 0) {
            const top = st[st.length - 1];
            if (top.type === "artist") {
                const isSc = top.provider === "soundcloud";
                let suffix = "";
                if (isSc && top.subTab === 1)
                    suffix = "/" + (top.scFeedKind === "likes" ? "likes" : "reposts");
                else if (top.subTab === (isSc ? 2 : 1))
                    suffix = "/releases";
                else if (top.subTab === (isSc ? 3 : 2))
                    suffix = "/related";
                return "/artist/" + top.key + suffix;
            }
            if (top.type === "release")
                return "/release/" + top.key;
            if (top.type === "playlist")
                return "/playlist/" + top.key;
        }
        const q = (w.searchText || "").trim();
        if (q.length > 0) {
            const sc = _validScope(w.searchScope);
            return "/search?q=" + encodeURIComponent(q) + (sc !== "all" ? ("&scope=" + encodeURIComponent(sc)) : "");
        }
        if (t === "foryou") {
            const fk = forYouModeKey(w.forYouSubTab ?? 0, !!w.forYouDiscover);
            return fk === "mix" ? "/foryou" : ("/foryou/" + fk);
        }
        if (t === "library")
            return "/library";
        return "/queue";
    }

    function _routeKeyFor(tab, ws) {
        const t = _validTab(tab);
        return t + "::" + _routeUrlFor(t, ws);
    }

    function _buildHistoryEntry(tab, ws, keepId) {
        const t = _validTab(tab);
        const w = _normalizeWorkspace(ws);
        const st = w.stack;
        const top = st.length > 0 ? st[st.length - 1] : null;
        let selKey = w.selectedKey || "";
        let cur = w.cursor || 0;
        let scrollOff = w.scrollOffset || 0;
        if (top) {
            selKey = top.selectedKey || "";
            cur = top.cursor || 0;
            scrollOff = top.scrollOffset || 0;
        } else if ((w.searchText || "").trim().length === 0 && t === "foryou") {
            const fk = forYouModeKey(w.forYouSubTab, w.forYouDiscover);
            selKey = w.forYouSelectedKeys[fk] || "";
            cur = w.forYouCursors[fk] ?? 0;
            scrollOff = w.forYouScroll[fk] ?? 0;
        }
        return {
            entryId: (typeof keepId === "number" && keepId > 0) ? Math.floor(keepId) : (root._nextEntryId++),
            tab: t,
            routeKey: _routeKeyFor(t, w),
            stack: _cloneStack(st),
            searchText: w.searchText,
            searchScope: w.searchScope,
            selectedKey: selKey,
            cursor: _nonNegInt(cur, 0),
            scrollOffset: _nonNegNumber(scrollOff, 0),
            searchZone: w.searchZone,
            artistStripCursor: w.artistStripCursor,
            scrollGridOffset: w.scrollGridOffset,
            rootSnapshot: Object.assign({}, w.rootSnapshot),
            forYouSubTab: w.forYouSubTab,
            forYouDiscover: w.forYouDiscover,
            forYouZone: w.forYouZone,
            forYouArtistCursor: w.forYouArtistCursor,
            forYouCursors: Object.assign({}, w.forYouCursors),
            forYouSelectedKeys: Object.assign({}, w.forYouSelectedKeys),
            forYouScroll: Object.assign({}, w.forYouScroll),
            queueScrollManual: w.queueScrollManual,
            queueManualTrackKey: w.queueManualTrackKey
        };
    }

    function _normalizeHistoryEntry(raw) {
        if (!raw || typeof raw !== "object")
            return null;
        const t = _validTab(raw.tab);
        const st = _cloneStack(raw.stack);
        const wsLike = _normalizeWorkspace({
            stack: st,
            searchText: typeof raw.searchText === "string" ? raw.searchText : "",
            searchScope: _validScope(raw.searchScope),
            searchZone: raw.searchZone === "artists" ? "artists" : "tracks",
            artistStripCursor: _nonNegInt(raw.artistStripCursor, 0),
            cursor: _nonNegInt(raw.cursor, 0),
            selectedKey: typeof raw.selectedKey === "string" ? raw.selectedKey : "",
            scrollOffset: _nonNegNumber(raw.scrollOffset, 0),
            scrollGridOffset: _nonNegNumber(raw.scrollGridOffset, 0),
            rootSnapshot: raw.rootSnapshot,
            forYouSubTab: raw.forYouSubTab,
            forYouDiscover: raw.forYouDiscover,
            forYouZone: raw.forYouZone,
            forYouArtistCursor: raw.forYouArtistCursor,
            forYouCursors: raw.forYouCursors,
            forYouSelectedKeys: raw.forYouSelectedKeys,
            forYouScroll: raw.forYouScroll,
            queueScrollManual: raw.queueScrollManual,
            queueManualTrackKey: raw.queueManualTrackKey
        });
        if (st.length > 0) {
            const top = Object.assign({}, st[st.length - 1]);
            if (typeof raw.selectedKey === "string" && raw.selectedKey.length > 0 && !top.selectedKey)
                top.selectedKey = raw.selectedKey;
            if (typeof raw.cursor === "number" && raw.cursor >= 0)
                top.cursor = Math.floor(raw.cursor);
            if (typeof raw.scrollOffset === "number" && raw.scrollOffset >= 0)
                top.scrollOffset = raw.scrollOffset;
            wsLike.stack[st.length - 1] = top;
        }
        const eid = _nonNegInt(raw.entryId, 0);
        if (eid >= root._nextEntryId)
            root._nextEntryId = eid + 1;
        return _buildHistoryEntry(t, wsLike, eid > 0 ? eid : undefined);
    }

    // --- Identity-Based Viewport Selection Restoration ---
    function resolveSelectionIndex(items, selectedKey, fallbackIndex, keyFn) {
        const fb = _nonNegInt(fallbackIndex, 0);
        if (!items || !items.length)
            return fb;
        if (typeof selectedKey === "string" && selectedKey.length > 0) {
            for (let i = 0; i < items.length; ++i) {
                const k = typeof keyFn === "function" ? keyFn(items[i], i) : _keyOf(items[i]);
                if (k === selectedKey)
                    return i;
            }
        }
        return Math.max(0, Math.min(items.length - 1, fb));
    }

    function hasActiveDrillOrSearch(tabName) {
        const t = tabName ? _validTab(tabName) : root.activeTab;
        const ws = (root.workspaces && root.workspaces[t]) ? root.workspaces[t] : null;
        if (!ws) return false;
        const hasStack = Array.isArray(ws.stack) && ws.stack.length > 0;
        const hasSearch = typeof ws.searchText === "string" && ws.searchText.trim().length > 0;
        return hasStack || hasSearch;
    }

    // --- Workspace & History Mutations ---
    function replaceCurrentVisit() {
        const curWs = root.currentWorkspace;
        const nextHist = Array.isArray(root.history) ? root.history.slice() : [];
        if (root.historyIndex >= 0 && root.historyIndex < nextHist.length) {
            const keepId = nextHist[root.historyIndex]?.entryId;
            nextHist[root.historyIndex] = _buildHistoryEntry(root.activeTab, curWs, keepId);
            root.history = nextHist;
        } else {
            root.history = [_buildHistoryEntry(root.activeTab, curWs)];
            root.historyIndex = 0;
        }
    }

    function recordVisit(reason) {
        const curWs = root.currentWorkspace;
        const entry = _buildHistoryEntry(root.activeTab, curWs);
        const curHist = Array.isArray(root.history) ? root.history : [];
        if (root.historyIndex >= 0 && root.historyIndex < curHist.length) {
            const cur = curHist[root.historyIndex];
            if (cur && cur.routeKey === entry.routeKey) {
                const updated = curHist.slice();
                entry.entryId = cur.entryId;
                updated[root.historyIndex] = entry;
                root.history = updated;
                return;
            }
        }
        let next = root.historyIndex >= 0 ? curHist.slice(0, root.historyIndex + 1) : [];
        next.push(entry);
        if (next.length > root.maxHistoryEntries)
            next = next.slice(next.length - root.maxHistoryEntries);
        root.history = next;
        root.historyIndex = next.length - 1;
    }

    function updateWorkspace(tabName, patch, opts) {
        if (!root.ready)
            return false;
        const t = tabName ? _validTab(tabName) : root.activeTab;
        const prevWs = (root.workspaces && root.workspaces[t]) ? root.workspaces[t] : _defaultWorkspace();
        const merged = _normalizeWorkspace(Object.assign({}, prevWs, patch || ({})));
        const nextWorkspaces = {
            foryou: t === "foryou" ? merged : _normalizeWorkspace(root.workspaces?.foryou),
            queue: t === "queue" ? merged : _normalizeWorkspace(root.workspaces?.queue),
            library: t === "library" ? merged : _normalizeWorkspace(root.workspaces?.library)
        };
        root.workspaces = nextWorkspaces;

        const o = opts || ({});
        if (o.recordReason)
            recordVisit(String(o.recordReason));
        else if (o.replaceHistory)
            replaceCurrentVisit();

        root.sessionRevision++;
        if (o.flush)
            root.flush();
        else
            root.scheduleSave();

        if (o.emitRoute)
            root.routeChanged(String(o.emitRoute));
        return true;
    }

    function switchTab(targetTab) {
        const nextTab = _validTab(targetTab);
        if (nextTab === root.activeTab)
            return false;
        if (root.ready && root.historyIndex >= 0)
            replaceCurrentVisit();
        root.activeTab = nextTab;
        recordVisit("switchTab");
        root.sessionRevision++;
        if (root.ready)
            root.scheduleSave();
        root.routeChanged("switchTab");
        return true;
    }

    function jumpToPlaying(playingTrackKey, playingIndex) {
        if (root.ready && root.historyIndex >= 0)
            replaceCurrentVisit();
        const qWs = _normalizeWorkspace(root.workspaces?.queue);
        qWs.stack = [];
        qWs.searchText = "";
        qWs.searchScope = "all";
        qWs.queueScrollManual = false;
        qWs.queueManualTrackKey = typeof playingTrackKey === "string" ? playingTrackKey : "";
        qWs.selectedKey = typeof playingTrackKey === "string" ? playingTrackKey : "";
        if (typeof playingIndex === "number" && playingIndex >= 0)
            qWs.cursor = Math.floor(playingIndex);

        root.workspaces = {
            foryou: _normalizeWorkspace(root.workspaces?.foryou),
            queue: qWs,
            library: _normalizeWorkspace(root.workspaces?.library)
        };
        root.activeTab = "queue";
        recordVisit("jumpToPlaying");
        root.sessionRevision++;
        if (root.ready)
            root.scheduleSave();
        root.routeChanged("jumpToPlaying");
        return true;
    }

    function _applyHistoryEntry(entry, reason) {
        if (!entry)
            return false;
        const t = _validTab(entry.tab);
        const curTabWs = _normalizeWorkspace(root.workspaces?.[t]);
        const restoredStack = _cloneStack(entry.stack);
        if (restoredStack.length > 0) {
            const top = Object.assign({}, restoredStack[restoredStack.length - 1]);
            top.cursor = _nonNegInt(entry.cursor, top.cursor);
            top.selectedKey = typeof entry.selectedKey === "string" ? entry.selectedKey : top.selectedKey;
            top.scrollOffset = _nonNegNumber(entry.scrollOffset, top.scrollOffset);
            restoredStack[restoredStack.length - 1] = top;
        }
        const restoredWs = _normalizeWorkspace({
            stack: restoredStack,
            searchText: entry.searchText,
            searchScope: entry.searchScope,
            searchZone: entry.searchZone,
            artistStripCursor: entry.artistStripCursor,
            cursor: restoredStack.length === 0 ? entry.cursor : curTabWs.cursor,
            selectedKey: restoredStack.length === 0 ? entry.selectedKey : curTabWs.selectedKey,
            scrollOffset: restoredStack.length === 0 ? entry.scrollOffset : curTabWs.scrollOffset,
            scrollGridOffset: entry.scrollGridOffset,
            rootSnapshot: entry.rootSnapshot || curTabWs.rootSnapshot,
            forYouSubTab: entry.forYouSubTab,
            forYouDiscover: entry.forYouDiscover,
            forYouZone: entry.forYouZone,
            forYouArtistCursor: entry.forYouArtistCursor,
            forYouCursors: entry.forYouCursors || curTabWs.forYouCursors,
            forYouSelectedKeys: entry.forYouSelectedKeys || curTabWs.forYouSelectedKeys,
            forYouScroll: entry.forYouScroll || curTabWs.forYouScroll,
            queueScrollManual: entry.queueScrollManual,
            queueManualTrackKey: entry.queueManualTrackKey
        });
        if (restoredStack.length === 0 && t === "foryou" && (entry.searchText || "").trim().length === 0) {
            const fk = forYouModeKey(restoredWs.forYouSubTab, restoredWs.forYouDiscover);
            restoredWs.forYouCursors[fk] = _nonNegInt(entry.cursor, restoredWs.forYouCursors[fk]);
            restoredWs.forYouSelectedKeys[fk] = typeof entry.selectedKey === "string" ? entry.selectedKey : restoredWs.forYouSelectedKeys[fk];
            restoredWs.forYouScroll[fk] = _nonNegNumber(entry.scrollOffset, restoredWs.forYouScroll[fk]);
        }

        root.workspaces = {
            foryou: t === "foryou" ? restoredWs : _normalizeWorkspace(root.workspaces?.foryou),
            queue: t === "queue" ? restoredWs : _normalizeWorkspace(root.workspaces?.queue),
            library: t === "library" ? restoredWs : _normalizeWorkspace(root.workspaces?.library)
        };
        root.activeTab = t;
        root.sessionRevision++;
        if (root.ready)
            root.scheduleSave();
        root.routeChanged(reason);
        return true;
    }

    function goBack() {
        if (!root.canGoBack)
            return false;
        replaceCurrentVisit();
        root.historyIndex = root.historyIndex - 1;
        return _applyHistoryEntry(root.history[root.historyIndex], "historyBack");
    }

    function goForward() {
        if (!root.canGoForward)
            return false;
        replaceCurrentVisit();
        root.historyIndex = root.historyIndex + 1;
        return _applyHistoryEntry(root.history[root.historyIndex], "historyForward");
    }

    function pushArtistExternal(provider, artistId, name) {
        if (!root.ready || !provider || !artistId)
            return false;
        const key = String(provider) + ":" + String(artistId);
        const ws = _normalizeWorkspace(root.currentWorkspace);
        const st = ws.stack.slice();
        const top = st.length > 0 ? st[st.length - 1] : null;
        if (top && top.type === "artist" && top.key === key)
            return false;
        if (root.historyIndex >= 0)
            replaceCurrentVisit();
        st.push({
            type: "artist",
            key: key,
            provider: String(provider),
            artistId: String(artistId),
            title: String(name || "Artist"),
            meta: null,
            artistName: "",
            subTab: 0,
            cursor: 0,
            selectedKey: "",
            scrollOffset: 0,
            scFeedKind: "reposts",
            releaseKindFilter: "all",
            subTabState: ({})
        });
        ws.stack = st;
        return updateWorkspace(root.activeTab, ws, {
            recordReason: "push",
            flush: true,
            emitRoute: "external"
        });
    }

    // --- Serialization & v1 -> v2 Migration ---
    function _migrateV1(parsed) {
        const src = (parsed && typeof parsed === "object") ? parsed : ({});
        const tab = _validTab(src.rootTab);
        const rc = (src.rootCursors && typeof src.rootCursors === "object") ? src.rootCursors : ({});
        const sm = (src.scrollMemory && typeof src.scrollMemory === "object") ? src.scrollMemory : ({});
        const snap = (src.rootSnapshot && typeof src.rootSnapshot === "object") ? src.rootSnapshot : ({});
        const fyc = (src.forYouCursors && typeof src.forYouCursors === "object") ? src.forYouCursors : ({});
        const fys = (src.forYouScroll && typeof src.forYouScroll === "object") ? src.forYouScroll : ({});

        const fySub = Math.max(0, Math.min(2, _nonNegInt(src.forYouSubTab, 0)));
        const fyDisc = !!src.forYouDiscover;
        const fk = forYouModeKey(fySub, fyDisc);

        const wsMap = {
            foryou: _normalizeWorkspace({
                cursor: _nonNegInt(fyc[fk], 0),
                scrollOffset: _nonNegNumber(fys[fk], 0),
                forYouSubTab: fySub,
                forYouDiscover: fyDisc,
                forYouZone: src.forYouZone,
                forYouArtistCursor: src.forYouArtistCursor,
                forYouCursors: fyc,
                forYouScroll: fys
            }),
            queue: _normalizeWorkspace({
                cursor: _nonNegInt(rc.queue, 0),
                scrollOffset: _nonNegNumber(sm.queue, 0),
                queueScrollManual: !!src.queueScrollManual,
                queueManualTrackKey: typeof src.queueManualTrackKey === "string" ? src.queueManualTrackKey : ""
            }),
            library: _normalizeWorkspace({
                cursor: _nonNegInt(rc.library, 0),
                scrollOffset: _nonNegNumber(sm.library, 0)
            })
        };

        const activeWs = wsMap[tab];
        const searchText = typeof src.searchText === "string" ? src.searchText : "";
        activeWs.stack = _cloneStack(src.viewStack);
        activeWs.searchText = searchText;
        activeWs.searchScope = _validScope(src.searchScope);
        activeWs.searchZone = src.searchZone === "artists" ? "artists" : "tracks";
        activeWs.artistStripCursor = _nonNegInt(src.artistStripCursor, 0);
        activeWs.scrollGridOffset = _nonNegNumber(sm.searchGrid, 0);
        if (searchText.trim().length > 0 && activeWs.stack.length === 0) {
            activeWs.cursor = _nonNegInt(rc.search, activeWs.cursor);
            activeWs.scrollOffset = _nonNegNumber(sm.search, activeWs.scrollOffset);
        }
        activeWs.rootSnapshot = {
            cursor: _nonNegInt(snap.cursor, activeWs.cursor),
            selectedKey: "",
            artistCursor: _nonNegInt(snap.artistCursor, activeWs.artistStripCursor),
            searchZone: snap.searchZone === "artists" ? "artists" : activeWs.searchZone,
            scroll: _nonNegNumber(snap.scroll, activeWs.scrollOffset),
            gridScroll: _nonNegNumber(sm.searchGrid, 0),
            fromSearch: typeof snap.fromSearch === "boolean" ? snap.fromSearch : (searchText.trim().length > 0)
        };

        wsMap[tab] = _normalizeWorkspace(activeWs);
        root.activeTab = tab;
        root.workspaces = wsMap;
        root.history = [_buildHistoryEntry(tab, wsMap[tab])];
        root.historyIndex = 0;
    }

    function _loadV2(parsed) {
        const tab = _validTab(parsed.activeTab || parsed.rootTab);
        const rawWs = parsed.workspaces || ({});
        const wsMap = {
            foryou: _normalizeWorkspace(rawWs.foryou),
            queue: _normalizeWorkspace(rawWs.queue),
            library: _normalizeWorkspace(rawWs.library)
        };
        const hist = [];
        if (Array.isArray(parsed.history)) {
            const start = Math.max(0, parsed.history.length - root.maxHistoryEntries);
            for (let i = start; i < parsed.history.length; ++i) {
                const norm = _normalizeHistoryEntry(parsed.history[i]);
                if (norm)
                    hist.push(norm);
            }
        }
        root.activeTab = tab;
        root.workspaces = wsMap;
        if (hist.length > 0) {
            root.history = hist;
            const rawIdx = typeof parsed.historyIndex === "number" ? Math.floor(parsed.historyIndex) : (hist.length - 1);
            root.historyIndex = Math.max(0, Math.min(hist.length - 1, rawIdx));
        } else {
            root.history = [_buildHistoryEntry(tab, wsMap[tab])];
            root.historyIndex = 0;
        }
    }

    function _buildPersistPayload() {
        const tab = _validTab(root.activeTab);
        const wsFy = _normalizeWorkspace(root.workspaces?.foryou);
        const wsQ = _normalizeWorkspace(root.workspaces?.queue);
        const wsLib = _normalizeWorkspace(root.workspaces?.library);
        const cur = tab === "foryou" ? wsFy : (tab === "library" ? wsLib : wsQ);
        const isSearching = cur.searchText.trim().length > 0 && cur.stack.length === 0;

        // Compatibility-safe v2 JSON: includes canonical v2 workspaces + history
        // alongside top-level v1 compatibility mirrors.
        return {
            v: 2,
            activeTab: tab,
            workspaces: {
                foryou: wsFy,
                queue: wsQ,
                library: wsLib
            },
            history: Array.isArray(root.history) ? root.history.slice(-root.maxHistoryEntries) : [],
            historyIndex: root.historyIndex,
            // v1 compatibility mirror fields
            rootTab: tab,
            searchText: cur.searchText,
            searchScope: cur.searchScope,
            searchZone: cur.searchZone,
            artistStripCursor: cur.artistStripCursor,
            rootCursors: {
                queue: wsQ.cursor,
                library: wsLib.cursor,
                search: isSearching ? cur.cursor : 0
            },
            scrollMemory: {
                queue: wsQ.scrollOffset,
                library: wsLib.scrollOffset,
                search: isSearching ? cur.scrollOffset : 0,
                searchGrid: cur.scrollGridOffset
            },
            rootSnapshot: {
                cursor: cur.rootSnapshot.cursor,
                artistCursor: cur.rootSnapshot.artistCursor,
                searchZone: cur.rootSnapshot.searchZone,
                scroll: cur.rootSnapshot.scroll,
                fromSearch: cur.rootSnapshot.fromSearch
            },
            queueScrollManual: wsQ.queueScrollManual,
            queueManualTrackKey: wsQ.queueManualTrackKey,
            forYouSubTab: wsFy.forYouSubTab,
            forYouDiscover: wsFy.forYouDiscover,
            forYouZone: wsFy.forYouZone,
            forYouArtistCursor: wsFy.forYouArtistCursor,
            forYouCursors: wsFy.forYouCursors,
            forYouScroll: wsFy.forYouScroll,
            viewStack: cur.stack
        };
    }

    function _serializeSession() {
        try {
            return JSON.stringify(_buildPersistPayload());
        } catch (e) {
            root.lastSaveError = "serialize: " + String(e);
            return "";
        }
    }

    function scheduleSave() {
        if (!root.ready)
            return;
        root._dirty = true;
        saveDebounce.restart();
    }

    function flush() {
        saveDebounce.stop();
        if (!root.ready)
            return;
        const serialized = _serializeSession();
        if (!serialized)
            return;
        if (serialized === root._lastWrittenJson && root.lastSaveError.length === 0) {
            root._dirty = false;
            return;
        }
        if (root._writing) {
            root._dirty = true;
            root._flushRequested = true;
            return;
        }
        root._flushRequested = false;
        root._writing = true;
        root._pendingWriteJson = serialized;
        sessionAdapter.sessionJson = serialized;
        sessionFile.writeAdapter();
    }

    function _ensureInitialHistory() {
        if (!Array.isArray(root.history) || root.history.length === 0) {
            root.history = [_buildHistoryEntry(root.activeTab, root.currentWorkspace)];
            root.historyIndex = 0;
        }
    }

    Timer {
        id: saveDebounce
        interval: 400
        repeat: false
        onTriggered: root.flush()
    }

    FileView {
        id: sessionFile
        path: Quickshell.statePath("tmus-session.json")
        blockLoading: true

        onLoaded: {
            if (root.ready)
                return;
            const rawStr = sessionAdapter.sessionJson || "";
            if (!root._dirty && rawStr.length > 0) {
                try {
                    const parsed = JSON.parse(rawStr);
                    if (parsed && typeof parsed === "object") {
                        if (parsed.v === 2 && parsed.workspaces && typeof parsed.workspaces === "object") {
                            root._loadV2(parsed);
                            root._lastWrittenJson = rawStr;
                        } else {
                            root._migrateV1(parsed);
                            // Keep _lastWrittenJson as rawStr so startup does not needlessly rewrite
                            // until the next real mutation upgrades disk state to v2.
                            root._lastWrittenJson = rawStr;
                        }
                    }
                } catch (e) {
                    root.lastSaveError = "parse: " + String(e);
                }
            }
            root._ensureInitialHistory();
            root.ready = true;
            root.sessionRevision++;
            root.hydrated();
            root.routeChanged("hydrate");
            if (root._dirty)
                Qt.callLater(root.flush);
        }

        onLoadFailed: err => {
            if (root.ready)
                return;
            root._ensureInitialHistory();
            root.ready = true;
            root.sessionRevision++;
            if (err === FileViewError.FileNotFound) {
                root._dirty = true;
                root.hydrated();
                root.routeChanged("hydrate");
                Qt.callLater(root.flush);
            } else {
                root.lastSaveError = "load: " + FileViewError.toString(err);
                root.hydrated();
                root.routeChanged("hydrate");
                if (root._dirty)
                    Qt.callLater(root.flush);
            }
        }

        onSaved: {
            root._writing = false;
            root.lastSaveError = "";
            if (root._pendingWriteJson.length > 0) {
                root._lastWrittenJson = root._pendingWriteJson;
                root._pendingWriteJson = "";
            }
            const latest = root._serializeSession();
            if (latest && latest !== root._lastWrittenJson) {
                root._dirty = true;
                if (root._flushRequested) {
                    root._flushRequested = false;
                    Qt.callLater(root.flush);
                } else {
                    saveDebounce.restart();
                }
            } else {
                root._dirty = false;
                root._flushRequested = false;
            }
        }

        onSaveFailed: err => {
            root._writing = false;
            root._pendingWriteJson = "";
            root._flushRequested = false;
            root._dirty = true;
            root.lastSaveError = "save: " + FileViewError.toString(err);
            // Intentionally keep root._dirty = true and NEVER advance root._lastWrittenJson!
        }

        JsonAdapter {
            id: sessionAdapter
            property string sessionJson: ""
        }
    }
}
