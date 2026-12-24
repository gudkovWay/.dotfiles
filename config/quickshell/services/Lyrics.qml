pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Services.Mpris

// Time-synced lyrics for the active MPRIS player, word-synced where available
// (see scripts/lyrics.py)
Singleton {
    id: root

    readonly property MprisPlayer player: Players.music.find(p => p.isPlaying) ?? Players.music[0] ?? null
    readonly property string key: player ? [player.trackArtist, player.trackTitle].join("\n") : ""

    property var lines: []
    // Both screens use the same word timings. Keep raw lines intact for the editor.
    readonly property var timedLines: lines.map((line, i) => {
        if (line.words?.length)
            return line;
        const parts = line.text.match(/\S+\s*/g) ?? [];
        const next = lines[i + 1]?.time ?? line.time + parts.length * 0.4;
        const step = Math.min(0.6, (next - line.time) / Math.max(1, parts.length));
        return { time: line.time, text: line.text, words: parts.map((w, k) => ({ time: line.time + k * step, dur: step, text: w })) };
    })
    property int index: -1
    property real pos: 0
    property var cache: ({})
    // Optional plain-lyrics source credit when filled via YTMusic fallback
    property string sourceCredit: ""
    // Why the last fetch of this track came back empty, and how many attempts it took (`lyrics state`)
    property string error: ""
    property int attempts: 0
    readonly property int maxAttempts: 8
    // Nothing came back for the track even after the retries: the widget falls back to its card
    readonly property bool failed: key.trim().length > 0 && !(key in cache) && attempts >= maxAttempts

    onKeyChanged: load()
    Component.onCompleted: load()

    function load() {
        lines = cache[key] ?? [];
        index = -1;
        pos = player?.position ?? 0;
        error = "";
        sourceCredit = "";
        attempts = 0;
        retry.stop();
        if (tmusFetch.running)
            tmusFetch.running = false;
        if (!key.trim())
            return;
        if (!(key in cache))
            debounce.restart();
        else if (!cache[key].length) {
            // «текстов нет» remembered: look again while the track plays
            retry.interval = missRetry;
            retry.restart();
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
        if (fetch.running && fetch.reqKey === root.key)
            return;
        fetch.reqKey = root.key;
        // command + running, а не exec(): после hot-reload exec() оставлял Process
        // «running», так и не запустив процесс (тексты не приходили вовсе)
        fetch.running = false;   // 0.0.12 оставляет running=true после выхода процесса
        fetch.command = ["python3", Quickshell.shellDir + "/scripts/lyrics.py",
            p.trackArtist, p.trackTitle, p.trackAlbum, String(isFinite(p.length) ? p.length : 0)];
        fetch.running = true;
    }

    function stored(k, lines_) {
        // lyrics.py keeps the disk cache. Only keep recent tracks for instant back/next.
        const c = {};
        for (const old of Object.keys(root.cache).filter(key => key !== k).slice(-7))
            c[old] = root.cache[old];
        c[k] = lines_;
        root.cache = c;
        if (k !== root.key)
            return;
        root.lines = lines_;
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

    Process {
        id: fetch
        property string reqKey
        stdout: StdioCollector {
            onStreamFinished: {
                if (fetch.reqKey !== root.key)
                    return;
                let lines;
                try {
                    lines = JSON.parse(text);
                } catch (e) {
                    lines = null;
                }
                if (!Array.isArray(lines)) {
                    root.fetchFailed(errOut.text.trim() || "no output");
                    return;
                }
                if (lines.length === 0 && Tmus.isTmusPlayer(root.player) && Tmus.trackId.startsWith("ytmusic:")) {
                    root.fetchTmusLyrics(fetch.reqKey, Tmus.trackId);
                    return;
                }
                root.stored(fetch.reqKey, lines);
            }
        }
        // Почему скрипт промолчал: traceback или текст ошибки
        stderr: StdioCollector {
            id: errOut
        }
    }

    function fetchTmusLyrics(reqKey, trackId) {
        if (!trackId) {
            root.stored(reqKey, []);
            return;
        }
        tmusFetch.reqKey = reqKey;
        tmusFetch.reqTrackId = trackId;
        tmusFetch.outDone = false;
        tmusFetch.exited = false;
        tmusFetch.exitCode = 0;
        tmusFetch.outText = "";
        tmusFetch.running = false;
        tmusFetch.command = [Tmus.bin, "lyrics", trackId, "--json"];
        tmusFetch.running = true;
    }

    Process {
        id: tmusFetch
        property string reqKey: ""
        property string reqTrackId: ""
        property bool outDone: false
        property bool exited: false
        property int exitCode: 0
        property string outText: ""

        function finish() {
            if (!outDone || !exited)
                return;
            if (reqKey !== root.key)
                return;
            if (exitCode !== 0 || !outText.trim().length) {
                root.stored(reqKey, []);
                return;
            }
            try {
                const v = JSON.parse(outText);
                const raw = (v && typeof v.text === "string") ? v.text.trim() : "";
                if (!raw.length) {
                    root.stored(reqKey, []);
                    return;
                }
                const split = raw.split(/\r?\n/).map(l => l.trim()).filter(l => l.length > 0);
                if (!split.length) {
                    root.stored(reqKey, []);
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
                root.sourceCredit = credit;
                root.stored(reqKey, converted);
            } catch (e) {
                root.stored(reqKey, []);
            }
        }

        stdout: StdioCollector {
            onStreamFinished: {
                tmusFetch.outText = text;
                tmusFetch.outDone = true;
                tmusFetch.finish();
            }
        }
        onExited: code => {
            tmusFetch.exitCode = code;
            tmusFetch.exited = true;
            tmusFetch.finish();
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
                inCache: root.key in root.cache, cacheKeys: Object.keys(root.cache).length,
                debounce: debounce.running, fetching: fetch.running, reqKey: fetch.reqKey,
                attempts: root.attempts, retry: retry.running, error: root.error,
                player: root.player?.identity ?? "", playing: root.player?.isPlaying ?? false
            });
        }
    }
}
