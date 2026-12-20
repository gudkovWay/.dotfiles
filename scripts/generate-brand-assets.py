#!/usr/bin/env python3
"""Generate cohesive self-hosted SVG banner, section headers, and stack badges for .dotfiles.

All colors are baked explicitly (never `currentColor`) so GitHub's <img> renderer
displays them identically on both GitHub Dark (#0d1117) and GitHub Light (#ffffff).
"""
from __future__ import annotations

from html import escape
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
ASSETS = ROOT / "assets"
HEADERS_DIR = ASSETS / "headers"
BADGES_DIR = ASSETS / "badges"

SANS = "-apple-system,BlinkMacSystemFont,'Segoe UI',Helvetica,Arial,sans-serif"
MONO = "'JetBrains Mono','Fira Code',ui-monospace,SFMono-Regular,Menlo,monospace"


def render_banner() -> str:
    return f"""<svg xmlns="http://www.w3.org/2000/svg" width="960" height="184" viewBox="0 0 960 184" role="img" aria-label=".dotfiles — Wayland workstation built around Hyprland Lua, low-RAM Quickshell, Tern and Worktrunk">
  <defs>
    <linearGradient id="bg" x1="0%" y1="0%" x2="100%" y2="100%">
      <stop offset="0%" stop-color="#131620"/>
      <stop offset="60%" stop-color="#171a27"/>
      <stop offset="100%" stop-color="#1c1929"/>
    </linearGradient>
    <linearGradient id="wordmark-grad" x1="-360" y1="0" x2="0" y2="0" gradientUnits="userSpaceOnUse" spreadMethod="repeat">
      <stop offset="0%" stop-color="#f1f5f9"/>
      <stop offset="28%" stop-color="#f1f5f9"/>
      <stop offset="48%" stop-color="#fbc4a8"/>
      <stop offset="66%" stop-color="#d8ccfe"/>
      <stop offset="84%" stop-color="#f1f5f9"/>
      <stop offset="100%" stop-color="#f1f5f9"/>
      <animate attributeName="x1" from="-360" to="0" dur="6.5s" repeatCount="indefinite"/>
      <animate attributeName="x2" from="0" to="360" dur="6.5s" repeatCount="indefinite"/>
    </linearGradient>
    <linearGradient id="accent-line" x1="0%" y1="0%" x2="100%" y2="0%">
      <stop offset="0%" stop-color="#faa178"/>
      <stop offset="50%" stop-color="#c4b5fd"/>
      <stop offset="100%" stop-color="#89b4fa" stop-opacity="0.25"/>
    </linearGradient>
    <linearGradient id="banner-glint" x1="0%" y1="0%" x2="100%" y2="0%">
      <stop offset="0%" stop-color="#faa178" stop-opacity="0"/>
      <stop offset="35%" stop-color="#fde2d2" stop-opacity="0.88"/>
      <stop offset="55%" stop-color="#ffffff" stop-opacity="0.98"/>
      <stop offset="75%" stop-color="#c4b5fd" stop-opacity="0.85"/>
      <stop offset="100%" stop-color="#89b4fa" stop-opacity="0"/>
    </linearGradient>
    <linearGradient id="slash-peach" x1="0%" y1="0%" x2="0%" y2="100%">
      <stop offset="0%" stop-color="#faa178" stop-opacity="0.34"/>
      <stop offset="100%" stop-color="#faa178" stop-opacity="0.06"/>
    </linearGradient>
    <linearGradient id="slash-lilac" x1="0%" y1="0%" x2="0%" y2="100%">
      <stop offset="0%" stop-color="#c4b5fd" stop-opacity="0.24"/>
      <stop offset="100%" stop-color="#c4b5fd" stop-opacity="0.04"/>
    </linearGradient>
    <linearGradient id="slash-blue" x1="0%" y1="0%" x2="0%" y2="100%">
      <stop offset="0%" stop-color="#89b4fa" stop-opacity="0.20"/>
      <stop offset="100%" stop-color="#89b4fa" stop-opacity="0.03"/>
    </linearGradient>
    <linearGradient id="slash-edge-lilac" x1="0" y1="-184" x2="0" y2="0" gradientUnits="userSpaceOnUse" spreadMethod="repeat">
      <stop offset="0%" stop-color="#c4b5fd" stop-opacity="0.18"/>
      <stop offset="45%" stop-color="#c4b5fd" stop-opacity="0.24"/>
      <stop offset="58%" stop-color="#ede9fe" stop-opacity="0.72"/>
      <stop offset="72%" stop-color="#c4b5fd" stop-opacity="0.22"/>
      <stop offset="100%" stop-color="#c4b5fd" stop-opacity="0.18"/>
      <animate attributeName="y1" from="-184" to="0" dur="7s" repeatCount="indefinite"/>
      <animate attributeName="y2" from="0" to="184" dur="7s" repeatCount="indefinite"/>
    </linearGradient>
    <linearGradient id="slash-edge-peach" x1="0" y1="-184" x2="0" y2="0" gradientUnits="userSpaceOnUse" spreadMethod="repeat">
      <stop offset="0%" stop-color="#faa178" stop-opacity="0.32"/>
      <stop offset="42%" stop-color="#faa178" stop-opacity="0.38"/>
      <stop offset="56%" stop-color="#ffe4d6" stop-opacity="0.88"/>
      <stop offset="70%" stop-color="#faa178" stop-opacity="0.36"/>
      <stop offset="100%" stop-color="#faa178" stop-opacity="0.32"/>
      <animate attributeName="y1" from="-184" to="0" dur="7s" begin="1.8s" repeatCount="indefinite"/>
      <animate attributeName="y2" from="0" to="184" dur="7s" begin="1.8s" repeatCount="indefinite"/>
    </linearGradient>
    <clipPath id="card-clip">
      <rect x="0.5" y="0.5" width="959" height="183" rx="14"/>
    </clipPath>
    <clipPath id="banner-rule-clip">
      <rect x="42" y="154" width="420" height="2" rx="1"/>
    </clipPath>
  </defs>

  <g clip-path="url(#card-clip)">
    <rect x="0" y="0" width="960" height="184" fill="url(#bg)"/>
    <!-- Subtle geometric grid dots -->
    <g fill="#3a4158" fill-opacity="0.35">
      <circle cx="48" cy="36" r="1"/><circle cx="72" cy="36" r="1"/><circle cx="96" cy="36" r="1"/>
      <circle cx="48" cy="60" r="1"/><circle cx="72" cy="60" r="1"/><circle cx="96" cy="60" r="1"/>
    </g>
    <!-- Diagonal parallax slashes echoing skwd-wall-v2 (framed cleanly between wordmark & right telemetry) -->
    <polygon points="540,0 594,0 506,184 452,184" fill="url(#slash-blue)"/>
    <polygon points="606,0 672,0 584,184 518,184" fill="url(#slash-lilac)"/>
    <polygon points="684,0 756,0 668,184 596,184" fill="url(#slash-peach)"/>
    <line x1="606" y1="0" x2="518" y2="184" stroke="url(#slash-edge-lilac)" stroke-width="1.2"/>
    <line x1="684" y1="0" x2="596" y2="184" stroke="url(#slash-edge-peach)" stroke-width="1.4"/>
    <!-- Left accent rail -->
    <rect x="0" y="28" width="4" height="128" rx="2" fill="#faa178">
      <animate attributeName="opacity" values="0.72;1;0.72" dur="4.2s" repeatCount="indefinite"/>
    </rect>
    <!-- Top kicker -->
    <text x="42" y="48" fill="#faa178" font-family="{MONO}" font-size="11.5" font-weight="600" letter-spacing="2.4">WAYLAND WORKSTATION  ·  CACHYOS</text>
    <!-- Main display wordmark (pulsing peach leading dot + flowing luminous gradient) -->
    <text x="40" y="106" fill="url(#wordmark-grad)" font-family="{SANS}" font-size="50" font-weight="800" letter-spacing="-1.0"><tspan fill="#faa178">.<animate attributeName="fill" values="#faa178;#ffd1b8;#f5c2e7;#faa178" dur="4.2s" repeatCount="indefinite"/><animate attributeName="fill-opacity" values="0.78;1;0.78" dur="4.2s" repeatCount="indefinite"/></tspan>dotfiles</text>
    <!-- Subtitle -->
    <text x="42" y="138" fill="#9ca3b8" font-family="{SANS}" font-size="15.5" font-weight="500">Hyprland Lua  ·  Low-RAM Quickshell  ·  Tern  ·  Worktrunk</text>
    <!-- Accent hairline with smooth luminous sweep -->
    <rect x="42" y="154" width="420" height="2" rx="1" fill="url(#accent-line)"/>
    <g clip-path="url(#banner-rule-clip)">
      <rect x="-90" y="154" width="128" height="2" rx="1" fill="url(#banner-glint)">
        <animate attributeName="x" values="-90;480;480" keyTimes="0;0.66;1" calcMode="spline" keySplines="0.4 0 0.2 1;0 0 1 1" dur="5.6s" repeatCount="indefinite"/>
      </rect>
    </g>
    <!-- Right telemetry specs on clean dark surface -->
    <g font-family="{MONO}" font-size="11.5" font-weight="600" text-anchor="end">
      <text x="920" y="54" fill="#f1f5f9">~185 MiB <tspan fill="#9ca3b8" font-weight="400">QUICKSHELL</tspan></text>
      <text x="920" y="96" fill="#f1f5f9">4K@60fps <tspan fill="#9ca3b8" font-weight="400">~148 MiB WALL</tspan></text>
      <text x="920" y="138" fill="#f1f5f9">cgroup v2 <tspan fill="#9ca3b8" font-weight="400">GUARDED-RUN</tspan></text>
    </g>
  </g>
  <rect x="0.5" y="0.5" width="959" height="183" rx="14" fill="none" stroke="#2d3347"/>
</svg>
"""


HEADERS = [
    ("showcase.svg", "01", "SHOWCASE", "SKWD-WALL-V2 · TERN · QUICKSHELL 3D OVERVIEW", "#faa178", "#f5c2e7"),
    ("highlights.svg", "02", "HIGHLIGHTS", "MEMORY OPTIMIZATION · WAYLAND ARCHITECTURE", "#c4b5fd", "#89b4fa"),
    ("stack.svg", "03", "STACK", "COMPOSITOR · SHELL · TERMINAL · HARDWARE", "#89b4fa", "#94e2d5"),
    ("keybindings.svg", "04", "KEYBINDINGS", "HYPRLAND LUA · QUICKSHELL IPC · MEDIA", "#94e2d5", "#c4b5fd"),
    ("install.svg", "05", "INSTALL", "IDEMPOTENT SYMLINKS · PRIVATE OVERLAY", "#f5c2e7", "#faa178"),
]


def render_header(index: str, title: str, subtitle: str, accent: str, accent2: str) -> str:
    return f"""<svg xmlns="http://www.w3.org/2000/svg" width="880" height="46" viewBox="0 0 880 46" role="img" aria-label="{escape(title)} — {escape(subtitle)}">
  <defs>
    <linearGradient id="title-{index}" x1="-220" y1="0" x2="0" y2="0" gradientUnits="userSpaceOnUse" spreadMethod="repeat">
      <stop offset="0%" stop-color="#f1f5f9"/>
      <stop offset="28%" stop-color="{accent}"/>
      <stop offset="48%" stop-color="{accent2}"/>
      <stop offset="72%" stop-color="#f1f5f9"/>
      <stop offset="100%" stop-color="#f1f5f9"/>
      <animate attributeName="x1" from="-220" to="0" dur="6s" repeatCount="indefinite"/>
      <animate attributeName="x2" from="0" to="220" dur="6s" repeatCount="indefinite"/>
    </linearGradient>
    <linearGradient id="rule-{index}" x1="0%" y1="0%" x2="100%" y2="0%">
      <stop offset="0%" stop-color="{accent}" stop-opacity="0.78"/>
      <stop offset="60%" stop-color="{accent2}" stop-opacity="0.32"/>
      <stop offset="100%" stop-color="#2d3347" stop-opacity="0.18"/>
    </linearGradient>
    <linearGradient id="glint-{index}" x1="0%" y1="0%" x2="100%" y2="0%">
      <stop offset="0%" stop-color="{accent}" stop-opacity="0"/>
      <stop offset="35%" stop-color="{accent}" stop-opacity="0.9"/>
      <stop offset="55%" stop-color="#ffffff" stop-opacity="0.98"/>
      <stop offset="75%" stop-color="{accent2}" stop-opacity="0.85"/>
      <stop offset="100%" stop-color="{accent2}" stop-opacity="0"/>
    </linearGradient>
    <clipPath id="rule-clip-{index}">
      <rect x="60" y="36" width="240" height="1.5" rx="0.75"/>
    </clipPath>
  </defs>
  <rect x="0.5" y="0.5" width="879" height="45" rx="10" fill="#141722" stroke="#2a3044"/>
  <rect x="1" y="9" width="3.5" height="28" rx="1.75" fill="{accent}">
    <animate attributeName="opacity" values="0.65;1;0.65" dur="4s" repeatCount="indefinite"/>
  </rect>
  <rect x="16" y="11" width="32" height="24" rx="6" fill="#1d2233" stroke="{accent}" stroke-opacity="0.55">
    <animate attributeName="stroke-opacity" values="0.38;0.88;0.38" dur="4s" repeatCount="indefinite"/>
  </rect>
  <text x="32" y="27" fill="{accent}" font-family="{MONO}" font-size="11.5" font-weight="700" text-anchor="middle">{escape(index)}<animate attributeName="fill-opacity" values="0.78;1;0.78" dur="4s" repeatCount="indefinite"/></text>
  <text x="60" y="28.5" fill="url(#title-{index})" font-family="{SANS}" font-size="15.5" font-weight="700" letter-spacing="2.2">{escape(title)}</text>
  <text x="860" y="27" fill="#8b94ab" font-family="{MONO}" font-size="10.5" font-weight="500" letter-spacing="1.1" text-anchor="end">{escape(subtitle)}</text>
  <rect x="60" y="36" width="240" height="1.5" rx="0.75" fill="url(#rule-{index})"/>
  <g clip-path="url(#rule-clip-{index})">
    <rect x="-32" y="36" width="88" height="1.5" rx="0.75" fill="url(#glint-{index})">
      <animate attributeName="x" values="-32;316;316" keyTimes="0;0.64;1" calcMode="spline" keySplines="0.4 0 0.2 1;0 0 1 1" dur="4.8s" repeatCount="indefinite"/>
    </rect>
  </g>
</svg>
"""


BADGES = [
    ("cachyos.svg", "CachyOS", "#89b4fa", '<path d="M12 3 4.5 19.5h4.2L12 12l3.3 7.5h4.2L12 3Z" stroke-width="1.75" stroke-linejoin="round"/>'),
    ("hyprland.svg", "Hyprland Lua", "#94e2d5", '<rect x="3.5" y="4" width="7.5" height="7" rx="1.5" stroke-width="1.7"/><rect x="13" y="4" width="7.5" height="16" rx="1.5" stroke-width="1.7"/><rect x="3.5" y="13" width="7.5" height="7" rx="1.5" stroke-width="1.7"/>'),
    ("quickshell.svg", "Quickshell (~200 MiB)", "#c4b5fd", '<rect x="3" y="4.5" width="18" height="15" rx="2.5" stroke-width="1.75"/><path d="M3.5 9h17" stroke-width="1.6"/>'),
    ("tern.svg", "Tern", "#f5c2e7", '<rect x="3" y="4.5" width="18" height="15" rx="2.5" stroke-width="1.75"/><path d="m7.5 10 3 2.5-3 2.5M12.5 15h4" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round"/>'),
    ("worktrunk.svg", "Worktrunk", "#a6e3a1", '<circle cx="6.5" cy="6.5" r="2.2" stroke-width="1.7"/><circle cx="17.5" cy="6.5" r="2.2" stroke-width="1.7"/><circle cx="12" cy="17.5" r="2.2" stroke-width="1.7"/><path d="M6.5 8.7v2.3a3 3 0 0 0 3 3h5a3 3 0 0 0 3-3V8.7M12 14v1.3" stroke-width="1.7" stroke-linecap="round"/>'),
]


def render_badge(label: str, color: str, paths: str) -> str:
    width = max(76, int(round(len(label) * 7.0 + 38)))
    scale = 15.0 / 24.0
    return (
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{width}" height="28" viewBox="0 0 {width} 28" '
        f'role="img" aria-label="{escape(label)}">'
        f'<rect x=".5" y=".5" width="{width - 1}" height="27" rx="7.5" fill="#1c1f29" stroke="#32374a"/>'
        f'<g transform="translate(8.5 6.5) scale({scale:.6f})" fill="none" stroke="{color}">{paths}</g>'
        f'<text x="29" y="18.2" fill="#e6edf3" font-family="{SANS}" font-size="11.5" font-weight="600">{escape(label)}</text>'
        f"</svg>\n"
    )


def main() -> None:
    HEADERS_DIR.mkdir(parents=True, exist_ok=True)
    BADGES_DIR.mkdir(parents=True, exist_ok=True)
    (ASSETS / "banner.svg").write_text(render_banner(), encoding="utf-8")
    for fname, idx, title, sub, accent, accent2 in HEADERS:
        (HEADERS_DIR / fname).write_text(render_header(idx, title, sub, accent, accent2), encoding="utf-8")
    for fname, label, color, paths in BADGES:
        (BADGES_DIR / fname).write_text(render_badge(label, color, paths), encoding="utf-8")
    print(f"Generated banner.svg, {len(HEADERS)} section headers, and {len(BADGES)} stack badges.")


if __name__ == "__main__":
    main()
