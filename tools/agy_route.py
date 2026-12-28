"""Give Tern's pinned Linux AGY its own proxy keys, not a proxy for every tool."""

import hashlib
import os
from pathlib import Path
import shutil
import sys
import tempfile


# TeoGravity CLI 1.6.2, linux-x64. Only the two lowercase lookup strings
# differ in the private copy. Keep the uppercase keys for explicit overrides.
SOURCE = "eed9791630c4ff95fcfe51226ded39d62988e250f2f4e292a48e76a2bd191bdd"
ROUTED = "4f606fce92b4a6ff013958b5690007980fac2fd0abc502d69c456d255db71288"
KEYS = (
    (152312361, "http_proxy", "AGY_HTTP_X"),
    (152428067, "https_proxy", "AGY_HTTPS_X"),
)


def route_env(env):
    env = env.copy()
    proxy = env.get("HTTPS_PROXY")
    if not proxy:
        raise ValueError("inconsistent Tern proxy environment")
    for _, key, private in KEYS:
        if env.pop(key, None) != proxy or env.pop(key.upper(), None) != proxy:
            raise ValueError("inconsistent Tern proxy environment")
        env[private] = proxy
    return env


def seed_pane_mode(env):
    # The running router reads <agent>-<pane>.mode on each CONNECT. An
    # explicit selection (including Auto) or a fork's inherited mode wins.
    pane = env.get("TERN_PANE", "")
    if not (pane.isascii() and pane.isdecimal() and len(pane) <= 20):
        return
    if not env["AGY_HTTPS_X"].startswith(f"http://agy-{pane}:"):
        return
    config = env.get("XDG_CONFIG_HOME") or Path(env["HOME"]) / ".config"
    root = Path(env.get("TERN_CONFIG_DIR") or Path(config) / "tern") / "ai-routes"
    path = root / f"agy-{pane}.mode"
    if path.exists():
        return
    try:
        default = (root / "agy.default").read_text().strip()
    except FileNotFoundError:
        return
    if default not in ("alternate", "direct", "via", "auto"):
        raise ValueError("invalid AGY default route")
    try:
        with path.open("x") as mode:
            mode.write(default)
    except FileExistsError:
        pass


def prepare(source, target):
    # Concurrent pane launches may build the same image. Never expose a partial
    # executable or write into the original (also used outside Tern).
    with tempfile.TemporaryDirectory(dir=target.parent) as tmp:
        staged = Path(tmp) / "agy"
        shutil.copyfile(source, staged)
        with staged.open("r+b") as f:
            for offset, key, private in KEYS:
                f.seek(offset)
                if len(key) != len(private) or f.read(len(key)) != key.encode():
                    raise ValueError("unexpected AGY proxy key")
                f.seek(offset)
                f.write(private.encode())
            f.seek(0)
            if hashlib.file_digest(f, "sha256").hexdigest() != ROUTED:
                raise ValueError("unexpected routed AGY build")
        staged.chmod(0o700)
        staged.replace(target)


def run(source, args):
    env = route_env(os.environ)
    with source.open("rb") as f:
        if hashlib.file_digest(f, "sha256").hexdigest() != SOURCE:
            raise ValueError("AGY changed; verify the Tern proxy mapping before upgrading")
    target = source.parent / f"tern-{ROUTED[:12]}" / "agy"
    if not target.exists():
        target.parent.mkdir(mode=0o700, exist_ok=True)
        prepare(source, target)
    with target.open("rb") as f:
        if hashlib.file_digest(f, "sha256").hexdigest() != ROUTED:
            raise ValueError(f"invalid AGY cache; remove {target} to rebuild")
        seed_pane_mode(env)
        os.execve(f.fileno(), [str(source), *args], env)


if __name__ == "__main__":
    try:
        run(Path(sys.argv[1]), sys.argv[2:])
    except (OSError, ValueError) as error:
        sys.exit(f"agy: {error}")
