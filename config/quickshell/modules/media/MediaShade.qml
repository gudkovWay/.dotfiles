import QtQuick
import QtQuick.Controls as QQC
import QtQuick.Effects
import Quickshell
import Quickshell.Io
import Quickshell.Services.Mpris
import qs.config
import qs.components
import qs.services

// Super+M: now playing on a drop shade. The blurred cover fills the shade,
// the visualizer runs along its bottom edge, the current lyric line sits under the title
Scope {
    id: root

    readonly property var players: Players.music
    readonly property MprisPlayer player: Players.current
    readonly property bool isTmus: Tmus.isTmusPlayer(player)
    readonly property bool canLikeTmus: isTmus && Tmus.trackId !== ""
    readonly property bool canLikeSpotify: SpotifyLike.known && player === SpotifyLike.player
    readonly property bool trackLiked: canLikeTmus
        ? Tmus.ratingOf(Tmus.trackId) === "liked"
        : (canLikeSpotify && SpotifyLike.liked)
    readonly property string loopMode: {
        if (isTmus)
            return typeof Tmus.normalizeLoopMode === "function" ? Tmus.normalizeLoopMode(Tmus.loopMode) : (Tmus.loopMode || "none");
        const ls = player?.loopState ?? MprisLoopState.None;
        return ls === MprisLoopState.Track ? "track" : (ls === MprisLoopState.Playlist ? "queue" : "none");
    }
    readonly property bool canLoop: isTmus || (player?.loopSupported ?? false)
    readonly property bool shuffleOn: isTmus ? !!Tmus.shuffle : !!(player?.shuffle ?? false)
    readonly property bool canShuffle: isTmus || (player?.shuffleSupported ?? false)

    function setLoopMode(mode) {
        if (!canLoop)
            return;
        const norm = typeof Tmus.normalizeLoopMode === "function"
            ? Tmus.normalizeLoopMode(mode)
            : (String(mode || "none").toLowerCase());
        if (isTmus) {
            if (typeof Tmus.setLoopMode === "function")
                Tmus.setLoopMode(norm);
            else if (typeof Tmus.cycleLoop === "function")
                Tmus.cycleLoop();
        } else if (player && player.loopSupported) {
            player.loopState = norm === "track" ? MprisLoopState.Track
                : (norm === "queue" ? MprisLoopState.Playlist : MprisLoopState.None);
        }
    }

    function cycleLoop() {
        if (!canLoop)
            return;
        const cur = root.loopMode;
        const next = cur === "none" ? "queue" : (cur === "queue" ? "track" : "none");
        root.setLoopMode(next);
    }

    function toggleShuffle() {
        if (!canShuffle)
            return;
        if (isTmus) {
            if (typeof Tmus.toggleShuffle === "function")
                Tmus.toggleShuffle();
        } else if (player && player.shuffleSupported) {
            player.shuffle = !player.shuffle;
        }
    }
    readonly property bool hasTrack: !!player && !!player.trackTitle
    readonly property real length: player?.length ?? 0
    readonly property bool seekable: (player?.canSeek ?? false) && (player?.positionSupported ?? false) && length > 0
    readonly property string art: Art.local(player?.trackArtUrl ?? "")
    readonly property string lyric: Lyrics.player === player ? (Lyrics.lines[Lyrics.index]?.text ?? "") : ""
    readonly property bool canSetVolume: (player?.volumeSupported ?? false) && (player?.canControl ?? false)
    readonly property real volume: Math.max(0, Math.min(1, canSetVolume ? (player?.volume ?? 0) : 0))
    readonly property bool muted: volume === 0
    property real restoreVolume: 0.5

    function setVolume(value, dragging = false) {
        if (!canSetVolume)
            return;

        const next = Math.max(0, Math.min(1, value));
        const changed = Math.abs(next - volume) >= 0.005;
        const tick = dragging ? Math.round(next * 20) !== Math.round(volume * 20) : changed;
        if (next !== player.volume)
            player.volume = next;
        if (tick)
            Sfx.play("slide", 45);
    }

    function toggleMute() {
        if (!canSetVolume)
            return;

        if (muted) {
            player.volume = restoreVolume;
        } else {
            restoreVolume = volume;
            player.volume = 0;
        }
    }

    // Black and white along with a B&W, Invertible or bw-mode wallpaper
    property real gray: Accent.mono ? 1 : 0
    Behavior on gray { NumberAnimation { duration: 600; easing.type: Easing.InOutQuad } }

    property bool wantOpen: false
    property bool pendingOpen: false
    property string pendingAction: ""
    property bool dropVisible: false
    readonly property bool dropOpen: dropLoader.item?.open ?? false
    readonly property bool dropLanded: dropLoader.item?.landed ?? false

    property real musicResponse: dropOpen && dropLanded && hasTrack && (player?.isPlaying ?? false) ? 1 : 0
    Behavior on musicResponse { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
    readonly property real glowPulse: dropVisible && musicResponse > 0
        ? Math.min(1, Cava.bass * 0.85 + Cava.level * 0.25) * musicResponse
        : 0

    // MprisPlayer.position is computed on read, so it is sampled
    property real position: 0
    property real seekPreview: -1
    readonly property real displayedPosition: seekPreview >= 0 ? seekPreview * length : position

    // Список tmus (очередь/поиск/библиотека) заменяет плеер в центре шторки
    property bool queue: false

    function sync() {
        position = player?.position ?? 0;
    }

    function seekTo(frac) {
        if (!seekable)
            return;
        position = Math.max(0, Math.min(1, frac)) * length;
        player.position = position;
    }

    function fmt(s) {
        s = Math.max(0, Math.floor(s));
        const h = Math.floor(s / 3600), m = Math.floor(s % 3600 / 60), sec = String(s % 60).padStart(2, "0");
        return h ? h + ":" + String(m).padStart(2, "0") + ":" + sec : m + ":" + sec;
    }

    onPlayerChanged: {
        restoreVolume = 0.5;
        seekPreview = -1;
        sync();
    }

    function focusActiveSurface() {
        const d = dropLoader.item;
        if (!d || !d.open)
            return;
        if (root.queue) {
            if (d.tmusView && !d.tmusView.inSearchMode)
                d.tmusView.forceActiveFocus();
        } else {
            d.keysItem.forceActiveFocus();
        }
    }

    function openShade() {
        root.wantOpen = true;
        if (dropLoader.item) {
            root.pendingOpen = false;
            if (!dropLoader.item.open)
                dropLoader.item.show();
        } else {
            root.pendingOpen = true;
        }
    }

    function runPendingAction() {
        const act = root.pendingAction;
        const tv = dropLoader.item?.tmusView;
        if (!act || !tv)
            return;
        root.pendingAction = "";
        if (act === "search") {
            tv.openSearchMode();
        } else if (act === "artist") {
            tv.openCurrentTrackArtist();
        } else if (act.startsWith("tab:")) {
            const tabName = act.slice(4);
            if (tabName !== "queue")
                tv.switchRootTab(tabName);
        }
    }

    function openListTab(tabName) {
        if (tabName === "queue" && root.dropOpen && root.queue) {
            dropLoader.item?.hide();
            return;
        }
        const activeTab = dropLoader.item?.tmusView?.rootTab ?? TmusRouter.activeTab;
        if (tabName !== "queue" && root.dropOpen && root.queue && activeTab === tabName && !TmusRouter.hasActiveDrillOrSearch(tabName)) {
            dropLoader.item?.hide();
            return;
        }
        root.sync();
        if (tabName !== "queue") {
            if (root.pendingAction.startsWith("tab:"))
                root.pendingAction = "";
            if (dropLoader.item?.tmusView) {
                dropLoader.item.tmusView.switchRootTab(tabName);
            } else {
                TmusRouter.switchTab(tabName);
            }
        } else {
            if (root.pendingAction.startsWith("tab:"))
                root.pendingAction = "";
        }
        root.queue = true;
        if (!root.dropOpen)
            root.openShade();
        Qt.callLater(root.focusActiveSurface);
    }

    // Always opens (never toggles closed) into the remembered TmusRouter location
    function resumeShade(tabName) {
        root.sync();
        if (tabName && tabName.length > 0) {
            if (dropLoader.item?.tmusView)
                dropLoader.item.tmusView.switchRootTab(tabName);
            else
                TmusRouter.switchTab(tabName);
        }
        root.queue = true;
        if (!root.dropOpen)
            root.openShade();
        Qt.callLater(root.focusActiveSurface);
    }

    Connections {
        target: TmusRouter
        function onOpenShadeRequested(tabName) {
            root.resumeShade(tabName);
        }
    }

    function openSearchView() {
        root.sync();
        if (dropLoader.item?.tmusView) {
            root.pendingAction = "";
            root.queue = true;
            if (!root.dropOpen)
                root.openShade();
            Qt.callLater(() => dropLoader.item?.tmusView?.openSearchMode?.());
        } else {
            root.pendingAction = "search";
            root.queue = true;
            if (!root.dropOpen)
                root.openShade();
        }
    }

    function openCurrentArtistView() {
        if (!root.isTmus || (!Tmus.track && !Tmus.trackId))
            return;
        root.sync();
        if (dropLoader.item?.tmusView) {
            root.pendingAction = "";
            root.queue = true;
            if (!root.dropOpen)
                root.openShade();
            Qt.callLater(() => dropLoader.item?.tmusView?.openCurrentTrackArtist?.());
        } else {
            root.pendingAction = "artist";
            root.queue = true;
            if (!root.dropOpen)
                root.openShade();
        }
    }

    onQueueChanged: Qt.callLater(root.focusActiveSurface)

    IpcHandler {
        target: "mediashade"

        function toggle(): void {
            root.sync();
            if (root.dropOpen) {
                dropLoader.item?.hide();
            } else {
                // Unified Win+M entry: Cover + List Stage for tmus (or idle), solo cover fallback for non-tmus players
                root.queue = root.isTmus || !root.hasTrack;
                root.openShade();
            }
        }
        // Super+Alt+M: instant jump straight into Search (or close if already focused on Search)
        function search(): void {
            const tv = dropLoader.item?.tmusView;
            if (root.dropOpen && root.queue && tv && tv.inSearchMode) {
                dropLoader.item?.hide();
                return;
            }
            root.openSearchView();
        }
        // Legacy / explicit tab triggers
        function queue(): void {
            root.openListTab("queue");
        }
        function foryou(): void {
            root.openListTab("foryou");
        }
        function library(): void {
            root.openListTab("library");
        }
        // Переключение или прямой выбор режима повтора: cycle | none | off | queue | playlist | track | one
        function loop(mode: string): string {
            const m = String(mode || "cycle").trim().toLowerCase();
            if (!m || m === "cycle")
                root.cycleLoop();
            else
                root.setLoopMode(m);
            return root.loopMode;
        }
        // Диагностика без визуального осмотра
        function state(): string {
            const tv = dropLoader.item?.tmusView;
            const wsFy = TmusRouter.workspaces?.foryou;
            const wsQ = TmusRouter.workspaces?.queue;
            const liveScroll = tv
                ? (typeof tv.activeScrollOffset === "function" ? tv.activeScrollOffset() : (tv.scrollOffset ?? 0))
                : (TmusRouter.activeTopFrame ? (TmusRouter.activeTopFrame.scrollOffset ?? 0) : (TmusRouter.currentWorkspace?.scrollOffset ?? 0));
            return JSON.stringify({
                open: root.dropOpen, queue: root.queue, hasTrack: root.hasTrack,
                title: root.player?.trackTitle ?? "",
                tab: tv ? (tv.rootTab ?? TmusRouter.activeTab) : TmusRouter.activeTab,
                query: Tmus.query, savedSearchText: TmusRouter.activeSearchText,
                searchLoading: Tmus.searchLoading,
                shuffle: Tmus.shuffle, loopMode: Tmus.loopMode,
                recommendCount: Tmus.recommendFeed?.personal_mix?.length ?? 0,
                homeShelves: Tmus.homeShelves ? Tmus.homeShelves.length : 0,
                viewDepth: tv ? (tv.stackDepth ?? 0) : TmusRouter.activeStackDepth,
                sessionLoaded: !!TmusRouter.ready,
                routeUrl: TmusRouter.currentRouteUrl,
                routerReady: TmusRouter.ready,
                sessionRevision: TmusRouter.sessionRevision,
                historyIndex: TmusRouter.historyIndex,
                historyLen: TmusRouter.history.length,
                canGoBack: TmusRouter.canGoBack,
                canGoForward: TmusRouter.canGoForward,
                selectedKey: TmusRouter.activeSelectedKey,
                lastSaveError: TmusRouter.lastSaveError,
                tmusViewLoaded: !!tv,
                queueIndex: Tmus.queueIndex,
                queueRows: Tmus.queue.length, libraryRows: Tmus.library.length,
                tracks: Tmus.playlistTracks.length,
                scrollOffset: Math.round(liveScroll),
                queueScrollManual: tv?.queueScrollManual ?? (wsQ?.queueScrollManual ?? false),
                playingInView: tv?.playingInView ?? false,
                forYouSubTab: tv ? (tv.forYouSubTab ?? 0) : (wsFy?.forYouSubTab ?? 0),
                forYouDiscover: tv ? (tv.forYouDiscover ?? false) : (wsFy?.forYouDiscover ?? false),
                forYouScroll: tv ? (tv.forYouScrollMemory ?? ({})) : (wsFy?.forYouScroll ?? ({})),
                error: Tmus.lastError
            });
        }
    }

    Timer {
        interval: 250
        repeat: true
        running: root.dropOpen && (root.player?.isPlaying ?? false)
        onTriggered: root.sync()
    }

    Connections {
        target: root.player
        function onPositionChanged() { root.sync(); }
        function onPostTrackChanged() {
            root.seekPreview = -1;
            root.sync();
        }
    }

    property bool keepLoaded: false
    onWantOpenChanged: {
        if (wantOpen) {
            shadeCool.stop();
            keepLoaded = true;
        }
    }
    Timer {
        id: shadeCool
        interval: 10000
        onTriggered: if (!root.wantOpen && !root.dropVisible) root.keepLoaded = false
    }

    LazyLoader {
        id: dropLoader
        active: root.wantOpen || root.dropVisible || root.keepLoaded
        onItemChanged: {
            if (item && root.pendingOpen) {
                root.pendingOpen = false;
                if (!item.open)
                    item.show();
                Qt.callLater(() => {
                    root.runPendingAction();
                    root.focusActiveSurface();
                });
            } else if (item && root.pendingAction.length > 0) {
                Qt.callLater(root.runPendingAction);
            }
        }

        DropShade {
            id: drop

            readonly property var tmusView: tmusViewLoader.item
            readonly property alias keysItem: keys
            readonly property bool tmusOverlayOpen: !!(tmusView && tmusView.hasTransientOverlay)
            property bool tmusViewLoadedOnce: false

            // Cover + List Stage responsive geometry (Variant 2 — strictly when tmus is active player)
            readonly property real dropW: drop.width > 0 ? drop.width : (drop.screen?.width ?? 1920)
            readonly property real dropH: drop.height > 0 ? drop.height : (drop.screen?.height ?? 1080)
            readonly property bool reducedMotion: Theme.speed <= 0 || Settings.motion === "fade"
            readonly property bool splitMode: root.queue && root.hasTrack && root.isTmus && dropW >= 1120
            readonly property real leftColWidth: 320
            readonly property real stageWidth: Math.min(1200, Math.max(980, dropW - 96))
            readonly property real stageGap: Math.min(88, Math.max(44, Math.round(stageWidth - leftColWidth - 740)))
            readonly property real rightColWidth: Math.max(580, stageWidth - leftColWidth - stageGap)
            readonly property real stageLeft: Math.round((dropW - stageWidth) / 2)

            namespace: "mediashade"
            followMotion: true
            closeOnBackdropClick: false
            onBackdropClicked: {
                if (root.queue && drop.tmusView && typeof drop.tmusView.dismissTransientOverlay === "function" && drop.tmusView.dismissTransientOverlay())
                    return;
                drop.hide();
            }
            onOpenChanged: {
                Sfx.play(open ? "open" : "close");
                if (open) {
                    if (root.isTmus)
                        Tmus.refreshRatings();
                    Qt.callLater(root.focusActiveSurface);
                }
            }
            onVisibleChanged: {
                if (visible) {
                    shadeCool.stop();
                    root.keepLoaded = true;
                } else {
                    shadeCool.restart();
                    root.wantOpen = false;
                    root.queue = false;
                    root.pendingAction = "";
                }
                root.dropVisible = visible;
            }
            Component.onCompleted: {
                root.dropVisible = visible;
                if (root.queue)
                    drop.tmusViewLoadedOnce = true;
            }
            Component.onDestruction: {
                drop.tmusViewLoadedOnce = false;
                root.dropVisible = false;
            }

            Connections {
                target: root
                function onQueueChanged() {
                    if (root.queue)
                        drop.tmusViewLoadedOnce = true;
                }
            }

        // Blurred cover over the whole shade; bigger than it, so the blur doesn't darken the edges
        Item {
            anchors.fill: parent
            opacity: root.hasTrack ? 0.55 : 0
            visible: drop.visible && opacity > 0
            layer.enabled: root.gray > 0
            layer.effect: MultiEffect { saturation: -root.gray }
            Behavior on opacity { NumberAnimation { duration: 600 } }

            Cover {
                id: backdrop
                anchors.fill: parent
                anchors.margins: -120
                url: root.art
                size: 128
                visible: false
            }

            MultiEffect {
                anchors.fill: backdrop
                source: backdrop
                blurEnabled: true
                blur: 1
                blurMax: 64
                saturation: 0.2
            }

            Rectangle {
                anchors.fill: parent
                color: Qt.alpha(Theme.bg, root.queue ? 0.62 : 0.55)
                Behavior on color { ColorAnimation { duration: 280; easing.type: Easing.OutCubic } }
            }

            // Soft readability gradient for frameless Cover + List Stage (preserves vivid cover edges)
            Rectangle {
                anchors.fill: parent
                opacity: root.queue ? 1 : 0
                Behavior on opacity { NumberAnimation { duration: 280; easing.type: Easing.OutCubic } }
                gradient: Gradient {
                    GradientStop { position: 0.0; color: Qt.alpha("#07090e", 0.34) }
                    GradientStop { position: 0.48; color: Qt.alpha("#07090e", 0.14) }
                    GradientStop { position: 1.0; color: Qt.alpha("#07090e", 0.42) }
                }
            }
        }

        // Visualizer standing on the bottom edge
        Row {
            anchors.bottom: parent.bottom
            anchors.horizontalCenter: parent.horizontalCenter
            spacing: 6
            opacity: drop.landed && Cava.active ? 0.35 : 0
            Behavior on opacity { NumberAnimation { duration: 500 } }

            Repeater {
                // Only create bars while enabled and shown, so hidden bars do not animate
                model: Settings.mediaShadeVisualizer && drop.visible ? Cava.bars : 0

                Rectangle {
                    required property int index

                    anchors.bottom: parent.bottom
                    width: (drop.width - 6 * (Cava.bars - 1)) / Cava.bars
                    height: 4 + Math.min(1, Cava.values[index] ?? 0) * 140
                    topLeftRadius: 4
                    topRightRadius: 4
                    color: Theme.accent
                    Behavior on height { NumberAnimation { duration: 90 } }
                }
            }
        }

        Item {
            id: keys

            anchors.fill: parent
            z: root.queue ? 5 : 0
            focus: true

            // Key codes + physical XKB scancodes (evdev+8) so both EN and RU layouts work
            Keys.onPressed: event => {
                const p = root.player;
                const shift = !!(event.modifiers & Qt.ShiftModifier);
                const ctrl = !!(event.modifiers & Qt.ControlModifier);
                const alt = !!(event.modifiers & Qt.AltModifier);
                const meta = !!(event.modifiers & Qt.MetaModifier);
                const bare = !ctrl && !alt && !meta && !shift;
                const scan = event.nativeScanCode;
                const ch = (event.text || "").toLowerCase();
                if (root.canSetVolume && ctrl && !shift && !alt && !meta && (event.key === Qt.Key_Up || event.key === Qt.Key_Down)) {
                    const step = event.key === Qt.Key_Up ? 1 : -1;
                    volumeControl.reveal();
                    root.setVolume((Math.round(root.volume * 100) + step) / 100);
                } else if (event.key === Qt.Key_Escape) {
                    if (!event.isAutoRepeat) {
                        if (root.queue && drop.tmusView && typeof drop.tmusView.dismissTransientOverlay === "function" && drop.tmusView.dismissTransientOverlay()) {
                            event.accepted = true;
                            return;
                        }
                        drop.hide();
                    }
                } else if (root.queue) {
                    return;
                } else if (event.key === Qt.Key_Space && bare && p?.canTogglePlaying) {
                    if (!event.isAutoRepeat)
                        p.togglePlaying();
                } else if ((event.key === Qt.Key_Left || event.key === Qt.Key_Right) && shift && !ctrl && !alt && !meta && root.seekable) {
                    root.seekTo((root.position + (event.key === Qt.Key_Left ? -5 : 5)) / root.length);
                } else if (event.key === Qt.Key_Left && bare && p?.canGoPrevious) {
                    p.previous();
                } else if (event.key === Qt.Key_Right && bare && p?.canGoNext) {
                    p.next();
                } else if ((bare && (event.key === Qt.Key_Slash || scan === 61))
                        || (ctrl && !shift && !alt && !meta && (event.key === Qt.Key_F || scan === 41 || ch === "а"))) {
                    if (!event.isAutoRepeat)
                        root.openSearchView();
                } else if (bare && (event.key === Qt.Key_Q || scan === 24 || ch === "й" || event.key === Qt.Key_Tab)) {
                    if (!event.isAutoRepeat)
                        root.queue = true;
                } else if (bare && (event.key === Qt.Key_A || scan === 38 || ch === "ф") && root.isTmus && (Tmus.track || Tmus.trackId)) {
                    if (!event.isAutoRepeat)
                        root.openCurrentArtistView();
                } else if (bare && (event.key === Qt.Key_L || scan === 46 || ch === "д") && (root.canLikeTmus || root.canLikeSpotify)) {
                    if (!event.isAutoRepeat) {
                        if (root.canLikeTmus)
                            Tmus.toggleLike(Tmus.trackId);
                        else if (root.canLikeSpotify)
                            SpotifyLike.toggle();
                    }
                } else if (bare && (event.key === Qt.Key_Y || scan === 29 || ch === "н") && root.isTmus && (Tmus.track || Tmus.trackId)) {
                    if (!event.isAutoRepeat)
                        Tmus.copyShareLink(Tmus.track || Tmus.trackId, "track");
                } else if (bare && (event.key === Qt.Key_M || scan === 58 || ch === "ь") && root.canLoop) {
                    if (!event.isAutoRepeat)
                        root.cycleLoop();
                } else if (bare && (event.key === Qt.Key_S || scan === 39 || ch === "ы") && root.canShuffle) {
                    if (!event.isAutoRepeat)
                        root.toggleShuffle();
                } else {
                    return;
                }
                event.accepted = true;
            }
        }

        // Living Win+M cover & transport: centered in Now Playing, smoothly glides left in Cover + List Stage
        Column {
            id: main

            readonly property bool compactStage: drop.splitMode
            readonly property real coverDim: compactStage ? 296 : 340
            readonly property real barW: compactStage ? 296 : 560
            property real stageCenterX: compactStage ? (drop.stageLeft + drop.leftColWidth / 2) : (drop.dropW / 2)

            width: compactStage ? drop.leftColWidth : 760
            x: Math.round(stageCenterX - width / 2)
            y: Math.max(Theme.barHeight + 20, Math.round((drop.dropH + Theme.barHeight - (height + (compactStage && root.canSetVolume ? 48 : 0))) / 2))
            z: compactStage ? (drop.tmusOverlayOpen ? 2 : 6) : 1
            spacing: 0
            visible: root.hasTrack && opacity > 0
            enabled: (!root.queue || compactStage) && !drop.tmusOverlayOpen
            opacity: (!root.queue || compactStage) ? 1 : 0

            Behavior on stageCenterX {
                enabled: !drop.reducedMotion
                NumberAnimation { duration: 300; easing.type: Easing.OutCubic }
            }
            Behavior on opacity {
                enabled: !drop.reducedMotion
                NumberAnimation { duration: 260; easing.type: Easing.OutCubic }
            }

            // The cover drops in a beat after the shade lands
            Item {
                anchors.horizontalCenter: parent.horizontalCenter
                width: main.coverDim
                height: main.coverDim
                scale: drop.landed && drop.open ? 1 : 0.6
                opacity: drop.landed && drop.open ? 1 : 0
                Behavior on width { enabled: !drop.reducedMotion; NumberAnimation { duration: 280; easing.type: Easing.OutCubic } }
                Behavior on height { enabled: !drop.reducedMotion; NumberAnimation { duration: 280; easing.type: Easing.OutCubic } }
                Behavior on scale { enabled: !drop.reducedMotion; NumberAnimation { duration: 560; easing.type: Easing.OutBack; easing.overshoot: 1.8 } }
                Behavior on opacity { enabled: !drop.reducedMotion; NumberAnimation { duration: 300 } }

                RectangularShadow {
                    anchors.fill: parent
                    radius: main.compactStage ? 24 : 28
                    blur: 72 + 56 * root.glowPulse
                    spread: 4 + 20 * root.glowPulse
                    color: Theme.accent
                    opacity: 0.18 + 0.26 * root.glowPulse
                }

                Cover {
                    id: cover
                    anchors.fill: parent
                    url: root.art
                    size: 512
                    visible: false
                }

                Rectangle {
                    id: coverMask
                    anchors.fill: parent
                    radius: main.compactStage ? 24 : 28
                    visible: false
                    layer.enabled: true
                }

                MultiEffect {
                    anchors.fill: parent
                    source: cover
                    maskEnabled: true
                    maskSource: coverMask
                    maskThresholdMin: 0.5
                    maskSpreadAtMin: 1
                    // Grayed in its own pass, like the ring's cover
                    layer.enabled: root.gray > 0
                    layer.effect: MultiEffect { saturation: -root.gray }
                }

                Rectangle {
                    anchors.fill: parent
                    radius: main.compactStage ? 24 : 28
                    color: "transparent"
                    border.width: main.compactStage ? 1 : 0
                    border.color: Qt.alpha(Theme.text, 0.14)
                }

                // Scroll wheel over cover adjusts volume and reveals slider in Cover + List Stage
                WheelHandler {
                    enabled: main.compactStage && root.canSetVolume && !drop.tmusOverlayOpen
                    acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
                    onWheel: event => {
                        if (event.angleDelta.y === 0)
                            return;
                        volumeControl.reveal();
                        root.setVolume(root.volume + (event.angleDelta.y > 0 ? 0.05 : -0.05));
                        event.accepted = true;
                    }
                }
            }

            Item { width: 1; height: main.compactStage ? 24 : 36 }

            Pop {
                order: 1
                maxWidth: main.width
                Label {
                    anchors.horizontalCenter: parent.horizontalCenter
                    width: Math.min(implicitWidth, main.width)
                    horizontalAlignment: Text.AlignHCenter
                    text: root.player?.trackTitle ?? ""
                    font.pixelSize: main.compactStage ? 24 : 34
                    font.weight: Font.DemiBold
                    elide: Text.ElideRight
                    color: Theme.text
                }
            }

            Item { width: 1; height: 6 }

            Pop {
                order: 1
                maxWidth: main.width
                Row {
                    anchors.horizontalCenter: parent.horizontalCenter
                    spacing: 8

                    Rectangle {
                        id: shadeProvBadge
                        readonly property color badgeColor: Tmus.trackProvider === "ytmusic"
                            ? "#ff5252"
                            : Tmus.trackProvider === "soundcloud"
                                ? "#ff7a29"
                                : Theme.subtext

                        visible: !main.compactStage && root.isTmus && Tmus.trackProviderTag.length > 0
                        anchors.verticalCenter: parent.verticalCenter
                        width: shadeProvLabel.implicitWidth + 10
                        height: 20
                        radius: 6
                        color: Qt.alpha(badgeColor, 0.2)

                        Label {
                            id: shadeProvLabel
                            anchors.centerIn: parent
                            text: Tmus.trackProviderTag
                            font.pixelSize: 11
                            font.weight: Font.DemiBold
                            color: shadeProvBadge.badgeColor
                        }
                    }

                    Label {
                        id: shadeArtistLabel
                        readonly property bool clickable: root.isTmus && !!(Tmus.track || Tmus.trackId)
                        anchors.verticalCenter: parent.verticalCenter
                        width: Math.min(implicitWidth, shadeProvBadge.visible ? (main.width - 50) : main.width)
                        horizontalAlignment: Text.AlignHCenter
                        text: root.player?.trackArtist ?? ""
                        font.pixelSize: main.compactStage ? 15 : 18
                        font.underline: clickable && shadeArtistMouse.containsMouse
                        elide: Text.ElideRight
                        color: clickable && shadeArtistMouse.containsMouse ? Theme.text : Theme.subtext
                        Behavior on color { ColorAnimation { duration: Theme.anim } }

                        MouseArea {
                            id: shadeArtistMouse
                            anchors.fill: parent
                            enabled: shadeArtistLabel.clickable
                            hoverEnabled: true
                            cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                            onClicked: root.openCurrentArtistView()
                        }
                    }
                }
            }

            // Current lyric line, crossfading as it changes (adapted cleanly into Cover + List Stage)
            Item {
                anchors.horizontalCenter: parent.horizontalCenter
                width: main.width
                height: main.compactStage ? (root.lyric.length > 0 ? 34 : 18) : 52
                clip: true
                Behavior on height {
                    enabled: !drop.reducedMotion
                    NumberAnimation { duration: 220; easing.type: Easing.OutCubic }
                }

                Label {
                    id: lyricLabel
                    anchors.centerIn: parent
                    width: parent.width
                    horizontalAlignment: Text.AlignHCenter
                    elide: Text.ElideRight
                    font.pixelSize: main.compactStage ? 14 : 20
                    font.weight: main.compactStage ? Font.Medium : Font.Normal
                    color: Theme.accent
                    opacity: drop.landed && root.lyric.length > 0 ? (main.compactStage ? 0.92 : 1) : 0
                    text: root.lyric

                    Behavior on text {
                        enabled: !drop.reducedMotion
                        SequentialAnimation {
                            NumberAnimation { target: lyricLabel; property: "opacity"; to: 0; duration: 140 }
                            PropertyAction {}
                            NumberAnimation { target: lyricLabel; property: "opacity"; to: main.compactStage ? 0.92 : 1; duration: 220 }
                        }
                    }
                }
            }

            Pop {
                order: 2
                maxWidth: main.barW
                width: main.barW
                height: main.compactStage ? 34 : 40

                Item {
                    id: bar

                    width: parent.width
                    height: 16
                    readonly property real frac: root.length > 0 ? Math.min(1, root.displayedPosition / root.length) : 0

                    Rectangle {
                        anchors.verticalCenter: parent.verticalCenter
                        width: parent.width
                        height: seekArea.containsMouse || seekArea.pressed ? 8 : (main.compactStage ? 4 : 6)
                        radius: height / 2
                        color: Qt.alpha(Theme.text, 0.15)
                        Behavior on height { NumberAnimation { duration: Theme.anim } }

                        Rectangle {
                            width: Math.max(parent.height, parent.width * bar.frac)
                            height: parent.height
                            radius: height / 2
                            color: Theme.accent
                        }
                    }

                    Rectangle {
                        readonly property real d: 14

                        width: d
                        height: d
                        radius: d / 2
                        color: Theme.text
                        anchors.verticalCenter: parent.verticalCenter
                        x: Math.max(0, Math.min(bar.width - d, bar.width * bar.frac - d / 2))
                        opacity: seekArea.pressed || seekArea.containsMouse ? 1 : 0
                        scale: seekArea.pressed ? 1.15 : 1
                        Behavior on opacity { NumberAnimation { duration: 140; easing.type: Easing.OutCubic } }
                        Behavior on scale { NumberAnimation { duration: 140; easing.type: Easing.OutCubic } }
                    }

                    MouseArea {
                        id: seekArea

                        // Ticks like a slider, only when the spot really moves
                        property real lastTick: -1
                        function fractionAt(x) {
                            return Math.max(0, Math.min(1, (x + anchors.margins) / bar.width));
                        }
                        function preview(x) {
                            const v = fractionAt(x);
                            root.seekPreview = v;
                            if (Math.abs(v - lastTick) >= 0.02) {
                                lastTick = v;
                                Sfx.play("slide", 45);
                            }
                        }
                        anchors.fill: parent
                        anchors.margins: -6
                        hoverEnabled: true
                        enabled: drop.open && root.seekable
                        cursorShape: Qt.PointingHandCursor
                        onPressed: mouse => {
                            lastTick = -1;
                            preview(mouse.x);
                        }
                        onPositionChanged: mouse => {
                            if (pressed && root.seekPreview >= 0)
                                preview(mouse.x);
                        }
                        onReleased: mouse => {
                            if (root.seekPreview >= 0) {
                                root.seekTo(fractionAt(mouse.x));
                                root.seekPreview = -1;
                            }
                            if (root.queue)
                                Qt.callLater(root.focusActiveSurface);
                        }
                        onCanceled: root.seekPreview = -1
                        onEnabledChanged: if (!enabled) root.seekPreview = -1
                    }
                }

                Label {
                    anchors.left: parent.left
                    anchors.bottom: parent.bottom
                    text: root.fmt(root.displayedPosition)
                    font.pixelSize: 13
                    color: Theme.subtext
                }

                Label {
                    anchors.right: parent.right
                    anchors.bottom: parent.bottom
                    text: root.fmt(root.length)
                    font.pixelSize: 13
                    color: Theme.subtext
                }
            }

            Item { width: 1; height: main.compactStage ? 18 : 28 }

            Row {
                id: transport

                anchors.horizontalCenter: parent.horizontalCenter
                spacing: main.compactStage ? 14 : 22

                RoundButton {
                    order: 2
                    anchors.verticalCenter: parent.verticalCenter
                    diameter: main.compactStage ? 42 : 56
                    nerd: root.trackLiked ? "\u{f02d1}" : "\u{f02d5}"
                    iconSize: main.compactStage ? 18 : 24
                    on: root.trackLiked
                    enabled: root.canLikeTmus || root.canLikeSpotify
                    tooltip: root.trackLiked ? "Unlike (L)" : "Like (L)"
                    onClicked: {
                        if (root.canLikeTmus)
                            Tmus.toggleLike(Tmus.trackId);
                        else if (root.canLikeSpotify)
                            SpotifyLike.toggle();
                        if (root.queue) Qt.callLater(root.focusActiveSurface);
                    }
                }

                RoundButton {
                    order: 3
                    visible: !main.compactStage
                    anchors.verticalCenter: parent.verticalCenter
                    diameter: 56
                    icon: "shuffle"
                    iconSize: 24
                    on: root.shuffleOn
                    enabled: root.canShuffle
                    tooltip: root.shuffleOn ? "Shuffle: On (S)" : "Shuffle: Off (S)"
                    onClicked: root.toggleShuffle()
                }

                RoundButton {
                    order: 4
                    anchors.verticalCenter: parent.verticalCenter
                    diameter: main.compactStage ? 42 : 76
                    icon: "skip_previous"
                    iconSize: main.compactStage ? 22 : 36
                    enabled: root.player?.canGoPrevious ?? false
                    tooltip: "Previous (←)"
                    onClicked: {
                        root.player.previous();
                        if (root.queue) Qt.callLater(root.focusActiveSurface);
                    }
                }

                RoundButton {
                    order: 5
                    anchors.verticalCenter: parent.verticalCenter
                    diameter: main.compactStage ? 58 : 104
                    icon: (root.player?.isPlaying ?? false) ? "pause" : "play_arrow"
                    iconSize: main.compactStage ? 30 : 52
                    filled: true
                    enabled: root.player?.canTogglePlaying ?? false
                    tooltip: (root.player?.isPlaying ?? false) ? "Pause (Space)" : "Play (Space)"
                    onClicked: {
                        root.player.togglePlaying();
                        if (root.queue) Qt.callLater(root.focusActiveSurface);
                    }
                }

                RoundButton {
                    order: 6
                    anchors.verticalCenter: parent.verticalCenter
                    diameter: main.compactStage ? 42 : 76
                    icon: "skip_next"
                    iconSize: main.compactStage ? 22 : 36
                    enabled: root.player?.canGoNext ?? false
                    tooltip: "Next (→)"
                    onClicked: {
                        root.player.next();
                        if (root.queue) Qt.callLater(root.focusActiveSurface);
                    }
                }

                RoundButton {
                    order: 7
                    anchors.verticalCenter: parent.verticalCenter
                    diameter: main.compactStage ? 42 : 56
                    icon: root.loopMode === "track" ? "repeat_one" : "repeat"
                    iconSize: main.compactStage ? 19 : 24
                    on: root.loopMode !== "none"
                    badge: !main.compactStage ? (root.loopMode === "track" ? "Track" : (root.loopMode === "queue" ? "Playlist" : "")) : ""
                    enabled: root.canLoop
                    tooltip: root.loopMode === "track"
                        ? "Repeat: Track (M) · click for off"
                        : (root.loopMode === "queue"
                            ? "Repeat: Playlist (M) · click for track, right-click for off"
                            : "Repeat: Off (M) · click for playlist, right-click for track")
                    onClicked: {
                        root.cycleLoop();
                        if (root.queue) Qt.callLater(root.focusActiveSurface);
                    }
                    onRightClicked: {
                        root.setLoopMode(root.loopMode !== "none" ? "none" : "track");
                        if (root.queue) Qt.callLater(root.focusActiveSurface);
                    }
                }

                RoundButton {
                    order: 8
                    visible: !main.compactStage
                    anchors.verticalCenter: parent.verticalCenter
                    diameter: 56
                    icon: "queue_music"
                    iconSize: 24
                    on: root.queue
                    enabled: !!root.player
                    tooltip: "Queue & Browse (Q)"
                    onClicked: root.queue = !root.queue
                }
            }
        }

        Item {
            id: volumeControl

            readonly property bool active: drop.open && drop.landed && root.hasTrack && (!root.queue || drop.splitMode) && root.canSetVolume && !drop.tmusOverlayOpen
            readonly property int percent: Math.round(root.volume * 100)
            readonly property real trackWidth: drop.splitMode ? 220 : 280
            readonly property bool sliderReady: progress > 0.3
            property real progress: active && (pointer.containsMouse || pointer.pressed || hideSlider.running) ? 1 : 0
            property real level: pointer.pressed && pointer.dragging ? pointer.held : root.volume

            x: Math.round(main.stageCenterX - width / 2)
            // Directly below the left transport in Cover + List Stage; halfway to edge in solo fallback
            y: drop.splitMode
                ? Math.round(main.y + main.height + 16)
                : Math.round((main.y + transport.y + transport.height + parent.height - height) / 2)
            z: drop.splitMode ? (drop.tmusOverlayOpen ? 2 : 6) : 1
            width: trackWidth + 24
            height: drop.splitMode ? 40 : 56
            visible: opacity > 0
            opacity: active ? 1 : 0

            Behavior on opacity { enabled: !drop.reducedMotion; NumberAnimation { duration: 360; easing.type: Easing.OutCubic } }
            Behavior on progress { enabled: !drop.reducedMotion; NumberAnimation { duration: 300; easing.type: Easing.OutCubic } }
            Behavior on level {
                enabled: !pointer.pressed && volumeControl.progress > 0 && !drop.reducedMotion
                NumberAnimation { duration: 145; easing.type: Easing.OutCubic }
            }

            function reveal() {
                if (active)
                    hideSlider.restart();
            }

            onActiveChanged: if (!active) {
                hideSlider.stop();
                hidePercent.stop();
            }
            onPercentChanged: if (active) hidePercent.restart()
            Connections {
                target: root
                function onMutedChanged() {
                    if (volumeControl.active) hidePercent.restart();
                }
            }

            Timer { id: hideSlider; interval: 600 }
            Timer { id: hidePercent; interval: 1000 }

            Icon {
                anchors.centerIn: parent
                text: root.muted ? "volume_off" : root.volume < 0.34 ? "volume_mute" : root.volume < 0.67 ? "volume_down" : "volume_up"
                font.pixelSize: drop.splitMode ? 24 : 34
                fill: 1
                color: root.muted ? Theme.subtext : Theme.text
                opacity: (drop.splitMode ? 0.65 : 0.75) * (1 - volumeControl.progress)
            }

            // Include the side padding so the knob can overhang the track at either end.
            Item {
                anchors.centerIn: parent
                width: volumeControl.width * volumeControl.progress
                height: 32
                clip: true
                opacity: volumeControl.progress

                Item {
                    anchors.centerIn: parent
                    width: volumeControl.trackWidth
                    height: parent.height

                    Rectangle {
                        anchors.verticalCenter: parent.verticalCenter
                        width: parent.width
                        height: drop.splitMode ? 4 : 6
                        radius: height / 2
                        color: Qt.alpha(Theme.text, 0.18)
                    }

                    Rectangle {
                        anchors.verticalCenter: parent.verticalCenter
                        width: Math.max(height, parent.width * volumeControl.level)
                        height: drop.splitMode ? 4 : 6
                        radius: height / 2
                        color: root.muted ? Theme.subtext : Theme.accent
                    }

                    Rectangle {
                        anchors.verticalCenter: parent.verticalCenter
                        x: parent.width * volumeControl.level - width / 2
                        width: pointer.containsMouse || pointer.pressed ? (drop.splitMode ? 15 : 18) : (drop.splitMode ? 12 : 14)
                        height: width
                        radius: width / 2
                        color: root.muted ? Theme.subtext : Theme.accent
                        Behavior on width { enabled: !drop.reducedMotion; NumberAnimation { duration: 145; easing.type: Easing.OutCubic } }
                    }
                }
            }

            Label {
                anchors.horizontalCenter: parent.horizontalCenter
                y: (parent.height - height) / 2 - (drop.splitMode ? 24 : 34)
                text: root.muted ? "Muted" : volumeControl.percent + "%"
                font.pixelSize: drop.splitMode ? 13 : 17
                font.weight: Font.Medium
                color: Theme.text
                opacity: hidePercent.running ? 0.72 : 0
                Behavior on opacity {
                    enabled: !drop.reducedMotion
                    NumberAnimation { duration: hidePercent.running ? 120 : 380; easing.type: Easing.OutCubic }
                }
            }

            MouseArea {
                id: pointer

                property bool dragging: false
                property real held: 0

                anchors.centerIn: parent
                width: volumeControl.sliderReady ? parent.width : (drop.splitMode ? 42 : 56)
                height: volumeControl.sliderReady ? 36 : (drop.splitMode ? 40 : 56)
                enabled: volumeControl.active
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor

                function moveVolume(x) {
                    held = Math.max(0, Math.min(1, (x - 12) / volumeControl.trackWidth));
                    root.setVolume(held, true);
                }

                onContainsMouseChanged: {
                    if (!containsMouse)
                        volumeControl.reveal();
                    else if (!pressed)
                        Sfx.play("hover");
                }
                onPressed: mouse => {
                    dragging = volumeControl.sliderReady;
                    if (dragging)
                        moveVolume(mouse.x);
                    else
                        root.toggleMute();
                }
                onPositionChanged: mouse => {
                    if (pressed && dragging)
                        moveVolume(mouse.x);
                }
                onPressedChanged: if (!pressed) {
                    dragging = false;
                    volumeControl.reveal();
                    if (root.queue)
                        Qt.callLater(root.focusActiveSurface);
                }
                onWheel: wheel => {
                    if (wheel.angleDelta.y === 0)
                        return;
                    volumeControl.reveal();
                    root.setVolume(root.volume + (wheel.angleDelta.y > 0 ? 0.05 : -0.05));
                }
            }
        }

        Loader {
            id: tmusViewLoader
            parent: keys
            width: drop.splitMode ? drop.rightColWidth : Math.min(760, Math.max(540, drop.dropW - 80))
            x: drop.splitMode ? (drop.stageLeft + drop.leftColWidth + drop.stageGap) : Math.round((drop.dropW - width) / 2)
            y: Math.max(Theme.barHeight + 24, Math.round((drop.dropH + Theme.barHeight - height) / 2))
            active: root.queue || drop.tmusViewLoadedOnce
            enabled: root.queue && drop.open
            opacity: root.queue ? 1 : 0
            visible: active && (root.queue || opacity > 0)
            Behavior on opacity {
                enabled: !drop.reducedMotion
                NumberAnimation { duration: 260; easing.type: Easing.OutCubic }
            }
            Behavior on x {
                enabled: !drop.reducedMotion
                NumberAnimation { duration: 260; easing.type: Easing.OutCubic }
            }

            onLoaded: {
                Qt.callLater(() => {
                    root.runPendingAction();
                    root.focusActiveSurface();
                });
            }

            sourceComponent: Component {
                TmusView {
                    width: tmusViewLoader.width
                    maxHeight: Math.max(420, drop.dropH - Theme.barHeight - 64)
                    hideMiniPlayer: drop.splitMode
                    active: root.queue && drop.open
                    enabled: root.queue && drop.open
                    onCloseRequested: drop.hide()
                    onBack: {
                        if (!root.hasTrack || root.isTmus) {
                            drop.hide();
                        } else {
                            root.queue = false;
                            keys.forceActiveFocus();
                        }
                    }
                }
            }
        }

        Column {
            anchors.centerIn: parent
            anchors.verticalCenterOffset: Theme.barHeight / 2
            spacing: 16
            visible: !root.hasTrack && !root.queue
            opacity: drop.landed ? 1 : 0
            Behavior on opacity { NumberAnimation { duration: 300 } }

            Icon {
                anchors.horizontalCenter: parent.horizontalCenter
                text: "music_off"
                font.pixelSize: 96
                fill: 0
                weight: 300
                color: Theme.subtext
            }

            Label {
                anchors.horizontalCenter: parent.horizontalCenter
                text: "Nothing playing"
                font.pixelSize: 20
                color: Theme.subtext
            }

            Rectangle {
                anchors.horizontalCenter: parent.horizontalCenter
                width: emptyBrowseRow.implicitWidth + 28
                height: 38
                radius: 19
                color: Qt.alpha(Theme.accent, emptyBrowseMouse.containsMouse ? 0.24 : 0.14)
                border.width: 1
                border.color: Qt.alpha(Theme.accent, emptyBrowseMouse.containsMouse ? 0.5 : 0.28)
                Behavior on color { ColorAnimation { duration: Theme.anim } }

                Row {
                    id: emptyBrowseRow
                    anchors.centerIn: parent
                    spacing: 8

                    Icon {
                        anchors.verticalCenter: parent.verticalCenter
                        text: "search"
                        font.pixelSize: 18
                        color: Theme.accent
                    }

                    Label {
                        anchors.verticalCenter: parent.verticalCenter
                        text: "Search & Browse tmus"
                        font.pixelSize: 13
                        font.weight: Font.Medium
                        color: Theme.text
                    }
                }

                MouseArea {
                    id: emptyBrowseMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.openSearchView()
                }
            }
        }
        }
    }

    // Pops in after the shade lands, staggered by order
    component Pop: Item {
        property int order: 0
        property real maxWidth: 760

        anchors.horizontalCenter: parent?.horizontalCenter
        width: maxWidth
        height: childrenRect.height
        opacity: root.dropLanded && root.dropOpen ? 1 : 0
        transform: Translate {
            y: root.dropLanded && root.dropOpen ? 0 : 24
            Behavior on y {
                SequentialAnimation {
                    PauseAnimation { duration: root.dropOpen ? 60 + order * 50 : 0 }
                    NumberAnimation { duration: 480; easing.type: Easing.OutBack; easing.overshoot: 1.6 }
                }
            }
        }
        Behavior on opacity {
            SequentialAnimation {
                PauseAnimation { duration: root.dropOpen ? 60 + order * 50 : 0 }
                NumberAnimation { duration: 260 }
            }
        }
    }

    // Round transport button with the power menu's soft hover glow
    component RoundButton: Item {
        id: rb

        property int order: 0
        property int diameter: 76
        property string icon: ""
        property string nerd: ""
        property int iconSize: 36
        property bool filled: false
        property bool on: false
        property string badge: ""
        property string tooltip: ""
        signal clicked
        signal rightClicked

        width: diameter
        height: diameter
        opacity: !enabled ? 0.35 : drop.landed && drop.open ? 1 : 0
        scale: drop.landed && drop.open ? (area.pressed ? 0.92 : area.containsMouse ? 1.06 : 1) : 0.5
        Behavior on opacity { NumberAnimation { duration: 260 } }
        Behavior on scale { NumberAnimation { duration: 420 + rb.order * 40; easing.type: Easing.OutBack; easing.overshoot: 2 } }

        RectangularShadow {
            anchors.fill: parent
            radius: width / 2
            blur: 32
            spread: 2
            color: Theme.accent
            opacity: area.containsMouse && rb.enabled ? 0.45 : rb.filled ? 0.18 : (rb.on ? 0.16 : 0)
            Behavior on opacity { NumberAnimation { duration: 400; easing.type: Easing.OutCubic } }
        }

        Rectangle {
            anchors.fill: parent
            radius: width / 2
            color: rb.filled
                ? Theme.accent
                : rb.on
                    ? Qt.tint(Theme.surface, Qt.alpha(Theme.accent, area.containsMouse ? 0.24 : 0.14))
                    : area.containsMouse
                        ? Qt.tint(Theme.surface, Qt.alpha(Theme.accent, 0.16))
                        : Qt.alpha(Theme.surface, 0.8)
            border.width: !rb.filled && rb.on ? 1 : 0
            border.color: Qt.alpha(Theme.accent, 0.42)
            Behavior on color { ColorAnimation { duration: Theme.anim } }
        }

        Icon {
            anchors.centerIn: parent
            visible: rb.icon !== ""
            text: rb.icon
            font.pixelSize: rb.iconSize
            fill: 1
            weight: 500
            color: rb.filled ? Theme.bg : (rb.on ? Theme.accent : Theme.text)
            Behavior on color { ColorAnimation { duration: Theme.anim } }
        }

        NerdIcon {
            anchors.centerIn: parent
            visible: rb.nerd !== ""
            text: rb.nerd
            font.pixelSize: rb.iconSize
            color: rb.on ? Theme.accent : Theme.text
        }

        Rectangle {
            visible: rb.badge.length > 0
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.top: parent.bottom
            anchors.topMargin: 6
            height: 18
            width: rbBadgeLbl.implicitWidth + 10
            radius: 9
            color: Qt.alpha(Theme.accent, 0.18)
            border.width: 1
            border.color: Qt.alpha(Theme.accent, 0.42)

            Label {
                id: rbBadgeLbl
                anchors.centerIn: parent
                text: rb.badge
                font.pixelSize: 10
                font.weight: Font.DemiBold
                color: Theme.accent
            }
        }

        MouseArea {
            id: area
            onContainsMouseChanged: if (containsMouse) Sfx.play("hover")
            onReleased: if (containsMouse) Sfx.tap("click")
            anchors.fill: parent
            hoverEnabled: true
            enabled: rb.enabled
            acceptedButtons: Qt.LeftButton | Qt.RightButton
            cursorShape: Qt.PointingHandCursor
            onClicked: mouse => {
                if (mouse.button === Qt.RightButton)
                    rb.rightClicked();
                else
                    rb.clicked();
            }
        }

        QQC.ToolTip {
            id: rbTip
            visible: rb.tooltip.length > 0 && rb.enabled && area.containsMouse && !area.pressed
            delay: 450
            timeout: 3500
            text: rb.tooltip
            leftPadding: 8; rightPadding: 8; topPadding: 4; bottomPadding: 4
            contentItem: Label { text: rbTip.text; font.pixelSize: 11; font.weight: Font.Medium; color: Theme.text }
            background: Rectangle { radius: 6; color: Theme.bg; border.width: 1; border.color: Qt.alpha(Theme.text, 0.16) }
        }
    }

    // Two images taking turns, so a new cover fades in over the old one once it has loaded
    component Cover: Item {
        id: coverItem

        property string url
        property int size: 256
        property bool showA: true

        function load() {
            const back = showA ? picB : picA;
            if (back.source.toString() === url && back.status === Image.Ready)
                showA = !showA;
            else
                back.source = url;
        }

        onUrlChanged: load()
        Component.onCompleted: picA.source = url

        Pic {
            id: picA
            size: coverItem.size
            opacity: coverItem.showA ? 1 : 0
            onStatusChanged: if (status === Image.Ready && !coverItem.showA && source.toString() === coverItem.url) coverItem.showA = true
        }

        Pic {
            id: picB
            size: coverItem.size
            opacity: coverItem.showA ? 0 : 1
            onStatusChanged: if (status === Image.Ready && coverItem.showA && source.toString() === coverItem.url) coverItem.showA = false
        }
    }

    component Pic: Image {
        property int size

        anchors.fill: parent
        fillMode: Image.PreserveAspectCrop
        sourceSize.width: size
        sourceSize.height: size
        smooth: true
        mipmap: true
        Behavior on opacity { NumberAnimation { duration: 400; easing.type: Easing.OutCubic } }
    }
}
