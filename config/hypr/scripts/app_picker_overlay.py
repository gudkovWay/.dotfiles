#!/usr/bin/env python3
"""Rift — resident Wayland app picker for Hyprland (Super+D)."""

from __future__ import annotations

import argparse
import json
import math
import os
from pathlib import Path
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import time
from typing import Any, Callable, Iterable, Mapping

if "--render" in sys.argv:
    os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")
else:
    os.environ.setdefault("QT_QPA_PLATFORM", "wayland")
os.environ.setdefault("QT_WAYLAND_APP_ID", "q-app-picker")

from PySide6.QtCore import QPointF, QProcess, QRectF, QSize, Qt, QTimer, Signal
from PySide6.QtGui import QIcon, QPixmap, QSurfaceFormat
from PySide6.QtOpenGL import QOpenGLWindow
from PySide6.QtWidgets import QApplication, QStyle

import app_picker_tide as tide


WINDOW_WIDTH = 2560
WINDOW_HEIGHT = 1440
ICON_RENDER_PX = tide.ICON_SIZE
SPRING_OMEGA = 26.0
MAX_VISUAL_OFFSET = 3.25
OPEN_SECONDS = .39
CLOSE_SECONDS = .27
HALF_LIFE_MS = 7.0 * 24.0 * 3600.0 * 1000.0

DEFAULT_FAVORITE_HINTS = (
    "so.stencil.tern",
    "tern",
    "com.ayugram.desktop",
    "zen",
    "firefox",
    "chromium",
    "emacs",
    "ai.storyteller.effectcraft",
    "blender",
    "jetbrains-datagrip",
    "org.kde.dolphin",
    "btop",
)

FALLBACK_ICON_THEMES = (
    "Suru++-Asprómauros",
    "Suru++-Extra",
    "breeze-dark",
    "breeze",
    "Adwaita",
    "hicolor",
)
PIXMAP_EXTENSIONS = (".svg", ".png", ".xpm", ".ico")
ALLOWED_QUERY_PUNCT = frozenset(" -._+/")

# Physical US QWERTY <-> RU ЙЦУКЕН bi-directional mirror
_EN_KEYS = "qwertyuiop[]asdfghjkl;'zxcvbnm,./`"
_RU_KEYS = "йцукенгшщзхъфывапролджэячсмитьбю.ё"
_EN_TO_RU = str.maketrans(_EN_KEYS, _RU_KEYS)
_RU_TO_EN = str.maketrans(_RU_KEYS, _EN_KEYS)


# ── Runtime Paths (overrideable for isolated tests & desktop-sandbox) ─────────
def runtime_dir(env: Mapping[str, str] | None = None) -> Path:
    values = os.environ if env is None else env
    override = values.get("APP_PICKER_RUNTIME_DIR")
    if override:
        return Path(override).expanduser()
    cache_home = values.get("XDG_CACHE_HOME") or str(Path.home() / ".cache")
    return Path(cache_home).expanduser() / "noctalia-app-picker"


def state_dir(env: Mapping[str, str] | None = None) -> Path:
    values = os.environ if env is None else env
    override = values.get("APP_PICKER_STATE_DIR")
    if override:
        return Path(override).expanduser()
    state_home = values.get("XDG_STATE_HOME") or str(Path.home() / ".local/state")
    return Path(state_home).expanduser() / "noctalia-app-picker"


def quickshell_state_roots(env: Mapping[str, str] | None = None) -> list[Path]:
    values = os.environ if env is None else env
    if values.get("APP_PICKER_DISABLE_QS_SEED") == "1":
        return []
    state_home = Path(values.get("XDG_STATE_HOME") or (Path.home() / ".local/state")).expanduser()
    qs_root = state_home / "quickshell"
    if not qs_root.is_dir():
        return []
    roots = [qs_root]
    try:
        roots.extend(p for p in sorted(qs_root.rglob("*")) if p.is_dir())
    except OSError:
        pass
    return roots


# ── Pure Model Helpers (Search, Layout Mirror, Frecency, Spring, Launch) ──────
def normalize_text(value: str) -> str:
    return value.casefold().replace("ё", "е").strip()


def swap_layout(query: str) -> str:
    lowered = query.casefold()
    has_ru = any("а" <= ch <= "я" or ch == "ё" for ch in lowered)
    swapped = lowered.translate(_RU_TO_EN if has_ru else _EN_TO_RU)
    return swapped.replace("ё", "е")


def is_query_char(text: str) -> bool:
    if not text or len(text) != 1 or not text.isprintable():
        return False
    return text.isalnum() or text in ALLOWED_QUERY_PUNCT


def score_match(needle: str, app: Mapping[str, Any]) -> float | None:
    """Score a single normalized needle against an app entry."""
    if not needle:
        return 0.0

    name = normalize_text(str(app.get("name", "")))
    app_id = normalize_text(str(app.get("id", "")))
    generic = normalize_text(str(app.get("generic_name", "")))
    wm_class = normalize_text(str(app.get("wm_class", "")))
    keywords = " ".join(normalize_text(str(k)) for k in (app.get("keywords") or ()))

    if name.startswith(needle):
        return 2200.0 - min(200.0, float(len(name) - len(needle)))

    for idx, word in enumerate(name.replace("-", " ").replace("_", " ").split()):
        if word.startswith(needle):
            return 1850.0 - idx * 25.0

    id_tail = app_id.rsplit(".", 1)[-1].rsplit("/", 1)[-1]
    if id_tail.startswith(needle) or wm_class.startswith(needle):
        return 1650.0

    pos_name = name.find(needle)
    if pos_name >= 0:
        return 1350.0 - float(pos_name * 8)

    pos_id = app_id.find(needle)
    if pos_id >= 0:
        return 1100.0 - float(pos_id * 4)

    secondary = f"{generic} {keywords}".strip()
    pos_sec = secondary.find(needle)
    if pos_sec >= 0:
        return 850.0 - float(pos_sec * 2)

    # Tight fuzzy subsequence on name + id_tail only (avoids noisy false positives)
    haystack = f"{name} {id_tail}"
    position = -1
    span_start = -1
    for ch in needle:
        position = haystack.find(ch, position + 1)
        if position < 0:
            return None
        if span_start < 0:
            span_start = position
    span = max(1, position - span_start + 1)
    compactness = len(needle) / float(span)
    if compactness < 0.34 and len(needle) >= 3:
        return None
    return 300.0 + compactness * 220.0 - span_start * 3.0


def best_query_score(query: str, app: Mapping[str, Any]) -> float | None:
    q_norm = normalize_text(query)
    if not q_norm:
        return 0.0
    alt = swap_layout(query)
    candidates = [q_norm] if alt == q_norm else [q_norm, alt]

    best: float | None = None
    for candidate in candidates:
        tokens = [tok for tok in candidate.split() if tok]
        if not tokens:
            continue
        total = 0.0
        matched_all = True
        for tok in tokens:
            sc = score_match(tok, app)
            if sc is None:
                matched_all = False
                break
            total += sc
        if matched_all:
            avg = total / len(tokens)
            # Slight bonus for direct layout over swapped layout
            if candidate != q_norm:
                avg -= 15.0
            if best is None or avg > best:
                best = avg
    return best


def decayed_rank(entry: Mapping[str, Any] | None, now_ms: float) -> float:
    if not isinstance(entry, Mapping):
        return 0.0
    try:
        score = float(entry.get("score", 0.0))
        last = float(entry.get("last", 0.0))
    except (TypeError, ValueError):
        return 0.0
    if score <= 0.0 or last <= 0.0:
        return 0.0
    elapsed = max(0.0, now_ms - last)
    return score * math.pow(0.5, elapsed / HALF_LIFE_MS)


def load_usage_and_pins(
    picker_state_dir: Path,
    qs_roots: Iterable[Path] = (),
    *,
    now_ms: float | None = None,
) -> tuple[dict[str, float], list[str]]:
    """Combine picker usage history with read-only Quickshell usage/pins seeds."""
    current_ms = time.time() * 1000.0 if now_ms is None else now_ms
    ranks: dict[str, float] = {}
    pins: list[str] = []

    for root in qs_roots:
        pins_file = root / "pins.json"
        if not pins and pins_file.is_file():
            try:
                data = json.loads(pins_file.read_text(encoding="utf-8"))
                raw_ids = data.get("ids", []) if isinstance(data, dict) else []
                if isinstance(raw_ids, list):
                    pins = [str(x) for x in raw_ids if isinstance(x, str) and x]
            except (OSError, json.JSONDecodeError):
                pass

        qs_usage = root / "usage.json"
        if qs_usage.is_file():
            try:
                data = json.loads(qs_usage.read_text(encoding="utf-8"))
                apps_map = data.get("apps", {}) if isinstance(data, dict) else {}
                if isinstance(apps_map, dict):
                    for app_id, entry in apps_map.items():
                        ranks[str(app_id)] = max(ranks.get(str(app_id), 0.0), decayed_rank(entry, current_ms))
            except (OSError, json.JSONDecodeError):
                pass

    own_usage = picker_state_dir / "usage.json"
    if own_usage.is_file():
        try:
            data = json.loads(own_usage.read_text(encoding="utf-8"))
            apps_map = data.get("apps", {}) if isinstance(data, dict) else {}
            if isinstance(apps_map, dict):
                for app_id, entry in apps_map.items():
                    ranks[str(app_id)] = ranks.get(str(app_id), 0.0) + decayed_rank(entry, current_ms)
        except (OSError, json.JSONDecodeError):
            pass

    return ranks, pins


def record_app_launch(app_id: str, picker_state_dir: Path, *, now_ms: float | None = None) -> None:
    current_ms = time.time() * 1000.0 if now_ms is None else now_ms
    picker_state_dir.mkdir(parents=True, exist_ok=True)
    usage_file = picker_state_dir / "usage.json"
    apps_map: dict[str, Any] = {}
    if usage_file.is_file():
        try:
            payload = json.loads(usage_file.read_text(encoding="utf-8"))
            if isinstance(payload, dict) and isinstance(payload.get("apps"), dict):
                apps_map = dict(payload["apps"])
        except (OSError, json.JSONDecodeError):
            apps_map = {}

    prev_rank = decayed_rank(apps_map.get(app_id), current_ms)
    apps_map[app_id] = {"score": round(prev_rank + 1.0, 4), "last": round(current_ms, 1)}

    serialized = json.dumps({"apps": apps_map}, ensure_ascii=False, separators=(",", ":"))
    fd, tmp = tempfile.mkstemp(prefix=".usage.", dir=picker_state_dir)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            handle.write(serialized + "\n")
        os.replace(tmp, usage_file)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


def sort_and_filter_apps(
    apps: Iterable[Mapping[str, Any]],
    *,
    query: str = "",
    scope: str = "apps",
    ranks: Mapping[str, float] | None = None,
    pins: Iterable[str] = (),
) -> tuple[list[dict[str, Any]], bool]:
    """Return `(ordered_apps, used_game_fallback)`."""
    rank_map = ranks or {}
    pin_list = list(pins)
    pin_index = {pid: idx for idx, pid in enumerate(pin_list)}
    fav_index = {fid: idx for idx, fid in enumerate(DEFAULT_FAVORITE_HINTS)}
    has_user_signal = bool(rank_map) or bool(pin_index)

    all_entries = [dict(app) for app in apps]
    scoped = (
        all_entries
        if scope == "all"
        else [app for app in all_entries if not app.get("is_game", False)]
    )
    if not scoped and all_entries:
        scoped = all_entries

    def idle_key(app: Mapping[str, Any]) -> tuple[int, float, int, str, str]:
        aid = str(app.get("id", ""))
        aid_low = aid.casefold()
        pinned_rank = pin_index.get(aid, 9999)
        usage = float(rank_map.get(aid, 0.0))
        default_seed = 9999
        if not has_user_signal:
            for hint, idx in fav_index.items():
                if hint == aid_low or hint in aid_low:
                    default_seed = idx
                    break
        bucket = 0 if pinned_rank < 9999 else (1 if usage > 0.05 else (2 if default_seed < 9999 else 3))
        return (
            bucket,
            float(pinned_rank) if bucket == 0 else -usage,
            default_seed,
            str(app.get("name", "")).casefold(),
            aid_low,
        )

    if not query.strip():
        scoped.sort(key=idle_key)
        return scoped, False

    def run_query(pool: list[dict[str, Any]]) -> list[dict[str, Any]]:
        scored: list[tuple[float, dict[str, Any]]] = []
        for app in pool:
            base = best_query_score(query, app)
            if base is None:
                continue
            aid = str(app.get("id", ""))
            bonus = min(140.0, float(rank_map.get(aid, 0.0)) * 22.0) + (45.0 if aid in pin_index else 0.0)
            scored.append((base + bonus, app))
        scored.sort(key=lambda item: (-item[0], str(item[1].get("name", "")).casefold(), str(item[1].get("id", ""))))
        return [app for _, app in scored]

    matches = run_query(scoped)
    if matches or scope == "all":
        return matches, False

    # Smart game fallback: if 0 regular apps match an explicit query, search games too
    fallback_matches = run_query(all_entries)
    return fallback_matches, bool(fallback_matches)


def build_launch_argv(
    entry: Mapping[str, Any], *, which: Callable[[str], str | None] = shutil.which
) -> list[str]:
    if which("uwsm") is not None:
        return ["uwsm", "app", "--", "gio", "launch", str(entry["path"])]
    return ["gio", "launch", str(entry["path"])]


class Spring1D:
    """Critically damped analytical 1D spring — immune to 55Hz key-repeat phase snapping."""

    def __init__(self, omega: float = SPRING_OMEGA) -> None:
        self.omega = omega
        self.position = 0.0
        self.velocity = 0.0

    def impulse(self, delta: float, clamp: float = MAX_VISUAL_OFFSET) -> None:
        self.position = max(-clamp, min(clamp, self.position + delta))

    def step(self, dt: float) -> bool:
        if dt <= 0.0:
            return self.settled()
        dt = min(dt, 0.064)
        w = self.omega
        x0 = self.position
        v0 = self.velocity
        exp_term = math.exp(-w * dt)
        c1 = x0
        c2 = v0 + w * x0
        self.position = (c1 + c2 * dt) * exp_term
        self.velocity = (c2 - w * (c1 + c2 * dt)) * exp_term
        if self.settled():
            self.position = 0.0
            self.velocity = 0.0
            return True
        return False

    def settled(self) -> bool:
        return abs(self.position) < 0.0025 and abs(self.velocity) < 0.015


# Local monochrome emblems are optional; fall back to the real XDG icons.
class IconResolver:
    def __init__(self) -> None:
        self._pixmap_cache: dict[str, QPixmap] = {}

    @staticmethod
    def ensure_qt_theme() -> None:
        current = QIcon.themeName()
        search_dirs = [Path(d).expanduser() for d in QIcon.themeSearchPaths() if not d.startswith(":")]
        extra = tide.data_dir().parent / "icons"
        if extra.is_dir() and str(extra) not in QIcon.themeSearchPaths():
            QIcon.setThemeSearchPaths([str(extra), *QIcon.themeSearchPaths()])
            search_dirs.insert(0, extra)

        def has_theme(name: str) -> bool:
            return bool(name) and any((d / name / "index.theme").is_file() for d in search_dirs)

        if not has_theme(current):
            for cand in FALLBACK_ICON_THEMES:
                if has_theme(cand):
                    QIcon.setThemeName(cand)
                    break
        if not QIcon.fallbackThemeName():
            QIcon.setFallbackThemeName("hicolor")

    def clear(self) -> None:
        self._pixmap_cache.clear()

    def pixmap(self, app: Mapping[str, Any], style: QStyle | None = None) -> QPixmap:
        app_id = str(app.get("id", ""))
        cached = self._pixmap_cache.get(app_id)
        if cached is not None:
            return cached

        icon_value = str(app.get("icon", "application-x-executable"))
        pm = QPixmap()

        if app_id and Path(app_id).name == app_id:
            mark = tide.data_dir() / "marks" / f"{app_id}.png"
            if mark.is_file():
                pm = QPixmap(str(mark))

        direct = Path(icon_value).expanduser()
        if pm.isNull() and direct.is_absolute() and direct.is_file():
            ic = QIcon(str(direct))
            pm = ic.pixmap(QSize(ICON_RENDER_PX, ICON_RENDER_PX))
            if pm.isNull():
                pm = QPixmap(str(direct))

        if pm.isNull():
            theme_ic = QIcon.fromTheme(icon_value)
            if not theme_ic.isNull():
                pm = theme_ic.pixmap(QSize(ICON_RENDER_PX, ICON_RENDER_PX))

        # A tray-size icon is visibly blurred beside the headline. Probe the
        # requested basename only, never walk every installed theme on input.
        if pm.width() < 96 and icon_value and Path(icon_value).name == icon_value:
            for base in (tide.data_dir().parent, Path("/usr/local/share"), Path("/usr/share")):
                roots = (base / "icons/hicolor", base / "pixmaps")
                candidates = [roots[0] / "scalable/apps" / f"{icon_value}.svg"]
                candidates.extend(roots[0] / f"{size}x{size}/apps" / f"{icon_value}.png"
                                  for size in (256, 512, 192, 128, 96, 64, 48, 32))
                candidates.extend(roots[1] / (icon_value + ext) for ext in PIXMAP_EXTENSIONS)
                for path in candidates:
                    if path.is_file():
                        other = QIcon(str(path)).pixmap(ICON_RENDER_PX, ICON_RENDER_PX)
                        if other.width() > pm.width():
                            pm = other
                            break
                if pm.width() >= 96:
                    break

        if pm.isNull() and style is not None:
            pm = style.standardIcon(QStyle.StandardPixmap.SP_ComputerIcon).pixmap(
                QSize(ICON_RENDER_PX, ICON_RENDER_PX)
            )

        self._pixmap_cache[app_id] = pm
        return pm


# ── Unix Socket Command Server ────────────────────────────────────────────────
class CommandServer(threading.Thread):
    def __init__(self, sock_path: Path, signal: Signal) -> None:
        super().__init__(daemon=True)
        self.sock_path = sock_path
        self.signal = signal
        self.server: socket.socket | None = None

    def run(self) -> None:
        self.sock_path.parent.mkdir(parents=True, exist_ok=True)
        try:
            self.sock_path.unlink()
        except FileNotFoundError:
            pass

        self.server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.server.bind(str(self.sock_path))
        os.chmod(self.sock_path, 0o600)
        self.server.listen(4)

        while True:
            try:
                connection, _ = self.server.accept()
            except OSError:
                return
            with connection:
                try:
                    command = connection.recv(128).decode("utf-8", "replace").strip()
                except OSError:
                    continue
                if command:
                    self.signal.emit(command)


def desktop_is_clear(monitor: Mapping[str, Any], clients: list[dict[str, Any]] | None) -> bool:
    """Use the live wallpaper only when the focused workspace is known to be empty."""
    active = monitor.get("activeWorkspace")
    if clients is None or not isinstance(active, dict) or active.get("id") is None:
        return False
    visible = {active["id"]}
    special = monitor.get("specialWorkspace")
    if isinstance(special, dict) and special.get("id"):
        visible.add(special["id"])
    for client in clients:
        if client.get("hidden") or not client.get("mapped", True):
            continue
        if client.get("pinned") and client.get("monitor") == monitor.get("id"):
            return False
        workspace = client.get("workspace")
        if isinstance(workspace, dict) and workspace.get("id") in visible:
            return False
    return True


class PickerWindow(QOpenGLWindow):
    command_signal = Signal(str)

    def __init__(
        self,
        application: QApplication,
        *,
        cache_file: Path | None = None,
        reduced_motion: bool = False,
    ) -> None:
        super().__init__()
        self.setFlags(Qt.WindowType.Tool | Qt.WindowType.FramelessWindowHint | Qt.WindowType.WindowStaysOnTopHint)
        self.application = application
        self.setObjectName("q-app-picker")
        self.setTitle("q-app-picker")
        fmt = QSurfaceFormat()
        fmt.setRenderableType(QSurfaceFormat.RenderableType.OpenGL)
        fmt.setVersion(3, 3)
        fmt.setProfile(QSurfaceFormat.OpenGLContextProfile.CoreProfile)
        fmt.setAlphaBufferSize(8)
        fmt.setDepthBufferSize(0)
        fmt.setStencilBufferSize(0)
        self.setFormat(fmt)
        self.resize(WINDOW_WIDTH, WINDOW_HEIGHT)
        self.renderer: tide.Renderer | None = None
        self.painted: list[tide.Row] = []
        self.painted_scope = QRectF()
        self.desktop = False

        self.cache_file = cache_file or (runtime_dir() / "apps.json")
        self.open_flag = runtime_dir() / "rift.open"
        self.picker_state = state_dir()
        self.reduced_motion = reduced_motion or (
            os.environ.get("APP_PICKER_REDUCED_MOTION") == "1"
            or os.environ.get("QT_ENABLE_ANIMATIONS") == "0"
        )

        self.icons = IconResolver()
        self.apps: list[dict[str, Any]] = []
        self.filtered: list[dict[str, Any]] = []
        self.ranks: dict[str, float] = {}
        self.pins: list[str] = []
        self.running_workspaces: dict[str, str] = {}
        self.used_game_fallback = False

        self.scope = "apps"
        self.query = ""
        self.selected = 0

        self.spring = Spring1D(SPRING_OMEGA)
        self.enter_started: float | None = None
        self.close_started: float | None = None
        self.last_tick_at = 0.0
        self.running = False
        self.focused_since_show = False
        self.timer = QTimer(self)
        self.timer.setTimerType(Qt.TimerType.PreciseTimer)
        self.timer.setInterval(16)
        self.timer.timeout.connect(self.animate)
        self.command_signal.connect(self.handle_command)
        application.screenRemoved.connect(self._screen_removed)

    def _screen_removed(self, screen: Any) -> None:
        if self.running and self.screen() == screen:
            self.hide_picker()

    def refresh_running_clients(self) -> list[dict[str, Any]] | None:
        self.running_workspaces.clear()
        if os.environ.get("QT_QPA_PLATFORM") == "offscreen" or os.environ.get("APP_PICKER_NO_HYPRCTL") == "1":
            return None
        try:
            result = subprocess.run(
                ["hyprctl", "clients", "-j"],
                check=False,
                capture_output=True,
                text=True,
                timeout=0.6,
            )
            clients = json.loads(result.stdout) if result.returncode == 0 else None
            if not isinstance(clients, list) or not all(isinstance(c, dict) for c in clients):
                return None
            for client in clients:
                cls = str(client.get("class") or client.get("initialClass") or "").strip().casefold()
                ws = client.get("workspace")
                ws_name = str(ws.get("name", "")) if isinstance(ws, dict) else ""
                if cls and ws_name and not ws_name.startswith("special:"):
                    self.running_workspaces.setdefault(cls, ws_name)
            return clients
        except (OSError, subprocess.TimeoutExpired, json.JSONDecodeError):
            return None

    def workspace_for_app(self, app: Mapping[str, Any]) -> str | None:
        if not self.running_workspaces:
            return None
        candidates = [
            str(app.get("wm_class", "")).casefold(),
            str(app.get("id", "")).casefold(),
            str(app.get("id", "")).casefold().rsplit("/", 1)[-1],
            str(app.get("id", "")).casefold().rsplit(".", 1)[-1],
        ]
        for key in candidates:
            if key and key in self.running_workspaces:
                return self.running_workspaces[key]
        return None

    def place_on_focused_output(self, clients: list[dict[str, Any]] | None) -> None:
        screen = self.application.primaryScreen()
        self.desktop = False
        if os.environ.get("QT_QPA_PLATFORM") != "offscreen" and os.environ.get("APP_PICKER_NO_HYPRCTL") != "1":
            try:
                result = subprocess.run(["hyprctl", "monitors", "-j"], check=True, capture_output=True,
                                        text=True, timeout=.6)
                monitor = next((m for m in json.loads(result.stdout) if isinstance(m, dict) and m.get("focused")), None)
                if monitor:
                    screen = next((s for s in self.application.screens() if s.name() == monitor["name"]), screen)
                    self.desktop = desktop_is_clear(monitor, clients)
            except (OSError, subprocess.SubprocessError, json.JSONDecodeError, KeyError, TypeError):
                pass
        if screen is not None:
            self.setScreen(screen)
            # QScreen reports logical pixels (including rotation and fractional scaling).
            self.setGeometry(screen.geometry())

    def load_apps(self) -> None:
        try:
            payload = json.loads(self.cache_file.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError):
            payload = {}

        raw_list = payload.get("apps", []) if isinstance(payload, dict) else []
        self.apps = []
        for app in raw_list:
            if not isinstance(app, dict):
                continue
            name = app.get("name")
            app_id = app.get("id")
            path = app.get("path")
            if isinstance(name, str) and isinstance(app_id, str) and isinstance(path, str):
                self.apps.append({
                    "name": name,
                    "id": app_id,
                    "path": path,
                    "icon": str(app.get("icon") or "application-x-executable"),
                    "generic_name": str(app.get("generic_name") or ""),
                    "keywords": list(app.get("keywords") or []),
                    "categories": list(app.get("categories") or []),
                    "wm_class": str(app.get("wm_class") or ""),
                    "is_game": bool(app.get("is_game", False)),
                })

        self.ranks, self.pins = load_usage_and_pins(self.picker_state, quickshell_state_roots())
        self.icons.clear()
        if self.renderer is not None:
            self.renderer.rows.clear()
        self.rebuild_filter(preserve_selection=False)

    def rebuild_filter(self, *, preserve_selection: bool = True) -> None:
        previous_id = ""
        if preserve_selection and self.filtered and 0 <= self.selected < len(self.filtered):
            previous_id = str(self.filtered[self.selected]["id"])

        self.filtered, self.used_game_fallback = sort_and_filter_apps(
            self.apps,
            query=self.query,
            scope=self.scope,
            ranks=self.ranks,
            pins=self.pins,
        )
        if previous_id:
            preserved = next(
                (idx for idx, app in enumerate(self.filtered) if app["id"] == previous_id),
                None,
            )
            self.selected = preserved if preserved is not None else 0
        else:
            self.selected = 0

        # Search can change every index, including the row under the pointer.
        self.spring = Spring1D()
        self.painted.clear()
        self.painted_scope = QRectF()
        self.update()

    def update_query(self, query: str) -> None:
        if query != self.query:
            self.query = query
            self.rebuild_filter()

    def toggle_scope(self) -> None:
        self.scope = "all" if self.scope == "apps" else "apps"
        self.rebuild_filter()

    def show_picker(self) -> None:
        self.scope = "apps"
        self.query = ""
        self.place_on_focused_output(self.refresh_running_clients())
        self.load_apps()
        self.enter_started = None  # Start at the first drawable frame, after shader compilation.
        self.close_started = None
        self.last_tick_at = time.monotonic()
        self.running = True
        self.show()
        self.requestActivate()
        self.open_flag.parent.mkdir(parents=True, exist_ok=True)
        self.open_flag.write_text("1\n", encoding="utf-8")
        if not self.reduced_motion:
            self.timer.start()
        self.update()

    def hide_picker(self) -> None:
        self.running = False
        self.focused_since_show = False
        self.close_started = None
        self.timer.stop()
        self.hide()
        self.open_flag.unlink(missing_ok=True)

    def close_picker(self) -> None:
        if not self.running or self.close_started is not None:
            return
        if self.reduced_motion or self.enter_started is None:
            self.hide_picker()
        else:
            self.close_started = time.monotonic()

    def toggle_picker(self) -> None:
        if not self.running or self.close_started is not None:
            self.show_picker()
        else:
            self.close_picker()

    def step(self, direction: int) -> None:
        count = len(self.filtered)
        if count <= 1 or direction == 0:
            return
        self.selected = (self.selected + direction) % count
        if not self.reduced_motion:
            self.spring.impulse(-float(direction))
        self.update()

    def jump(self, target_index: int) -> None:
        if self.filtered:
            clamped = max(0, min(len(self.filtered) - 1, target_index))
            self.step(clamped - self.selected)

    def launch_selected(self) -> None:
        if not self.filtered:
            return
        chosen = self.filtered[self.selected]
        app_id = str(chosen["id"])
        argv = build_launch_argv(chosen)
        started, _ = QProcess.startDetached(argv[0], argv[1:])
        if not started:
            return
        self.hide_picker()
        try:
            record_app_launch(app_id, self.picker_state)
        except OSError:
            pass

    def handle_command(self, command: str) -> None:
        if command == "toggle":
            self.toggle_picker()
        elif command == "open":
            self.show_picker()
        elif command == "close":
            self.close_picker()
        elif command == "quit":
            self.hide_picker()
            self.application.quit()

    def animate(self) -> None:
        now = time.monotonic()
        if self.close_started is not None and now - self.close_started >= CLOSE_SECONDS:
            self.hide_picker()
            return
        if not self.isExposed():
            return
        if not self.spring.settled():
            self.spring.step(now - self.last_tick_at)
        self.last_tick_at = now
        self.update()

    def initializeGL(self) -> None:
        # Qt can create its EGL context surfaceless first. NVIDIA then keeps
        # GL_NONE as the default read/draw buffer even after mapping the window.
        tide.gl.glDrawBuffer(tide.gl.GL_BACK)
        tide.gl.glReadBuffer(tide.gl.GL_BACK)
        self.renderer = tide.Renderer()

    def paintGL(self) -> None:
        if self.running and self.renderer is not None:
            now = time.monotonic()
            if self.enter_started is None:
                self.enter_started = now
            # Closing mid-entry must retract from the current extent, not keep expanding.
            opening = ((self.close_started or now) - self.enter_started) / OPEN_SECONDS
            closing = (now - self.close_started) / CLOSE_SECONDS if self.close_started is not None else -1.
            motion = tide.Motion(now % 8., opening, closing, self.spring.position,
                                 min(1., abs(self.spring.velocity) / 8.))
            if self.reduced_motion:
                motion = tide.Motion(0., 1., -1., 0., 0.)
            self.render_scene(self.renderer, motion)

    def render_scene(self, renderer: tide.Renderer, motion: tide.Motion, *, dark_backdrop: bool = False) -> None:
        self.painted = motion.rows(len(self.filtered), self.selected)
        self.painted_scope = motion.scope_rect()
        entries = {row.index: (self.filtered[row.index]["id"], self.filtered[row.index]["name"])
                   for row in self.painted}
        running = {i for i in entries if self.workspace_for_app(self.filtered[i]) is not None}
        ratio = self.devicePixelRatio()
        renderer.draw(round(self.width() * ratio), round(self.height() * ratio), motion, self.painted,
                      self.caption(), entries, lambda i: self.icons.pixmap(self.filtered[i], self.application.style()),
                      running, desktop=self.desktop, dark_backdrop=dark_backdrop)

    def caption(self) -> tide.Caption:
        scope = "ВСЕ" if self.scope == "all" else "ПРИЛОЖЕНИЯ"
        if self.used_game_fallback:
            scope = "ИГРЫ"
        if not self.filtered:
            return tide.Caption(scope, "Ничего не найдено", self.query, "Esc — очистить" if self.query else "")
        index = self.painted[-1].index if self.painted else self.selected
        app = self.filtered[index]
        detail = []
        if self.query or self.scope == "all":
            detail.append(f"{index + 1} / {len(self.filtered)}")
        workspace = self.workspace_for_app(app)
        if workspace:
            detail.append(f"WS {workspace}")
        if app["id"] in self.pins:
            detail.append("Закреплено")
        if app["is_game"] and not self.used_game_fallback:
            detail.append("Игра")
        if self.query:
            detail.append(app["id"])
        return tide.Caption(scope, app["name"], self.query, "  ·  ".join(detail))

    # ── Keyboard & Pointer Interaction ────────────────────────────────────────
    def keyPressEvent(self, event: Any) -> None:
        if not self.running or self.close_started is not None:
            return
        key = event.key()
        mods = event.modifiers()

        if key in (Qt.Key.Key_Left, Qt.Key.Key_Up) or key == Qt.Key.Key_Backtab:
            self.step(-1)
        elif key in (Qt.Key.Key_Right, Qt.Key.Key_Down):
            self.step(1)
        elif key == Qt.Key.Key_Tab:
            if mods & Qt.KeyboardModifier.ShiftModifier:
                self.step(-1)
            else:
                self.toggle_scope()
        elif key == Qt.Key.Key_Home:
            self.jump(0)
        elif key == Qt.Key.Key_End:
            self.jump(max(0, len(self.filtered) - 1))
        elif key in (Qt.Key.Key_Return, Qt.Key.Key_Enter):
            self.launch_selected()
        elif key == Qt.Key.Key_Escape:
            if self.query:
                self.update_query("")
            else:
                self.close_picker()
        elif key == Qt.Key.Key_Backspace:
            if mods & Qt.KeyboardModifier.ControlModifier:
                self.update_query("")
            else:
                self.update_query(self.query[:-1])
        elif (mods & Qt.KeyboardModifier.ControlModifier) and key == Qt.Key.Key_U:
            self.update_query("")
        else:
            text = event.text()
            if not (mods & (Qt.KeyboardModifier.ControlModifier | Qt.KeyboardModifier.AltModifier)):
                if is_query_char(text):
                    self.update_query(self.query + text)
        event.accept()

    def wheelEvent(self, event: Any) -> None:
        if not self.running or self.close_started is not None:
            return
        delta = event.angleDelta().y() or event.angleDelta().x()
        if delta > 0:
            self.step(-1)
        elif delta < 0:
            self.step(1)
        event.accept()

    def mousePressEvent(self, event: Any) -> None:
        if not self.running or self.close_started is not None or event.button() != Qt.MouseButton.LeftButton:
            return
        scale, x, y = tide.layout(self.width(), self.height())
        point = (event.position() - QPointF(x, y)) / scale
        if self.painted_scope.contains(point):
            self.toggle_scope()
        else:
            for row in reversed(self.painted):
                if not row.contains(point):
                    continue
                if row.index == self.selected and row is self.painted[-1]:
                    self.launch_selected()
                elif row.index != self.selected:
                    # Input may have advanced the target since the last paint.
                    delta = row.distance
                    if (self.selected + delta) % len(self.filtered) != row.index:
                        delta = row.index - self.selected
                    self.step(delta)
                break
            else:
                self.close_picker()
        event.accept()

    def focusInEvent(self, event: Any) -> None:
        self.focused_since_show = self.running
        super().focusInEvent(event)

    def focusOutEvent(self, event: Any) -> None:
        # A hide followed immediately by another toggle can deliver the previous
        # Wayland surface's focus-out after the new show, before its focus-in.
        if self.focused_since_show:
            self.hide_picker()
        super().focusOutEvent(event)


def render_offscreen_png(
    output_path: Path,
    *,
    cache_file: Path | None = None,
    query: str = "",
    select: int = 0,
    scope: str = "apps",
    reduced_motion: bool = True,
    dark_backdrop: bool = False,
) -> None:
    application = QApplication.instance() or QApplication([sys.argv[0]])
    IconResolver.ensure_qt_theme()
    window = PickerWindow(application, cache_file=cache_file, reduced_motion=reduced_motion)
    window.load_apps()
    window.scope = scope
    window.query = query
    window.rebuild_filter(preserve_selection=False)
    if window.filtered:
        window.selected = max(0, min(len(window.filtered) - 1, select))
    with tide.offscreen(WINDOW_WIDTH, WINDOW_HEIGHT) as renderer:
        window.render_scene(renderer, tide.Motion(0., 1., -1., 0., 0.), dark_backdrop=dark_backdrop)
        image = tide.read_frame(WINDOW_WIDTH, WINDOW_HEIGHT)

    output_path.parent.mkdir(parents=True, exist_ok=True)
    if not image.save(str(output_path)):
        raise RuntimeError(f"failed to save offscreen frame to {output_path}")


def build_arg_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--start-visible", action="store_true", help="open immediately on startup")
    parser.add_argument("--daemon", action="store_true", help="run resident socket server hidden")
    parser.add_argument("--render", metavar="PNG", help="render one frame offscreen and exit")
    parser.add_argument("--dark-backdrop", action="store_true", help="composite --render onto #21252b dark stage")
    parser.add_argument("--cache", metavar="JSON", help="override apps.json cache path")
    parser.add_argument("--query", default="", help="initial search query for --render")
    parser.add_argument("--select", type=int, default=0, help="selected index for --render")
    parser.add_argument("--scope", choices=("apps", "all"), default="apps", help="initial scope")
    parser.add_argument("--reduced-motion", action="store_true", help="disable continuous motion")
    return parser


def main(argv: list[str] | None = None) -> int:
    args = build_arg_parser().parse_args(argv)
    cache_override = Path(args.cache).expanduser() if args.cache else None

    if args.render:
        render_offscreen_png(
            Path(args.render).expanduser(),
            cache_file=cache_override,
            query=args.query,
            select=args.select,
            scope=args.scope,
            reduced_motion=True,
            dark_backdrop=args.dark_backdrop,
        )
        return 0

    application = QApplication(sys.argv[:1])
    application.setApplicationName("q-app-picker")
    application.setApplicationDisplayName("q-app-picker")
    application.setDesktopFileName("q-app-picker")
    application.setQuitOnLastWindowClosed(False)
    IconResolver.ensure_qt_theme()

    window = PickerWindow(
        application,
        cache_file=cache_override,
        reduced_motion=args.reduced_motion,
    )
    sock = runtime_dir() / "rift.sock"
    server = CommandServer(sock, window.command_signal)
    server.start()

    if args.start_visible and not args.daemon:
        QTimer.singleShot(0, window.show_picker)

    exit_code = application.exec()
    for cleanup_target in (sock, window.open_flag):
        try:
            cleanup_target.unlink()
        except FileNotFoundError:
            pass
    return exit_code


if __name__ == "__main__":
    raise SystemExit(main())
