#!/usr/bin/env python3
"""Aurora Stage Deck — resident Wayland app picker overlay for Hyprland (Super+D).

Visual DNA:
- Tern `dark-ember` graphite glass stage (#14171e @ 96% alpha — zero background text bleed)
- Top-lit 1.2px optical rim (Ember #ff8f71 -> subtle white specular -> Carly Violet #7b5cff)
- Clipped bottom `ChromaticRimAurora` (Ember -> Violet -> Cyan, strictly masked to lower 32%)
- Normalized 7-card symmetric cascade with concentric squircle icon wells (taming mixed icons)
- Always-visible hero title with `TextDecodeWave` glyph reveal + running Hyprland WS telemetry
- Bi-directional RU<->EN keyboard layout search, frecency + Quickshell pins seed, UWSM launch
"""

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

from PySide6.QtCore import QPointF, QRectF, QSize, Qt, QTimer, Signal
from PySide6.QtGui import (
    QColor,
    QFont,
    QFontDatabase,
    QIcon,
    QImage,
    QLinearGradient,
    QPainter,
    QPainterPath,
    QPen,
    QPixmap,
    QRadialGradient,
)
from PySide6.QtWidgets import QApplication, QStyle, QWidget


# ── Geometry & Motion Constants ───────────────────────────────────────────────
WINDOW_WIDTH = 920
WINDOW_HEIGHT = 360
STAGE_WIDTH = 820.0
STAGE_HEIGHT = 290.0
STAGE_RADIUS = 28.0

CARD_BASE_W = 114.0
CARD_BASE_H = 128.0
CARD_BASE_R = 20.0
CARD_STEP_X = 96.0
ICON_WELL_SIZE = 64.0
ICON_WELL_RADIUS = 14.0
ICON_RENDER_PX = 128
VISIBLE_RADIUS = 3

SPRING_OMEGA = 26.0
MAX_VISUAL_OFFSET = 3.25
OPEN_MS = 220.0
DECODE_MS = 145.0
IDLE_SLEEP_SEC = 2.4
HALF_LIFE_MS = 7.0 * 24.0 * 3600.0 * 1000.0

# ── Tern `dark-ember` & Carly Horizon Palette ─────────────────────────────────
C_STAGE_FILL = QColor(20, 23, 30, 244)
C_CARD_ACTIVE = QColor("#2c313a")
C_CARD_IDLE = QColor("#21252d")
C_ICON_WELL = QColor(20, 23, 29, 210)
C_INK_BRIGHT = QColor("#f5f6fa")
C_INK = QColor("#dcdfe4")
C_MUTED = QColor("#abb2bf")
C_DIM = QColor("#7f8796")
C_EMBER = QColor("#ff8f71")
C_VIOLET = QColor("#7b5cff")
C_CYAN = QColor("#4bc8d7")
C_GREEN = QColor("#93ce70")
C_YELLOW = QColor("#f2c36a")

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
DECODE_GLYPHS = "▪▫·×+÷=≡#"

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


def decode_wave_text(target: str, progress: float) -> str:
    """Deterministic left-to-right TextDecodeWave glyph reveal."""
    if not target or progress >= 0.999:
        return target
    p = max(0.0, min(1.0, progress))
    n = len(target)
    locked = int(p * n)
    out: list[str] = []
    for idx, ch in enumerate(target):
        if ch == " " or idx < locked:
            out.append(ch)
        elif idx <= locked + 2:
            glyph_i = (ord(ch) + idx + int(p * 17.0)) % len(DECODE_GLYPHS)
            out.append(DECODE_GLYPHS[glyph_i])
        else:
            out.append(ch)
    return "".join(out)


# ── Icon Resolution & Dominant Tint Extraction ────────────────────────────────
class IconResolver:
    def __init__(self) -> None:
        self._pixmap_cache: dict[str, QPixmap] = {}
        self._tint_cache: dict[str, QColor] = {}
        self._file_index: dict[str, Path] = {}
        self._indexed = False

    def _build_index(self) -> None:
        if self._indexed:
            return
        self._indexed = True
        icon_roots = (
            Path.home() / ".local/share/icons",
            Path("/usr/local/share/icons"),
            Path("/usr/share/icons"),
        )
        preferred_Numeric = ("scalable", "256x256", "128x128", "96x96", "64x64", "48x48", "apps")
        for root in icon_roots:
            for theme in FALLBACK_ICON_THEMES:
                tdir = root / theme
                if not tdir.is_dir():
                    continue
                for ext in ("*.svg", "*.png"):
                    try:
                        files = list(tdir.rglob(ext))
                    except OSError:
                        continue
                    for fpath in files:
                        stem = fpath.stem
                        prev = self._file_index.get(stem)
                        p_str = fpath.as_posix()
                        if "symbolic" in p_str:
                            continue
                        if prev is None:
                            self._file_index[stem] = fpath
                        elif any(sz in p_str for sz in preferred_Numeric) and (
                            "16x16" in prev.as_posix() or "22x22" in prev.as_posix()
                        ):
                            self._file_index[stem] = fpath

        for pdir in (
            Path.home() / ".local/share/pixmaps",
            Path("/usr/local/share/pixmaps"),
            Path("/usr/share/pixmaps"),
        ):
            if not pdir.is_dir():
                continue
            try:
                for item in pdir.iterdir():
                    if item.is_file() and item.suffix.lower() in PIXMAP_EXTENSIONS:
                        self._file_index.setdefault(item.stem, item)
            except OSError:
                continue

    @staticmethod
    def ensure_qt_theme() -> None:
        current = QIcon.themeName()
        search_dirs = [Path(d).expanduser() for d in QIcon.themeSearchPaths() if not d.startswith(":")]
        extra = Path.home() / ".local/share/icons"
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
        self._tint_cache.clear()

    def pixmap(self, app: Mapping[str, Any], style: QStyle | None = None) -> QPixmap:
        app_id = str(app.get("id", ""))
        cached = self._pixmap_cache.get(app_id)
        if cached is not None:
            return cached

        icon_value = str(app.get("icon", "application-x-executable"))
        pm = QPixmap()

        direct = Path(icon_value).expanduser()
        if direct.is_file():
            ic = QIcon(str(direct))
            pm = ic.pixmap(QSize(ICON_RENDER_PX, ICON_RENDER_PX))
            if pm.isNull():
                pm = QPixmap(str(direct))

        if pm.isNull():
            theme_ic = QIcon.fromTheme(icon_value)
            if not theme_ic.isNull():
                pm = theme_ic.pixmap(QSize(ICON_RENDER_PX, ICON_RENDER_PX))

        if pm.isNull():
            self._build_index()
            hit = self._file_index.get(icon_value) or self._file_index.get(icon_value.casefold())
            if hit is not None:
                ic = QIcon(str(hit))
                pm = ic.pixmap(QSize(ICON_RENDER_PX, ICON_RENDER_PX))
                if pm.isNull():
                    pm = QPixmap(str(hit))

        if pm.isNull() and style is not None:
            pm = style.standardIcon(QStyle.StandardPixmap.SP_ComputerIcon).pixmap(
                QSize(ICON_RENDER_PX, ICON_RENDER_PX)
            )

        self._pixmap_cache[app_id] = pm
        return pm

    def dominant_tint(self, app: Mapping[str, Any], pm: QPixmap) -> QColor:
        app_id = str(app.get("id", ""))
        cached = self._tint_cache.get(app_id)
        if cached is not None:
            return cached
        if pm.isNull():
            self._tint_cache[app_id] = C_EMBER
            return C_EMBER

        small = pm.toImage().scaled(16, 16, Qt.AspectRatioMode.IgnoreAspectRatio, Qt.TransformationMode.FastTransformation)
        r_sum = g_sum = b_sum = w_sum = 0.0
        for y in range(small.height()):
            for x in range(small.width()):
                c = small.pixelColor(x, y)
                if c.alpha() < 64:
                    continue
                sat_weight = 0.35 + c.hsvSaturationF()
                w = (c.alpha() / 255.0) * sat_weight
                r_sum += c.red() * w
                g_sum += c.green() * w
                b_sum += c.blue() * w
                w_sum += w
        if w_sum <= 0.01:
            tint = C_EMBER
        else:
            tint = QColor(int(r_sum / w_sum), int(g_sum / w_sum), int(b_sum / w_sum))
        self._tint_cache[app_id] = tint
        return tint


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


# ── Main Aurora Stage Deck Window & Painter ───────────────────────────────────
class PickerWindow(QWidget):
    command_signal = Signal(str)

    def __init__(
        self,
        application: QApplication,
        *,
        cache_file: Path | None = None,
        reduced_motion: bool = False,
    ) -> None:
        flags = (
            Qt.WindowType.Tool
            | Qt.WindowType.FramelessWindowHint
            | Qt.WindowType.WindowStaysOnTopHint
        )
        super().__init__(None, flags)
        self.application = application
        self.setObjectName("q-app-picker")
        self.setWindowTitle("q-app-picker")
        self.setAttribute(Qt.WidgetAttribute.WA_TranslucentBackground, True)
        self.setAttribute(Qt.WidgetAttribute.WA_NoSystemBackground, True)
        self.setAutoFillBackground(False)
        self.setFocusPolicy(Qt.FocusPolicy.StrongFocus)
        self.setMouseTracking(True)
        self.resize(WINDOW_WIDTH, WINDOW_HEIGHT)

        self.cache_file = cache_file or (runtime_dir() / "apps.json")
        self.open_flag = runtime_dir() / "open"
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
        self.aurora_energy = 0.55
        self.aurora_target = 0.55
        self.enter_started = 0.0
        self.decode_started = 0.0
        self.last_input_at = 0.0
        self.last_tick_at = 0.0
        self.ambient_origin = time.monotonic()
        self.running = False

        self._font_families = set(QFontDatabase.families())
        self.timer = QTimer(self)
        self.timer.setInterval(16)
        self.timer.timeout.connect(self.animate)
        self.command_signal.connect(self.handle_command)

    def _font(self, candidates: tuple[str, ...], px: int, weight: QFont.Weight = QFont.Weight.Normal) -> QFont:
        chosen = next((c for c in candidates if c in self._font_families), "monospace")
        font = QFont(chosen)
        font.setPixelSize(px)
        font.setWeight(weight)
        return font

    def stage_rect(self) -> QRectF:
        x = (self.width() - STAGE_WIDTH) / 2.0
        y = (self.height() - STAGE_HEIGHT) / 2.0
        return QRectF(x, y, STAGE_WIDTH, STAGE_HEIGHT)

    def focused_geometry(self) -> QRectF:
        if os.environ.get("QT_QPA_PLATFORM") != "offscreen":
            try:
                result = subprocess.run(
                    ["hyprctl", "monitors", "-j"],
                    check=False,
                    capture_output=True,
                    text=True,
                    timeout=0.8,
                )
                monitors = json.loads(result.stdout) if result.returncode == 0 else []
                for monitor in monitors:
                    if monitor.get("focused"):
                        return QRectF(
                            float(monitor.get("x", 0)),
                            float(monitor.get("y", 0)),
                            float(monitor.get("width", WINDOW_WIDTH)),
                            float(monitor.get("height", WINDOW_HEIGHT)),
                        )
            except (OSError, subprocess.TimeoutExpired, json.JSONDecodeError, TypeError, ValueError):
                pass

        screen = self.application.primaryScreen()
        if screen is not None:
            g = screen.geometry()
            return QRectF(float(g.x()), float(g.y()), float(g.width()), float(g.height()))
        return QRectF(0.0, 0.0, float(WINDOW_WIDTH), float(WINDOW_HEIGHT))

    def refresh_running_clients(self) -> None:
        self.running_workspaces.clear()
        if os.environ.get("QT_QPA_PLATFORM") == "offscreen" or os.environ.get("APP_PICKER_NO_HYPRCTL") == "1":
            return
        try:
            result = subprocess.run(
                ["hyprctl", "clients", "-j"],
                check=False,
                capture_output=True,
                text=True,
                timeout=0.6,
            )
            clients = json.loads(result.stdout) if result.returncode == 0 else []
            if not isinstance(clients, list):
                return
            for client in clients:
                if not isinstance(client, dict):
                    continue
                cls = str(client.get("class") or client.get("initialClass") or "").strip().casefold()
                ws = client.get("workspace")
                ws_name = str(ws.get("name", "")) if isinstance(ws, dict) else ""
                if cls and ws_name and not ws_name.startswith("special:"):
                    self.running_workspaces.setdefault(cls, ws_name)
        except (OSError, subprocess.TimeoutExpired, json.JSONDecodeError):
            pass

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

    def place_on_focused_output(self) -> None:
        geometry = self.focused_geometry()
        x = int(geometry.x() + (geometry.width() - self.width()) / 2.0)
        y = int(geometry.y() + (geometry.height() - self.height()) / 2.0)
        self.setGeometry(x, y, self.width(), self.height())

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

    def _wake_animation(self, energy_boost: float = 0.88, trigger_decode: bool = False) -> None:
        now = time.monotonic()
        self.last_input_at = now
        self.aurora_target = max(self.aurora_target, min(1.0, energy_boost))
        if trigger_decode:
            self.decode_started = now
        if self.running and not self.reduced_motion and not self.timer.isActive():
            self.last_tick_at = now
            self.timer.start()
        self.update()

    def update_query(self, query: str) -> None:
        if query == self.query:
            return
        prev_id = self.filtered[self.selected]["id"] if self.filtered and self.selected < len(self.filtered) else ""
        self.query = query
        self.rebuild_filter(preserve_selection=True)
        new_id = self.filtered[self.selected]["id"] if self.filtered and self.selected < len(self.filtered) else ""
        if not self.reduced_motion and prev_id != new_id:
            self.spring.impulse(0.45 if len(query) > 0 else -0.35)
        self._wake_animation(energy_boost=0.98, trigger_decode=(prev_id != new_id))

    def toggle_scope(self) -> None:
        self.scope = "all" if self.scope == "apps" else "apps"
        self.rebuild_filter(preserve_selection=True)
        if not self.reduced_motion:
            self.spring.impulse(0.35)
        self._wake_animation(energy_boost=0.92, trigger_decode=True)

    def show_picker(self) -> None:
        IconResolver.ensure_qt_theme()
        self.refresh_running_clients()
        self.load_apps()
        self.scope = "apps"
        self.query = ""
        self.rebuild_filter(preserve_selection=False)
        self.spring.position = 0.0
        self.spring.velocity = 0.0
        self.aurora_energy = 0.65
        self.aurora_target = 0.55

        now = time.monotonic()
        self.enter_started = now
        self.decode_started = now
        self.last_input_at = now
        self.last_tick_at = now
        self.ambient_origin = now
        self.running = True

        self.place_on_focused_output()
        self.show()
        self.raise_()
        self.activateWindow()
        self.setFocus(Qt.FocusReason.ActiveWindowFocusReason)
        self.open_flag.parent.mkdir(parents=True, exist_ok=True)
        self.open_flag.write_text("1\n", encoding="utf-8")
        if not self.reduced_motion:
            self.timer.start()
        self.update()

    def hide_picker(self) -> None:
        self.running = False
        self.timer.stop()
        self.hide()
        try:
            self.open_flag.unlink()
        except FileNotFoundError:
            pass

    def toggle_picker(self) -> None:
        if self.running:
            self.hide_picker()
        else:
            self.show_picker()

    def step(self, direction: int) -> None:
        count = len(self.filtered)
        if count <= 1 or direction == 0:
            return
        self.selected = (self.selected + direction) % count
        if not self.reduced_motion:
            self.spring.impulse(-float(direction))
        self._wake_animation(energy_boost=0.90, trigger_decode=True)

    def jump(self, target_index: int) -> None:
        if not self.filtered:
            return
        clamped = max(0, min(len(self.filtered) - 1, target_index))
        delta = clamped - self.selected
        if delta == 0:
            return
        self.selected = clamped
        if not self.reduced_motion:
            self.spring.impulse(-max(-2.5, min(2.5, float(delta))))
        self._wake_animation(energy_boost=0.90, trigger_decode=True)

    def launch_selected(self) -> None:
        if not self.filtered:
            return
        chosen = self.filtered[self.selected]
        app_id = str(chosen["id"])
        argv = build_launch_argv(chosen)
        self.hide_picker()
        try:
            record_app_launch(app_id, self.picker_state)
        except OSError:
            pass
        subprocess.Popen(
            argv,
            start_new_session=True,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )

    def handle_command(self, command: str) -> None:
        if command == "toggle":
            self.toggle_picker()
        elif command == "open":
            self.show_picker()
        elif command == "close":
            self.hide_picker()
        elif command == "quit":
            self.hide_picker()
            self.application.quit()

    def animate(self) -> None:
        if not self.running:
            self.timer.stop()
            return
        now = time.monotonic()
        dt = max(0.001, min(0.064, now - self.last_tick_at))
        self.last_tick_at = now

        spring_done = self.spring.step(dt)
        # Asymmetric attack/decay envelope (ChromaticRimAurora physics)
        alpha = 0.32 if self.aurora_target > self.aurora_energy else 0.08
        self.aurora_energy += (self.aurora_target - self.aurora_energy) * alpha
        if abs(self.aurora_target - 0.55) > 0.01 and (now - self.last_input_at) > 0.14:
            self.aurora_target = 0.55

        enter_done = (now - self.enter_started) * 1000.0 >= OPEN_MS
        decode_done = (now - self.decode_started) * 1000.0 >= DECODE_MS
        idle_expired = (now - self.last_input_at) >= IDLE_SLEEP_SEC

        self.update()
        if spring_done and enter_done and decode_done and idle_expired:
            self.timer.stop()

    @staticmethod
    def _ease_out(value: float) -> float:
        rem = 1.0 - max(0.0, min(1.0, value))
        return 1.0 - rem * rem * rem

    @staticmethod
    def _visible_bounds(count: int) -> tuple[int, int]:
        if count <= 0:
            return 0, -1
        max_slots = VISIBLE_RADIUS * 2 + 1
        if count >= max_slots:
            return -VISIBLE_RADIUS, VISIBLE_RADIUS
        right = count // 2
        left = count - 1 - right
        return -left, right

    # ── Drawing Primitives ────────────────────────────────────────────────────
    def _draw_surface_box(
        self,
        p: QPainter,
        rect: QRectF,
        radius: float,
        fill: QColor,
        *,
        top_rim_alpha: int = 44,
        shadow_alpha: int = 125,
        ember_rim: bool = False,
    ) -> None:
        p.save()
        p.setBrush(Qt.BrushStyle.NoBrush)
        if shadow_alpha > 0:
            layers = 9
            max_expand = 22.0 if shadow_alpha >= 110 else 10.0
            max_dy = 13.0 if shadow_alpha >= 110 else 5.0
            for step_i in range(layers, 0, -1):
                frac = step_i / float(layers)
                expand = max_expand * frac
                dy = max_dy * frac
                falloff = math.exp(-frac * frac * 2.35)
                layer_alpha = max(1, int(round((shadow_alpha / 3.4) * falloff)))
                sh = QPainterPath()
                sh.addRoundedRect(
                    rect.adjusted(-expand, -expand * 0.72 + dy, expand, expand * 0.85 + dy),
                    radius + expand * 0.55,
                    radius + expand * 0.55,
                )
                p.fillPath(sh, QColor(0, 0, 0, layer_alpha))

        body = QPainterPath()
        body.addRoundedRect(rect, radius, radius)
        p.fillPath(body, fill)

        rim = QLinearGradient(rect.topLeft(), rect.bottomLeft())
        if ember_rim:
            rim.setColorAt(0.0, QColor(255, 143, 113, 150))
            rim.setColorAt(0.46, QColor(255, 255, 255, 36))
            rim.setColorAt(1.0, QColor(123, 92, 255, 86))
        else:
            rim.setColorAt(0.0, QColor(255, 255, 255, top_rim_alpha))
            rim.setColorAt(0.5, QColor(255, 255, 255, max(8, top_rim_alpha // 3)))
            rim.setColorAt(1.0, QColor(255, 255, 255, max(10, top_rim_alpha // 2)))
        p.setPen(QPen(rim, 1.2))
        p.drawRoundedRect(rect.adjusted(0.6, 0.6, -0.6, -0.6), radius - 0.5, radius - 0.5)
        p.restore()

    def _draw_squircle_icon(
        self,
        p: QPainter,
        rect: QRectF,
        pm: QPixmap,
        radius: float,
        fallback_name: str,
    ) -> None:
        p.save()
        p.setBrush(Qt.BrushStyle.NoBrush)
        well = QPainterPath()
        well.addRoundedRect(rect, radius, radius)
        p.fillPath(well, C_ICON_WELL)

        if not pm.isNull():
            p.save()
            p.setClipPath(well)
            inset = rect.width() * 0.14
            target = rect.adjusted(inset, inset, -inset, -inset)
            scaled = pm.scaled(
                max(1, int(round(target.width()))),
                max(1, int(round(target.height()))),
                Qt.AspectRatioMode.KeepAspectRatio,
                Qt.TransformationMode.SmoothTransformation,
            )
            dx = target.x() + (target.width() - scaled.width()) / 2.0
            dy = target.y() + (target.height() - scaled.height()) / 2.0
            p.drawPixmap(QPointF(dx, dy), scaled)
            p.restore()
        else:
            p.setPen(C_EMBER)
            p.setFont(self._font(("Maple Mono", "JetBrainsMono Nerd Font Mono"), max(12, int(rect.height() * 0.42)), QFont.Weight.DemiBold))
            p.drawText(rect, Qt.AlignmentFlag.AlignCenter, (fallback_name[:1] or "?").upper())

        rim = QLinearGradient(rect.topLeft(), rect.bottomLeft())
        rim.setColorAt(0.0, QColor(255, 255, 255, 38))
        rim.setColorAt(1.0, QColor(255, 255, 255, 12))
        p.setPen(QPen(rim, 1.0))
        p.drawRoundedRect(rect.adjusted(0.5, 0.5, -0.5, -0.5), radius - 0.5, radius - 0.5)
        p.restore()

    def _draw_key_chip(self, p: QPainter, x: float, y: float, label: str, *, active: bool = False) -> float:
        p.save()
        p.setBrush(Qt.BrushStyle.NoBrush)
        font = self._font(("Maple Mono", "JetBrainsMono Nerd Font Mono"), 11, QFont.Weight.Medium)
        p.setFont(font)
        w = float(p.fontMetrics().horizontalAdvance(label) + 14)
        rect = QRectF(x, y, w, 22.0)
        chip = QPainterPath()
        chip.addRoundedRect(rect, 6.0, 6.0)
        p.fillPath(chip, QColor(255, 143, 113, 34) if active else QColor(255, 255, 255, 15))
        p.setPen(QPen(QColor(255, 143, 113, 105) if active else QColor(255, 255, 255, 32), 1.0))
        p.drawRoundedRect(rect, 6.0, 6.0)
        p.setPen(C_EMBER if active else C_MUTED)
        p.drawText(rect, Qt.AlignmentFlag.AlignCenter, label)
        p.restore()
        return w

    def render_scene(self, painter: QPainter, *, now: float | None = None) -> None:
        painter.setRenderHint(QPainter.RenderHint.Antialiasing, True)
        painter.setRenderHint(QPainter.RenderHint.SmoothPixmapTransform, True)

        t_now = time.monotonic() if now is None else now
        if self.reduced_motion:
            enter = 1.0
            decode_p = 1.0
            drift_t = 0.0
        else:
            enter_raw = (t_now - self.enter_started) * 1000.0 / OPEN_MS if self.enter_started else 1.0
            enter = self._ease_out(enter_raw)
            decode_raw = (t_now - self.decode_started) * 1000.0 / DECODE_MS if self.decode_started else 1.0
            decode_p = max(0.0, min(1.0, decode_raw))
            drift_t = t_now - self.ambient_origin

        stage = self.stage_rect()
        cx = stage.center().x()
        cy = stage.center().y()

        painter.save()
        painter.setOpacity(0.35 + 0.65 * enter)
        if enter < 0.999:
            s = 0.955 + 0.045 * enter
            painter.translate(cx, cy)
            painter.scale(s, s)
            painter.translate(-cx, -cy)

        # 1. Opaque-glass dark-ember stage card (zero background text bleed)
        self._draw_surface_box(
            painter,
            stage,
            STAGE_RADIUS,
            C_STAGE_FILL,
            top_rim_alpha=48,
            shadow_alpha=145,
            ember_rim=True,
        )

        # 2. Strictly clipped ChromaticRimAurora along lower 32% rim
        painter.save()
        stage_clip = QPainterPath()
        stage_clip.addRoundedRect(stage, STAGE_RADIUS, STAGE_RADIUS)
        painter.setClipPath(stage_clip)

        energy = self.aurora_energy
        anchors = (
            (cx - 175.0 + math.sin(drift_t * 2.0 * math.pi / 6.7) * 28.0, C_EMBER, int(76 * energy), 195.0),
            (cx + 8.0 + math.cos(drift_t * 2.0 * math.pi / 8.9) * 34.0, C_VIOLET, int(86 * energy), 210.0),
            (cx + 190.0 + math.sin(drift_t * 2.0 * math.pi / 11.3) * 26.0, C_CYAN, int(70 * energy), 190.0),
        )
        for ax, base_col, alpha, radius in anchors:
            a0 = max(0, min(255, alpha))
            grad = QRadialGradient(QPointF(ax, stage.bottom() + 30.0), radius * (0.90 + 0.12 * energy))
            grad.setColorAt(0.0, QColor(base_col.red(), base_col.green(), base_col.blue(), a0))
            grad.setColorAt(0.55, QColor(base_col.red(), base_col.green(), base_col.blue(), int(a0 * 0.35)))
            grad.setColorAt(1.0, QColor(base_col.red(), base_col.green(), base_col.blue(), 0))
            painter.fillRect(stage, grad)
        painter.restore()

        # 3. Header bar: search query (or placeholder) left, scope + key hints right
        hdr_y = stage.y() + 18.0
        painter.setFont(self._font(("Maple Mono", "JetBrainsMono Nerd Font Mono"), 13, QFont.Weight.DemiBold))
        painter.setPen(C_EMBER)
        painter.drawText(QRectF(stage.x() + 24.0, hdr_y, 22.0, 22.0), Qt.AlignmentFlag.AlignVCenter, "⌕")

        if self.query:
            painter.setFont(self._font(("Maple Mono", "JetBrainsMono Nerd Font Mono"), 14, QFont.Weight.DemiBold))
            painter.setPen(C_INK_BRIGHT)
            q_rect = QRectF(stage.x() + 48.0, hdr_y, 350.0, 22.0)
            elided_q = painter.fontMetrics().elidedText(self.query, Qt.TextElideMode.ElideLeft, 330)
            painter.drawText(q_rect, Qt.AlignmentFlag.AlignVCenter | Qt.AlignmentFlag.AlignLeft, elided_q)
            caret_x = stage.x() + 50.0 + painter.fontMetrics().horizontalAdvance(elided_q)
            painter.fillRect(QRectF(caret_x, hdr_y + 3.0, 2.0, 16.0), C_EMBER)
        else:
            painter.setFont(self._font(("Maple Mono", "JetBrainsMono Nerd Font Mono"), 13))
            painter.setPen(C_MUTED)
            painter.drawText(
                QRectF(stage.x() + 48.0, hdr_y, 320.0, 22.0),
                Qt.AlignmentFlag.AlignVCenter | Qt.AlignmentFlag.AlignLeft,
                "Type to filter (ru/en)…",
            )

        # Right chips: Scope + Counter + Controls
        count = len(self.filtered)
        pos_str = f"{self.selected + 1:02d}/{count:02d}" if count else "00/00"
        scope_lbl = f"{'All' if self.scope == 'all' else 'Apps'} {pos_str}"
        kx = stage.right() - 24.0
        for text, active in reversed([
            (scope_lbl, self.scope == "all" or self.used_game_fallback),
            ("Tab", False),
            ("← →", False),
            ("↵", False),
            ("Esc", False),
        ]):
            font_probe = self._font(("Maple Mono", "JetBrainsMono Nerd Font Mono"), 11, QFont.Weight.Medium)
            painter.setFont(font_probe)
            chip_w = float(painter.fontMetrics().horizontalAdvance(text) + 14)
            kx -= chip_w
            self._draw_key_chip(painter, kx, hdr_y, text, active=active)
            kx -= 6.0

        # 4. Empty state OR Normalized 7-Card Symmetric Cascade
        if not self.filtered:
            painter.setFont(self._font(("Maple Mono", "JetBrainsMono Nerd Font Mono"), 16, QFont.Weight.DemiBold))
            painter.setPen(C_INK)
            painter.drawText(
                QRectF(stage.x(), cy - 22.0, stage.width(), 26.0),
                Qt.AlignmentFlag.AlignCenter,
                f"No match for “{self.query}”",
            )
            painter.setFont(self._font(("JetBrainsMono Nerd Font Mono", "Maple Mono"), 12))
            painter.setPen(C_DIM)
            painter.drawText(
                QRectF(stage.x(), cy + 6.0, stage.width(), 22.0),
                Qt.AlignmentFlag.AlignCenter,
                "Press Esc to clear query or Tab to include all categories",
            )
            painter.restore()
            return

        painter.save()
        deck_clip = QPainterPath()
        deck_clip.addRoundedRect(stage.adjusted(10.0, 44.0, -10.0, -60.0), 18.0, 18.0)
        painter.setClipPath(deck_clip)

        min_dist, max_dist = self._visible_bounds(count)
        # Include 1 extra neighbor on each side when spring is mid-flight so incoming card fades smoothly
        if count > (VISIBLE_RADIUS * 2 + 1) and abs(self.spring.position) > 0.02:
            distances = list(range(min_dist - 1, max_dist + 2))
        else:
            distances = list(range(min_dist, max_dist + 1))

        spread = 0.82 + 0.18 * enter
        distances.sort(key=lambda d: abs(d + self.spring.position), reverse=True)

        for distance in distances:
            index = (self.selected + distance) % count
            app = self.filtered[index]
            painted_d = float(distance) + self.spring.position
            ad = abs(painted_d)
            if ad > 3.65:
                continue

            scale = max(0.56, 1.0 - ad * 0.12)
            edge_fade = 1.0 if ad <= 2.75 else max(0.0, (3.65 - ad) / 0.90)
            card_opacity = max(0.18, 1.0 - ad * 0.18) * edge_fade

            cw = CARD_BASE_W * scale
            ch = CARD_BASE_H * scale
            card_x = cx + painted_d * CARD_STEP_X * spread - cw / 2.0
            card_y = (cy - 14.0) - ch / 2.0 + ad * 6.0
            crect = QRectF(card_x, card_y, cw, ch)
            is_hero = ad < 0.48

            painter.save()
            painter.setOpacity(card_opacity)
            pm = self.icons.pixmap(app, self.style())

            self._draw_surface_box(
                painter,
                crect,
                CARD_BASE_R * scale,
                C_CARD_ACTIVE if is_hero else C_CARD_IDLE,
                top_rim_alpha=62 if is_hero else 26,
                shadow_alpha=95 if is_hero else 42,
                ember_rim=is_hero,
            )

            # Subtle ambient reflection of the icon's own color inside the active hero card
            if is_hero and not pm.isNull():
                tint = self.icons.dominant_tint(app, pm)
                painter.save()
                cclip = QPainterPath()
                cclip.addRoundedRect(crect, CARD_BASE_R * scale, CARD_BASE_R * scale)
                painter.setClipPath(cclip)
                ig = QRadialGradient(QPointF(crect.center().x(), crect.y() + ch * 0.35), cw * 0.65)
                ig.setColorAt(0.0, QColor(tint.red(), tint.green(), tint.blue(), 42))
                ig.setColorAt(1.0, QColor(tint.red(), tint.green(), tint.blue(), 0))
                painter.fillRect(crect, ig)
                painter.restore()

            well_s = ICON_WELL_SIZE * scale
            wrect = QRectF(crect.center().x() - well_s / 2.0, crect.y() + 15.0 * scale, well_s, well_s)
            self._draw_squircle_icon(painter, wrect, pm, ICON_WELL_RADIUS * scale, str(app["name"]))

            # Running indicator dot on card top-right
            ws = self.workspace_for_app(app)
            if ws is not None:
                painter.save()
                painter.setBrush(C_GREEN)
                painter.setPen(Qt.PenStyle.NoPen)
                dot_r = max(2.2, 3.4 * scale)
                painter.drawEllipse(QPointF(crect.right() - 11.0 * scale, crect.y() + 11.0 * scale), dot_r, dot_r)
                painter.restore()

            lbl_font = self._font(
                ("JetBrainsMono Nerd Font Mono", "Maple Mono"),
                max(9, int(round(11.0 * scale))),
                QFont.Weight.DemiBold if is_hero else QFont.Weight.Normal,
            )
            painter.setFont(lbl_font)
            painter.setPen(C_INK_BRIGHT if is_hero else C_MUTED)
            elided_card = painter.fontMetrics().elidedText(
                str(app["name"]),
                Qt.TextElideMode.ElideRight,
                max(24, int(crect.width() - 14.0)),
            )
            painter.drawText(
                QRectF(crect.x() + 7.0, crect.bottom() - 31.0 * scale, crect.width() - 14.0, 21.0 * scale),
                Qt.AlignmentFlag.AlignCenter,
                elided_card,
            )
            painter.restore()

        painter.restore()

        # 5. Always-visible Editorial Hero Title + Subtitle Telemetry
        hero = self.filtered[self.selected]
        hero_title = decode_wave_text(str(hero["name"]), decode_p)
        painter.setFont(self._font(("Maple Mono", "JetBrainsMono Nerd Font Mono"), 18, QFont.Weight.Bold))
        painter.setPen(C_INK_BRIGHT)
        painter.drawText(
            QRectF(stage.x() + 36.0, stage.bottom() - 56.0, stage.width() - 72.0, 24.0),
            Qt.AlignmentFlag.AlignCenter,
            hero_title,
        )

        meta_parts: list[str] = [str(hero["id"])]
        hero_ws = self.workspace_for_app(hero)
        if hero_ws is not None:
            meta_parts.append(f"● WS {hero_ws}")
        if hero.get("is_game"):
            meta_parts.append("Game")
        elif str(hero["id"]) in self.pins:
            meta_parts.append("★ Pinned")
        elif hero.get("generic_name"):
            short_gen = str(hero["generic_name"])
            if len(short_gen) <= 34:
                meta_parts.append(short_gen)
        if len(meta_parts) == 1:
            meta_parts.append("uwsm app" if shutil.which("uwsm") else "xdg launch")

        painter.setFont(self._font(("JetBrainsMono Nerd Font Mono", "Maple Mono"), 11))
        painter.setPen(C_GREEN if hero_ws is not None else (C_YELLOW if hero.get("is_game") else QColor(220, 223, 228, 170)))
        subtitle = "   ·   ".join(meta_parts)
        elided_sub = painter.fontMetrics().elidedText(subtitle, Qt.TextElideMode.ElideRight, int(stage.width() - 80.0))
        painter.drawText(
            QRectF(stage.x() + 40.0, stage.bottom() - 31.0, stage.width() - 80.0, 18.0),
            Qt.AlignmentFlag.AlignCenter,
            elided_sub,
        )

        painter.restore()

    def paintEvent(self, _event: Any) -> None:
        painter = QPainter(self)
        self.render_scene(painter)
        painter.end()

    # ── Keyboard & Pointer Interaction ────────────────────────────────────────
    def keyPressEvent(self, event: Any) -> None:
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
                self.hide_picker()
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
        delta = event.angleDelta().y() or event.angleDelta().x()
        if delta > 0:
            self.step(-1)
        elif delta < 0:
            self.step(1)
        event.accept()

    def mouseMoveEvent(self, event: Any) -> None:
        if self.running and not self.reduced_motion:
            self.last_input_at = time.monotonic()
            if not self.timer.isActive():
                self.last_tick_at = self.last_input_at
                self.timer.start()
        super().mouseMoveEvent(event)

    def mousePressEvent(self, event: Any) -> None:
        if event.button() != Qt.MouseButton.LeftButton:
            return
        pos = event.position()
        stage = self.stage_rect()
        if not stage.contains(pos):
            self.hide_picker()
            event.accept()
            return
        if not self.filtered:
            event.accept()
            return

        # Clicking the top-right scope chip toggles Apps <-> All
        if pos.y() <= stage.y() + 44.0 and pos.x() >= stage.right() - 280.0:
            self.toggle_scope()
            event.accept()
            return

        min_dist, max_dist = self._visible_bounds(len(self.filtered))
        distance = round((pos.x() - stage.center().x()) / CARD_STEP_X)
        distance = max(min_dist, min(max_dist, distance))
        if distance == 0:
            self.launch_selected()
        else:
            self.step(distance)
        event.accept()

    def focusOutEvent(self, event: Any) -> None:
        if self.running:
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
    window.aurora_energy = 0.85 if query else 0.65

    image = QImage(WINDOW_WIDTH, WINDOW_HEIGHT, QImage.Format_ARGB32_Premultiplied)
    image.fill(QColor("#21252b") if dark_backdrop else Qt.GlobalColor.transparent)
    painter = QPainter(image)
    now = time.monotonic()
    window.enter_started = now - 1.0
    window.decode_started = now - 1.0
    window.render_scene(painter, now=now)
    painter.end()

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
            reduced_motion=args.reduced_motion or True,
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
    sock = runtime_dir() / "overlay.sock"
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
