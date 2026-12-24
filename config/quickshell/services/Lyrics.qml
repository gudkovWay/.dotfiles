pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Services.Mpris

// Time-synced lyrics for the active MPRIS player, word-synced where available
// (see scripts/lyrics.py)
Singleton {
    id: root

    readonly property MprisPlayer player: Players.current
    readonly property string key: player ? [player.trackArtist, player.trackTitle].join("\n") : ""

    property var lines: []
    property bool plain: false
    // Both screens use the same word timings. Keep raw lines intact for the editor.
    readonly property var timedLines: lines.map((line, i) => {
        if (line.words?.length)
            return line;
        if (root.plain) {
            const next = lines[i + 1]?.time ?? line.time + 4;
            const txt = String(line.text ?? "");
            return {
                time: line.time,
                text: txt,
                words: txt.trim().length > 0 ? [{ time: line.time, dur: Math.max(0.5, next - line.time), text: txt }] : []
            };
        }
        const parts = line.text.match(/\S+\s*/g) ?? [];
        const next = lines[i + 1]?.time ?? line.time + parts.length * 0.4;
        const step = Math.min(0.6, (next - line.time) / Math.max(1, parts.length));
        return { time: line.time, text: line.text, words: parts.map((w, k) => ({ time: line.time + k * step, dur: step, text: w })) };
    })
    property int index: -1
    property real pos: 0
    // key -> { lines: [...], sourceCredit: string, plain: bool }
    property var cache: ({})
    // Optional plain-lyrics source credit when filled via YTMusic fallback
    property string sourceCredit: ""
    // Why the last fetch of this track came back empty, and how many attempts it took (`lyrics state`)
    property string error: ""
    property int attempts: 0
    readonly property int maxAttempts: 8
    // Nothing came back for the track even after the retries: the widget falls back to its card
    readonly property bool failed: key.trim().length > 0 && !(key in cache) && attempts >= maxAttempts

    // Per-request generation & isolated Process handles (eliminates 0.0.12 sticky running & stale stdout races)
    property int fetchGen: 0
    property int tmusFetchGen: 0
    property var activeFetchJob: null
    property var activeTmusJob: null
    property string activeReqKey: ""

    onKeyChanged: load()
    Component.onCompleted: load()

    function normTitle(s) {
        return String(s ?? "").trim().toLowerCase();
    }

    function cancelActiveJobs() {
        root.fetchGen++;
        root.tmusFetchGen++;
        if (root.activeFetchJob) {
            const j = root.activeFetchJob;
            root.activeFetchJob = null;
            j.aborted = true;
            j.running = false;
        }
        if (root.activeTmusJob) {
            const j = root.activeTmusJob;
            root.activeTmusJob = null;
            j.aborted = true;
            j.running = false;
        }
        root.activeReqKey = "";
    }

    function load() {
        const entry = cache[key];
        lines = entry ? entry.lines : [];
        sourceCredit = entry ? (entry.sourceCredit || "") : "";
        plain = entry ? !!entry.plain : false;
        index = -1;
        pos = player?.position ?? 0;
        error = "";
        attempts = 0;
        retry.stop();
        debounce.stop();
        root.cancelActiveJobs();
        if (!key.trim())
            return;
        if (!(key in cache)) {
            debounce.restart();
        } else if (!entry.lines.length) {
            // «текстов нет» remembered: look again while the track plays
            retry.interval = missRetry;
            retry.restart();
        } else {
            root.update();
        }
    }

    // Drops all cached lyrics: a hand-made file also covers other versions of the track
    function reload() {
        cache = {};
        load();
    }

    function update() {
        if (!player)
            return;
        const p = player.position;
        pos = p;
        if (!lines.length)
            return;
        let i = index >= 0 && lines[index].time <= p ? index : 0;
        while (i + 1 < lines.length && lines[i + 1].time <= p)
            i++;
        index = i;
    }

    function fetchLyrics() {
        const p = root.player;
        if (!p || !root.key.trim())
            return;
        // Уже идёт запрос по этому треку — не убиваем его повторным запуском
        if ((root.activeFetchJob || root.activeTmusJob) && root.activeReqKey === root.key)
            return;
        root.cancelActiveJobs();
        const reqKey = root.key;
        const gen = root.fetchGen;
        const trackTitle = p.trackTitle || "";
        const rawLen = (isFinite(p.length) && p.length > 0)
            ? p.length
            : (Tmus.isTmusPlayer(p) && isFinite(Tmus.duration) && Tmus.duration > 0 ? Tmus.duration : 0);
        root.activeReqKey = reqKey;
        root.activeFetchJob = fetchProcComp.createObject(root, {
            gen: gen,
            reqKey: reqKey,
            reqTitle: trackTitle,
            cmdArgs: ["python3", Quickshell.shellDir + "/scripts/lyrics.py",
                p.trackArtist || "", trackTitle, p.trackAlbum || "", String(rawLen)]
        });
    }

    function stored(k, lines_, credit, isPlain) {
        // lyrics.py keeps the disk cache. Only keep recent tracks for instant back/next.
        const c = {};
        for (const old of Object.keys(root.cache).filter(key => key !== k).slice(-7))
            c[old] = root.cache[old];
        c[k] = {
            lines: lines_,
            sourceCredit: credit || "",
            plain: !!isPlain
        };
        root.cache = c;
        if (k !== root.key)
            return;
        root.lines = lines_;
        root.sourceCredit = credit || "";
        root.plain = !!isPlain;
        root.error = "";
        root.attempts = 0;
        retry.stop();
        if (lines_.length) {
            root.update();
            return;
        }
        // Пустой ответ не ошибка, но его стоит переспросить: скрипт помнит miss полчаса,
        // а трек может быть со свежим правленым .lrc или у источника просто не было текста
        retry.interval = missRetry;
        retry.start();
    }

    // Скрипт ничего не напечатал (сеть, 429, падение): повторяем, иначе текст не появится
    // до смены трека — именно так lyrics «иногда не подгружались»
    function fetchFailed(why) {
        root.error = why || "no answer";
        root.attempts++;
        if (root.attempts >= root.maxAttempts)
            return;
        retry.interval = Math.min(120000, 3000 * Math.pow(2, root.attempts - 1));
        retry.start();
    }

    readonly property int missRetry: 300000

    Timer {
        id: debounce
        interval: 400
        onTriggered: root.fetchLyrics()
    }

    Timer {
        id: retry
        interval: root.missRetry
        onTriggered: root.fetchLyrics()
    }

    function handleFetchSettled(job, exitCode, outText, errText) {
        if (root.activeFetchJob === job)
            root.activeFetchJob = null;
        if (job.aborted || job.gen !== root.fetchGen || job.reqKey !== root.key)
            return;
        if (exitCode !== 0) {
            root.activeReqKey = "";
            root.fetchFailed((errText || "").trim() || ("lyrics.py exit " + exitCode));
            return;
        }
        let parsed = null;
        try {
            parsed = JSON.parse(outText);
        } catch (e) {
            parsed = null;
        }
        if (!Array.isArray(parsed)) {
            root.activeReqKey = "";
            root.fetchFailed((errText || "").trim() || "no output");
            return;
        }
        const p = root.player;
        const tmusMatches = Tmus.isTmusPlayer(p)
            && Tmus.trackId.startsWith("ytmusic:")
            && root.normTitle(Tmus.title) === root.normTitle(job.reqTitle || p?.trackTitle);
        if (parsed.length === 0 && tmusMatches) {
            root.fetchTmusLyrics(job.reqKey, Tmus.trackId);
            return;
        }
        root.activeReqKey = "";
        root.stored(job.reqKey, parsed, "", false);
    }

    Component {
        id: fetchProcComp
        Process {
            id: fetchJob
            required property int gen
            required property string reqKey
            required property string reqTitle
            required property var cmdArgs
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
                fetchJob.drainTimer.stop();
                fetchJob.lifeTimer.stop();
                root.handleFetchSettled(fetchJob, exitCode, outText, errText);
                fetchJob.destroy();
            }

            stdout: StdioCollector {
                onStreamFinished: {
                    fetchJob.outText = text;
                    fetchJob.outDone = true;
                    fetchJob.settle();
                }
            }
            stderr: StdioCollector {
                onStreamFinished: {
                    fetchJob.errText = text;
                    fetchJob.errDone = true;
                    fetchJob.settle();
                }
            }
            onExited: code => {
                fetchJob.exitCode = code;
                fetchJob.exited = true;
                fetchJob.settle();
                if (!fetchJob.settled)
                    fetchJob.drainTimer.restart();
            }

            property Timer drainTimer: Timer {
                interval: 250
                repeat: false
                onTriggered: {
                    fetchJob.outDone = true;
                    fetchJob.errDone = true;
                    fetchJob.settle();
                }
            }
            property Timer lifeTimer: Timer {
                interval: 60000
                running: true
                repeat: false
                onTriggered: {
                    if (fetchJob.settled)
                        return;
                    fetchJob.running = false;
                    fetchJob.exited = true;
                    fetchJob.outDone = true;
                    fetchJob.errDone = true;
                    if (fetchJob.exitCode === -1) {
                        fetchJob.exitCode = 124;
                        if (!fetchJob.errText)
                            fetchJob.errText = "lyrics fetch timed out";
                    }
                    fetchJob.settle();
                }
            }
        }
    }

    function fetchTmusLyrics(reqKey, trackId) {
        if (!trackId) {
            root.activeReqKey = "";
            root.stored(reqKey, [], "", false);
            return;
        }
        if (root.activeTmusJob) {
            const old = root.activeTmusJob;
            root.activeTmusJob = null;
            old.aborted = true;
            old.running = false;
        }
        const gen = ++root.tmusFetchGen;
        root.activeReqKey = reqKey;
        root.activeTmusJob = tmusFetchComp.createObject(root, {
            gen: gen,
            reqKey: reqKey,
            reqTrackId: trackId,
            cmdArgs: [Tmus.bin, "lyrics", trackId, "--json"]
        });
    }

    function handleTmusSettled(job, exitCode, outText, errText) {
        if (root.activeTmusJob === job)
            root.activeTmusJob = null;
        if (job.aborted || job.gen !== root.tmusFetchGen || job.reqKey !== root.key)
            return;
        root.activeReqKey = "";
        if (exitCode !== 0) {
            root.fetchFailed((errText || "").trim() || ("tmus lyrics exit " + exitCode));
            return;
        }
        if (!outText.trim().length) {
            root.stored(job.reqKey, [], "", false);
            return;
        }
        try {
            const v = JSON.parse(outText);
            const raw = (v && typeof v.text === "string") ? v.text.trim() : "";
            if (!raw.length) {
                root.stored(job.reqKey, [], "", false);
                return;
            }
            const split = raw.split(/\r?\n/).map(l => l.trim()).filter(l => l.length > 0);
            if (!split.length) {
                root.stored(job.reqKey, [], "", false);
                return;
            }
            const dur = Math.max(30, (root.player && isFinite(root.player.length) && root.player.length > 0)
                ? root.player.length
                : (Tmus.duration > 0 ? Tmus.duration : split.length * 4));
            const start = Math.min(8, dur * 0.04);
            const span = Math.max(10, dur * 0.88 - start);
            const step = span / Math.max(1, split.length);
            const converted = [];
            for (let i = 0; i < split.length; ++i)
                converted.push({ time: start + i * step, text: split[i] });
            const credit = (v && typeof v.source === "string" && v.source.trim().length > 0)
                ? v.source.trim()
                : "YouTube Music";
            root.stored(job.reqKey, converted, credit, true);
        } catch (e) {
            root.fetchFailed("tmus lyrics parse error");
        }
    }

    Component {
        id: tmusFetchComp
        Process {
            id: tmusJob
            required property int gen
            required property string reqKey
            required property string reqTrackId
            required property var cmdArgs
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
                tmusJob.drainTimer.stop();
                tmusJob.lifeTimer.stop();
                root.handleTmusSettled(tmusJob, exitCode, outText, errText);
                tmusJob.destroy();
            }

            stdout: StdioCollector {
                onStreamFinished: {
                    tmusJob.outText = text;
                    tmusJob.outDone = true;
                    tmusJob.settle();
                }
            }
            stderr: StdioCollector {
                onStreamFinished: {
                    tmusJob.errText = text;
                    tmusJob.errDone = true;
                    tmusJob.settle();
                }
            }
            onExited: code => {
                tmusJob.exitCode = code;
                tmusJob.exited = true;
                tmusJob.settle();
                if (!tmusJob.settled)
                    tmusJob.drainTimer.restart();
            }

            property Timer drainTimer: Timer {
                interval: 250
                repeat: false
                onTriggered: {
                    tmusJob.outDone = true;
                    tmusJob.errDone = true;
                    tmusJob.settle();
                }
            }
            property Timer lifeTimer: Timer {
                interval: 25000
                running: true
                repeat: false
                onTriggered: {
                    if (tmusJob.settled)
                        return;
                    tmusJob.running = false;
                    tmusJob.exited = true;
                    tmusJob.outDone = true;
                    tmusJob.errDone = true;
                    if (tmusJob.exitCode === -1) {
                        tmusJob.exitCode = 124;
                        if (!tmusJob.errText)
                            tmusJob.errText = "tmus lyrics timed out";
                    }
                    tmusJob.settle();
                }
            }
        }
    }

    // MprisPlayer.position is computed on read; one shared timer feeds all screens (instead of 180+240Hz FrameAnimations)
    Timer {
        interval: MusicFx.lyrics && root.lines.length > 0 ? 25 : 100
        repeat: true
        running: (root.player?.isPlaying ?? false) && (root.lines.length > 0 || MusicFx.lyrics)
        onTriggered: root.update()
    }

    Connections {
        target: root.player
        function onPositionChanged() { root.update(); }
    }

    IpcHandler {
        target: "lyrics"

        function toggle(): void {
            MusicFx.lyrics = !MusicFx.lyrics;
        }

        function reload(): void {
            root.reload();
        }
        // Диагностика: что сервис видит для текущего трека
        function state(): string {
            return JSON.stringify({
                key: root.key, lines: root.lines.length, index: root.index,
                plain: root.plain, sourceCredit: root.sourceCredit,
                inCache: root.key in root.cache, cacheKeys: Object.keys(root.cache).length,
                debounce: debounce.running, fetching: !!(root.activeFetchJob || root.activeTmusJob),
                reqKey: root.activeReqKey,
                attempts: root.attempts, retry: retry.running, error: root.error,
                player: root.player?.identity ?? "", playing: root.player?.isPlaying ?? false
            });
        }
    }
}
