pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Services.Mpris

// Audio spectrum from cava, only sampled while some player is playing
Singleton {
    id: root

    readonly property int bars: 48
    readonly property bool active: Players.music.some(p => p.isPlaying)
    // Spectrum scaled by MusicFx.intensity, clamped to 0..1 (plain JS array avoids QList copy on every index read)
    property var values: Array(bars).fill(0)
    // Overall loudness and a punchy low-end envelope: fast attack, slow release
    property real level: 0
    property real bass: 0
    // Screen-shake "trauma": jumps on kicks, then drains
    property real kick: 0

    property real bassAvg: 0

    // On pause the spectrum sinks to zero while the widgets fade out
    property bool settling: false
    onActiveChanged: settling = !active

    FrameAnimation {
        running: root.settling
        onTriggered: {
            const f = Math.pow(0.04, frameTime / 0.6);
            root.values = root.values.map(v => v * f);
            root.level *= f;
            root.bass *= f;
            root.kick *= f;
            root.bassAvg *= f;
            if (root.level < 0.002 && root.bass < 0.002 && Math.max(...root.values) < 0.002) {
                root.values = Array(root.bars).fill(0);
                root.level = root.bass = root.kick = root.bassAvg = 0;
                root.settling = false;
            }
        }
    }

    // Averages the spectrum down to n bars, for small widgets
    function downsample(n) {
        const vals = values;
        const step = bars / n;
        const out = new Array(n);
        for (let i = 0; i < n; i++) {
            const lo = Math.floor(i * step), hi = Math.floor((i + 1) * step);
            let s = 0;
            for (let j = lo; j < hi; j++)
                s += vals[j] ?? 0;
            out[i] = s / Math.max(1, hi - lo);
        }
        return out;
    }

    function feed(raw) {
        const gain = MusicFx.intensity;
        // cava runs unsmoothed; instant attack and a short release here, so hits land on the frame they happen
        const prev = values;
        const v = new Array(bars);
        for (let i = 0; i < bars; i++) {
            const x = Math.min(1, raw[i] / 100 * gain), p = prev[i] ?? 0;
            v[i] = x > p ? x : p * 0.8 + x * 0.2;
        }
        values = v;

        let sum = 0, low = 0;
        const lowN = Math.round(bars / 8);
        for (let i = 0; i < bars; i++) {
            sum += v[i];
            if (i < lowN)
                low += v[i];
        }
        level = level * 0.7 + sum / bars * 0.3;
        low /= lowN;
        bass = low > bass ? bass + (low - bass) * 0.6 : bass * 0.9 + low * 0.1;

        // A kick is low end jumping well above its recent average
        const hit = Math.max(0, low - bassAvg - 0.12) * 2.5;
        bassAvg = bassAvg * 0.95 + low * 0.05;
        kick = Math.min(1, Math.max(kick - 0.035, hit));
    }

    Process {
        running: root.active
        command: ["sh", "-c", `exec cava -p /dev/stdin <<EOF
[general]
bars = ${root.bars}
framerate = 60
[input]
method = pipewire
[output]
method = raw
raw_target = /dev/stdout
data_format = ascii
ascii_max_range = 100
bar_delimiter = 59
frame_delimiter = 10
channels = mono
[smoothing]
noise_reduction = 0
EOF`]
        stdout: SplitParser {
            onRead: data => {
                const v = data.split(";", root.bars).map(Number);
                if (v.length === root.bars)
                    root.feed(v);
            }
        }
    }
}
