#!/usr/bin/env python3
"""Refresh and toggle the Rift application picker overlay (Super+D).

The hotkey path reads local XDG desktop entries only. Launching happens inside
the overlay via ``uwsm app -- gio launch <desktop-file>`` (or ``gio launch``
when UWSM is unavailable) with an argv list, so desktop entry fields never
become shell source.
"""

from __future__ import annotations

import configparser
import json
import locale as locale_module
import os
from pathlib import Path
import shutil
import socket
import subprocess
import sys
import tempfile
import time
from typing import Any, Callable, Iterable, Mapping


GAME_LAUNCHER_ALLOWLIST = frozenset({
    "steam",
    "com.valvesoftware.steam",
    "net.lutris.lutris",
    "lutris",
    "com.heroicgameslauncher.hgl",
    "heroic",
    "io.github.faugus.faugus-launcher",
})


def runtime_dir(env: Mapping[str, str] | None = None) -> Path:
    values = os.environ if env is None else env
    override = values.get("APP_PICKER_RUNTIME_DIR")
    if override:
        return Path(override).expanduser()
    cache_home = values.get("XDG_CACHE_HOME") or str(Path.home() / ".cache")
    return Path(cache_home).expanduser() / "noctalia-app-picker"


def cache_path(env: Mapping[str, str] | None = None) -> Path:
    return runtime_dir(env) / "apps.json"


def open_flag_path(env: Mapping[str, str] | None = None) -> Path:
    return runtime_dir(env) / "rift.open"


def socket_path(env: Mapping[str, str] | None = None) -> Path:
    # A previous resident may still own overlay.sock or tide.sock until logout.
    return runtime_dir(env) / "rift.sock"


CACHE = cache_path()
OPEN_FLAG = open_flag_path()
SOCKET = socket_path()
OVERLAY = Path(__file__).with_name("app_picker_overlay.py")


def _true(value: str | None) -> bool:
    return (value or "").strip().casefold() in {"1", "true", "yes", "on"}


def _list_value(value: str | None) -> list[str]:
    return [item.strip() for item in (value or "").split(";") if item.strip()]


def _desktop_names(locale_name: str | None) -> list[str]:
    raw = locale_name
    if not raw:
        try:
            raw = locale_module.setlocale(locale_module.LC_MESSAGES, None)
        except locale_module.Error:
            raw = "C"
    value = (raw or "C").split(".", 1)[0].split("@", 1)[0].replace("-", "_")
    candidates = [value]
    if "_" in value:
        candidates.append(value.split("_", 1)[0])
    return candidates


def _localized(section: configparser.SectionProxy, key: str, locale_name: str | None) -> str:
    for language in _desktop_names(locale_name):
        value = section.get(f"{key}[{language}]", fallback="").strip()
        if value:
            return value
    return section.get(key, fallback="").strip()


def _desktop_matches(section: configparser.SectionProxy, desktop_env: str) -> bool:
    current = {
        item.casefold()
        for item in desktop_env.replace(":", ";").split(";")
        if item.strip()
    }
    only_show_in = {item.casefold() for item in _list_value(section.get("OnlyShowIn"))}
    not_show_in = {item.casefold() for item in _list_value(section.get("NotShowIn"))}
    if only_show_in and not current.intersection(only_show_in):
        return False
    if current.intersection(not_show_in):
        return False
    return True


def classify_is_game(desktop_id: str, icon: str, categories: Iterable[str]) -> bool:
    """Identify individual games so they don't flood the default app deck (Super+G owns games)."""
    norm_id = desktop_id.casefold()
    base_id = norm_id.rsplit("/", 1)[-1]
    if base_id in GAME_LAUNCHER_ALLOWLIST:
        return False
    norm_icon = icon.casefold()
    if norm_icon.startswith("steam_icon_") or base_id.startswith("steam_app_"):
        return True
    cat_set = {item.casefold() for item in categories}
    return "game" in cat_set


def parse_desktop_entry(
    path: Path,
    *,
    desktop_id: str | None = None,
    desktop_env: str = "",
    locale_name: str | None = None,
) -> dict[str, Any] | None:
    """Return visible application metadata from one XDG desktop entry."""

    parser = configparser.ConfigParser(
        interpolation=None,
        strict=False,
        delimiters=("=",),
        comment_prefixes=("#", ";"),
        inline_comment_prefixes=None,
    )
    parser.optionxform = str
    try:
        with path.open("r", encoding="utf-8", errors="replace") as handle:
            parser.read_file(handle)
    except (OSError, configparser.Error):
        return None

    if not parser.has_section("Desktop Entry"):
        return None
    section = parser["Desktop Entry"]
    if section.get("Type", "").strip() != "Application":
        return None
    if _true(section.get("Hidden")) or _true(section.get("NoDisplay")):
        return None
    if desktop_env and not _desktop_matches(section, desktop_env):
        return None

    try_exec = section.get("TryExec", "").strip()
    if try_exec and shutil.which(try_exec) is None and not Path(try_exec).is_file():
        return None

    name = _localized(section, "Name", locale_name)
    if not name:
        return None
    icon = section.get("Icon", fallback="application-x-executable").strip() or "application-x-executable"
    generic_name = _localized(section, "GenericName", locale_name) or _localized(section, "Comment", locale_name)
    keywords_raw = ";".join(
        filter(
            None,
            (
                section.get("Keywords", fallback="").strip(),
                _localized(section, "Keywords", locale_name),
            ),
        )
    )
    keywords = list(dict.fromkeys(_list_value(keywords_raw)))
    categories = _list_value(section.get("Categories"))
    wm_class = section.get("StartupWMClass", fallback="").strip()
    exec_raw = section.get("Exec", fallback="").strip()
    exec_head = exec_raw.split()[0].strip('"') if exec_raw else ""
    entry_id = desktop_id if desktop_id is not None else path.stem

    return {
        "name": name,
        "icon": icon,
        "generic_name": generic_name,
        "keywords": keywords,
        "categories": categories,
        "wm_class": wm_class,
        "exec_bin": Path(exec_head).name.casefold() if exec_head else "",
        "is_game": classify_is_game(entry_id, icon, categories),
    }


def _entry_quality(entry: Mapping[str, Any]) -> tuple[int, int, int]:
    icon = str(entry.get("icon", ""))
    generic_icons = {"application-x-executable", "utilities-terminal", "system-run"}
    return (
        1 if entry.get("wm_class") else 0,
        1 if icon and icon not in generic_icons else 0,
        1 if "." in str(entry.get("id", "")) else 0,
    )


def discover_apps(
    data_roots: Iterable[Path], *, desktop_env: str = "", locale: str | None = None
) -> list[dict[str, Any]]:
    """Discover visible applications, with earlier XDG roots taking priority."""

    seen_ids: set[str] = set()
    by_signature: dict[tuple[str, str], dict[str, Any]] = {}
    apps: list[dict[str, Any]] = []
    for root in data_roots:
        applications = Path(root) / "applications"
        if not applications.is_dir():
            continue
        try:
            entries = sorted(applications.rglob("*.desktop"), key=lambda item: item.as_posix())
        except OSError:
            continue
        for path in entries:
            try:
                desktop_id = path.relative_to(applications).with_suffix("").as_posix()
            except ValueError:
                continue
            if desktop_id in seen_ids:
                continue
            seen_ids.add(desktop_id)
            app = parse_desktop_entry(
                path,
                desktop_id=desktop_id,
                desktop_env=desktop_env,
                locale_name=locale,
            )
            if app is None:
                continue
            exec_bin = str(app.pop("exec_bin", ""))
            app.update({"id": desktop_id, "path": str(path)})

            if exec_bin and not app.get("is_game"):
                sig = (str(app["name"]).casefold(), exec_bin)
                existing = by_signature.get(sig)
                if existing is not None:
                    merged_kw = list(dict.fromkeys([*existing.get("keywords", []), *app.get("keywords", [])]))
                    if _entry_quality(app) > _entry_quality(existing):
                        if not app.get("generic_name") and existing.get("generic_name"):
                            app["generic_name"] = existing["generic_name"]
                        app["keywords"] = merged_kw
                        existing.clear()
                        existing.update(app)
                    else:
                        if not existing.get("generic_name") and app.get("generic_name"):
                            existing["generic_name"] = app["generic_name"]
                        existing["keywords"] = merged_kw
                    continue
                by_signature[sig] = app

            apps.append(app)

    return sorted(apps, key=lambda app: (str(app["name"]).casefold(), str(app["id"])))


def xdg_application_roots(env: Mapping[str, str] | None = None) -> list[Path]:
    values = os.environ if env is None else env
    data_home = values.get("XDG_DATA_HOME") or str(Path.home() / ".local/share")
    data_dirs = values.get("XDG_DATA_DIRS") or "/usr/local/share:/usr/share"
    roots = [Path(data_home).expanduser()]
    roots.extend(Path(item).expanduser() for item in data_dirs.split(":") if item)
    return roots


def write_cache(apps: list[dict[str, Any]], path: Path | None = None) -> None:
    """Atomically publish the cache the overlay reads."""

    target = cache_path() if path is None else path
    target.parent.mkdir(parents=True, exist_ok=True)
    payload = json.dumps({"apps": apps}, ensure_ascii=False, separators=(",", ":"))
    fd, temporary = tempfile.mkstemp(prefix=f".{target.name}.", dir=target.parent)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            handle.write(payload)
            handle.write("\n")
        os.replace(temporary, target)
    except BaseException:
        try:
            os.unlink(temporary)
        except OSError:
            pass
        raise


def launch_argv(
    entry: Mapping[str, Any], *, which: Callable[[str], str | None] = shutil.which
) -> list[str]:
    """Build the UWSM-aware argv list used to launch a desktop entry safely."""

    if which("uwsm") is not None:
        return ["uwsm", "app", "--", "gio", "launch", str(entry["path"])]
    return ["gio", "launch", str(entry["path"])]


def _send_overlay_command(command: str, sock_file: Path | None = None) -> bool:
    target = socket_path() if sock_file is None else sock_file
    try:
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as client:
            client.settimeout(0.8)
            client.connect(str(target))
            client.sendall(command.encode("utf-8"))
        return True
    except OSError:
        return False


def toggle_overlay() -> int:
    sock = socket_path()
    try:
        if sock.exists() and _send_overlay_command("toggle", sock):
            return 0
        subprocess.Popen(
            [sys.executable, str(OVERLAY), "--start-visible"],
            close_fds=True,
            start_new_session=True,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        for _ in range(25):
            if sock.exists():
                break
            time.sleep(0.02)
    except OSError as error:
        print(f"cannot start app picker overlay: {error}", file=sys.stderr)
        return 1
    return 0


def picker_is_open() -> bool:
    return open_flag_path().is_file() and socket_path().exists()


def main() -> int:
    if picker_is_open():
        return toggle_overlay()

    desktop_env = os.environ.get("XDG_CURRENT_DESKTOP", "")
    locale_name = os.environ.get("LC_MESSAGES") or os.environ.get("LANG")
    apps = discover_apps(
        xdg_application_roots(), desktop_env=desktop_env, locale=locale_name
    )
    write_cache(apps)
    return toggle_overlay()


if __name__ == "__main__":
    raise SystemExit(main())
