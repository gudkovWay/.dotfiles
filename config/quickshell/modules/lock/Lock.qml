import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Services.Pam
import Quickshell.Wayland
import qs.services

// Session lock, opened with `qs ipc call lock lock`
Scope {
    id: root

    property bool locked: false
    onLockedChanged: Sfx.typingIn("lock", locked)
    property bool unlocking: false
    property string password: ""
    property bool failed: false
    readonly property bool busy: pam.active
    property real time: 0
    // Decode size for the wallpaper, shared by the preload below and every LockScreen
    // in real pixels: Qt rounds fractional scales up, so width * devicePixelRatio overshoots
    readonly property var monitors: Hyprland.monitors.values
    readonly property size wallSize: monitors.length
        ? Qt.size(Math.max(...monitors.map(m => m.width)), Math.max(...monitors.map(m => m.height)))
        : Qt.size(Math.max(...Quickshell.screens.map(s => s.width)), Math.max(...Quickshell.screens.map(s => s.height)))

    signal typed(real sign)
    signal rejected

    // После resume Hyprland может отдать не ту раскладку, и «верный» пароль
    // уходит в PAM другими символами (pam_unix пишет password check failed).
    // Вторая попытка — та же строка, переложенная на соседнюю раскладку:
    // успех по-прежнему возможен только с настоящим паролем.
    property bool layoutRetry: false
    readonly property string usKeys: "`1234567890-=qwertyuiop[]\\asdfghjkl;'zxcvbnm,./~!@#$%^&*()_+QWERTYUIOP{}|ASDFGHJKL:\"ZXCVBNM<>?"
    readonly property string ruKeys: "ё1234567890-=йцукенгшщзхъ\\фывапролджэячсмитьбю.Ё!\"№;%:?*()_+ЙЦУКЕНГШЩЗХЪ/ФЫВАПРОЛДЖЭЯЧСМИТЬБЮ,"

    function relayout(text) {
        let out = "";
        for (let i = 0; i < text.length; i++) {
            const ch = text[i];
            let j = usKeys.indexOf(ch);
            if (j >= 0) {
                out += ruKeys[j];
                continue;
            }
            j = ruKeys.indexOf(ch);
            out += j >= 0 ? usKeys[j] : ch;
        }
        return out;
    }

    function lock() {
        if (locked)
            return;
        failed = false;
        password = "";
        layoutRetry = false;
        unlocking = false;
        locked = true;
        Sfx.play("lock");
    }

    function input(text) {
        if (busy || unlocking)
            return;
        failed = false;
        layoutRetry = false;
        password += text;
        typed(1);
    }

    function erase(all) {
        if (busy || unlocking || !password)
            return;
        password = all ? "" : password.slice(0, -1);
        typed(-1);
    }

    function submit() {
        if (password && !busy && !unlocking)
            pam.start();
    }

    PamContext {
        id: pam
        onPamMessage: {
            if (responseRequired)
                respond(root.password);
        }
        onCompleted: result => {
            if (result === PamResult.Success) {
                root.unlocking = true;
                Sfx.play("unlock");
                release.restart();
            } else {
                const alt = root.relayout(root.password);
                if (!root.layoutRetry && alt !== root.password && alt.length === root.password.length) {
                    root.layoutRetry = true;
                    root.password = alt;
                    pam.start();
                    return;
                }
                root.password = "";
                root.failed = true;
                Sfx.play("error");
                root.rejected();
            }
        }
    }

    // Lets the outro play before the surfaces go away; keep it longer than LockScreen's outro
    Timer {
        id: release
        interval: 950
        onTriggered: {
            root.locked = false;
            root.unlocking = false;
            root.password = "";
        }
    }

    FrameAnimation {
        running: root.locked
        onTriggered: root.time += frameTime
    }

    WlSessionLock {
        locked: root.locked

        WlSessionLockSurface {
            id: surface
            // LockScreen fades in over the live desktop (misc:session_lock_xray) and covers it
            // fully, with an opaque backdrop of its own, once it's in
            color: "transparent"

            LockScreen {
                anchors.fill: parent
                lock: root
                wallSize: root.wallSize
                wall: root.wall
            }
        }
    }

    // The wallpaper, cut down once to the screen size (the way awww crops it), so decoding is cheap;
    // the original stands in until the copy exists, or if ImageMagick is missing
    property string wall: ""
    readonly property string wallDir: Quickshell.cachePath("lock")

    readonly property string wallGeometry: `${wallSize.width}x${wallSize.height}`
    readonly property string wallTarget: Wallpaper.image ? `${wallDir}/${Qt.md5(Wallpaper.image)}-${wallGeometry}.jpg` : ""

    function prepareWall() {
        wall = Wallpaper.image;
        if (!wallTarget || shrink.running)
            return;
        shrink.target = wallTarget;
        shrink.command = [Wallpaper.script, "lock-image", Wallpaper.image, wallGeometry, shrink.target];
        shrink.running = true;
    }

    onWallTargetChanged: prepareWall()
    Component.onCompleted: prepareWall()

    Process {
        id: shrink
        property string target
        onExited: code => {
            // The wallpaper or output geometry can change while another decoder holds the lock.
            if (target !== root.wallTarget)
                Qt.callLater(root.prepareWall);
            else if (code === 0)
                root.wall = target;
        }
    }

    // Shrunk wallpaper stays cached on disk (prepareWall); decoded on demand on lock()
    // instead of pinning a 3440x1440 (~20 MB RGBA) pixmap in RAM permanently.

    // Bound in Hyprland as hl.dsp.global("quickshell:lock"): no process to spawn on the hotkey
    GlobalShortcut {
        name: "lock"
        description: "Lock the session"
        onPressed: root.lock()
    }

    IpcHandler {
        target: "lock"
        function lock(): void {
            root.lock();
        }
    }
}
