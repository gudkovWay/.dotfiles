<div align="center">

<img src="./assets/banner.svg" width="100%" alt=".dotfiles — Wayland workstation built around Hyprland Lua, low-RAM Quickshell, Tern and Worktrunk">

<br><br>

<p>
  <a href="https://cachyos.org/"><img src="./assets/badges/cachyos.svg" height="28" alt="CachyOS"></a>
  <a href="https://hyprland.org/"><img src="./assets/badges/hyprland.svg" height="28" alt="Hyprland Lua"></a>
  <a href="https://github.com/gudkovWay/quickshell"><img src="./assets/badges/quickshell.svg" height="28" alt="Quickshell (~200 MiB)"></a>
  <a href="https://github.com/gudkovWay/tern"><img src="./assets/badges/tern.svg" height="28" alt="Tern"></a>
  <a href="https://github.com/max-sixty/worktrunk"><img src="./assets/badges/worktrunk.svg" height="28" alt="Worktrunk"></a>
</p>

<a href="./assets/tern-workspace.webp"><img src="./assets/showcase.gif" width="100%" alt="Hyprland Lua + Quickshell + skwd-wall-v2 + Tern live showcase"></a>

<br><br>

<a href="#showcase"><kbd>&nbsp;Showcase&nbsp;</kbd></a>
<a href="#highlights"><kbd>&nbsp;Highlights&nbsp;</kbd></a>
<a href="#stack"><kbd>&nbsp;Stack&nbsp;</kbd></a>
<a href="#keybindings"><kbd>&nbsp;Keybindings&nbsp;</kbd></a>
<a href="#install"><kbd>&nbsp;Install&nbsp;</kbd></a>
<a href="./docs/worktrunk.md"><kbd>&nbsp;Worktrunk&nbsp;</kbd></a>

</div>

<br>

<a id="showcase"></a>
<p align="center"><img src="./assets/headers/showcase.svg" width="100%" alt="01 SHOWCASE — SKWD-WALL-V2 · TERN · QUICKSHELL 3D OVERVIEW"></p>

<table>
  <tr>
    <td width="50%" align="center">
      <a href="./assets/skwd-wall-v2.webp"><img src="./assets/skwd-wall-v2.webp" alt="Diagonal slashed parallax wallpaper picker (skwd-wall-v2) with native palette swatches"></a>
      <br><sub><b>skwd-wall-v2</b> — Diagonal parallax picker · live palette swatches</sub>
    </td>
    <td width="50%" align="center">
      <a href="./assets/tern-workspace.webp"><img src="./assets/tern-workspace.webp" alt="Tern GPU terminal in Rail layout over live wallpaper with Quickshell bar"></a>
      <br><sub><b>Tern workspace</b> — Native Rust GPU terminal · Rail layout · Hyprland Lua</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" align="center">
      <a href="./assets/overview.webp"><img src="./assets/overview.webp" alt="Quickshell 3D CoverFlow workspace overview"></a>
      <br><sub><b>3D Overview</b> — Quickshell CoverFlow workspace switcher</sub>
    </td>
    <td width="50%" align="center">
      <a href="./assets/quicksettings.webp"><img src="./assets/quicksettings.webp" alt="Quickshell QuickSettings panel matched to live wallpaper accent"></a>
      <br><sub><b>Quick settings</b> — Wallpaper-matched accent controls</sub>
    </td>
  </tr>
</table>

<br>

<a id="highlights"></a>
<p align="center"><img src="./assets/headers/highlights.svg" width="100%" alt="02 HIGHLIGHTS — MEMORY OPTIMIZATION · WAYLAND ARCHITECTURE"></p>

- **Low-RAM Quickshell (~185–300 MiB vs 1 GiB+ stock):** Custom [`gudkovWay/quickshell`](https://github.com/gudkovWay/quickshell) engine fork (`image://qscover/` native-pixel bounded wallpaper decoding + Qt 6.12 fixes) paired with the QML shell config built right into [`config/quickshell/`](config/quickshell/) (serialized decoding, on-demand panels/surfaces, lazy launcher/media models, `nothp` + jemalloc tuning).
- **4K@60fps live wallpapers at ~148 MiB RAM (16× drop):** [`skwd-paper`](https://github.com/gudkovWay/skwd-paper) + NVIDIA LoadMonitor profile drop-in (`nv/nvidia-application-profiles-rc.d/20-skwd-wall-no-load-monitor`) + isolated systemd Vulkan layer stripping (`systemd/user/skwd-walld.service.d/10-memory.conf`) eliminate multi-gigabyte driver telemetry leaks while keeping zero-copy Wayland dmabuf presentation smooth at 60fps.
- **Lua-driven Hyprland + hardware integration:** Modular [`config/hypr/hyprland.lua`](config/hypr/hyprland.lua) wired into [`shell-openrgb-sync`](https://github.com/gudkovWay/shell-openrgb-sync) (LED PWM gamma `2.2`, night-dimming, DPMS blackout) and [`shell-gamepad-launcher`](https://github.com/gudkovWay/shell-gamepad-launcher) (shake-to-open Flydigi Vader 5 Pro HID gestures).
- **Resource-aware parallel AI agents:** Deterministic `systemd` / cgroup v2 `guarded-run` with persistent per-job RAM profiling across disposable Git worktrees, plus `wt ship` for personal repos → **[`docs/worktrunk.md`](docs/worktrunk.md)**.

<br>

<a id="stack"></a>
<p align="center"><img src="./assets/headers/stack.svg" width="100%" alt="03 STACK — COMPOSITOR · SHELL · TERMINAL · HARDWARE"></p>

| Component | Implementation | Config / Repo |
|---|---|---|
| **Compositor** | Hyprland configured in Lua (`hyprland.lua` + `config/*.lua`) | [`config/hypr/`](config/hypr/) |
| **Desktop shell** | Low-RAM [`Quickshell`](https://github.com/gudkovWay/quickshell) (`~185–300 MiB` vs 1 GiB+ stock) · Noctalia fallback | [`config/quickshell/`](config/quickshell/), [`config/hypr/config/quickshell.lua`](config/hypr/config/quickshell.lua), [`config/noctalia/`](config/noctalia/) |
| **Wallpapers** | `awww-daemon` + [`skwd-wall`](https://github.com/gudkovWay/skwd-wall) / [`skwd-paper`](https://github.com/gudkovWay/skwd-paper) | [`config/hypr/config/autostart.lua`](config/hypr/config/autostart.lua) |
| **Terminal & AI** | [`Tern`](https://github.com/gudkovWay/tern) (Rail layout, ACP) · [`tern-companion`](https://github.com/gudkovWay/tern-companion) · OMP | [`config/tern/`](config/tern/), [`omp/`](omp/), [`agents/skills/`](agents/skills/) |
| **Messenger** | [`AyuGram`](https://github.com/gudkovWay/AyuGramDesktop) (`Obsidian Stealth` UI, Vim navigation, low-RAM caches, AI dock) | [`config/ayugram-stealth/`](config/ayugram-stealth/), [`local/bin/ayugram-launch`](local/bin/ayugram-launch), [`config/worktrunk/deploy.example/AyuGramDesktop.toml`](config/worktrunk/deploy.example/AyuGramDesktop.toml) |
| **Music** | [`tmus`](https://github.com/gudkovWay/custom-tui-music) (`tmusd` daemon + `tmus` TUI/CLI, Quickshell `Tmus.qml`, MPRIS, SNI) | [`config/tmus/`](config/tmus/), [`systemd/user/tmusd.service`](systemd/user/tmusd.service) |
| **Editors & shell** | Neovim (Lua) · Zed · Fish · Starship · Kitty · Alacritty | [`config/nvim/`](config/nvim/), [`config/zed/`](config/zed/), [`config/fish/`](config/fish/) |
| **Hardware & RGB** | [`shell-openrgb-sync`](https://github.com/gudkovWay/shell-openrgb-sync) · [`shell-gamepad-launcher`](https://github.com/gudkovWay/shell-gamepad-launcher) · `vader5d` | [`config/OpenRGB/`](config/OpenRGB/), [`config/vader5/`](config/vader5/), [`system/`](system/) |
| **Utilities** | `satty` · `cliphist` · `hyprsunset` · Lazygit · Yazi · btop · cava | [`config/satty/`](config/satty/), [`systemd/user/`](systemd/user/) |
| **Agent execution** | Worktrunk hooks · `guarded-run` cgroup v2 profiler · `wt ship` | [`config/worktrunk/`](config/worktrunk/) |

<br>

<a id="keybindings"></a>
<p align="center"><img src="./assets/headers/keybindings.svg" width="100%" alt="04 KEYBINDINGS — HYPRLAND LUA · QUICKSHELL IPC · MEDIA"></p>

<details>
<summary><b>Cheat sheet</b> — Hyprland &amp; Quickshell shortcuts (from <code>config/hypr/config/binds.lua</code> &amp; <code>quickshell.lua</code>)</summary>

<br>

#### Windows &amp; Workspaces
| Keys | Action |
|---|---|
| `Super + H / J / K / L` | Focus window (Vim directions; arrows also bound) |
| `Super + Shift + H / J / K / Right` | Move focused window |
| `Super + Q` / `Super + F` / `Super + A` | Close · Fullscreen · Toggle centered `1280×720` float |
| `Super + Tab` / `Super + Shift + Tab` | Quickshell 3D workspace overview / reverse |
| `Super + [0–9]` | Switch workspace (`1–10` on `DP-3`, `11–20` on `DP-2`) |
| `Super + Shift + [0–9]` / `Super + Ctrl + [0–9]` | Move window to workspace (follow / silent) |
| `Super + S` / `Super + Shift + S` | Toggle scratchpad (`special:magic`) / send window |

#### Shell, Panels &amp; Visuals
| Keys | Action |
|---|---|
| `Super + Space` / `Super + R` | Quickshell launcher |
| `Super + X` / `Super + I` | Quick settings panel |
| `Super + Z` / `Super + ,` | Shell settings |
| `Super + Shift + W` | Wallpaper picker (`skwd-wall-v2`) |
| `Super + Alt + [` / `]` | Previous / next wallpaper |
| `Super + Shift + N` | Toggle night mode |
| `Super + N` / `Super + Alt + D` | Notification center / Do Not Disturb |
| `Super + V` | Clipboard history (`cliphist`) |
| `Super + Shift + L` / `Super + Shift + P` | Lockscreen / Power menu |

#### Apps, Capture &amp; Media
| Keys | Action |
|---|---|
| `Super + Return` | Tern terminal |
| `Super + B` / `Super + E` / `Super + T` | Browser · File manager · AyuGram |
| `Super + G` | Game launcher (`filmstrip-picker --mode all`) |
| `Super + M` / `Super + Alt + M` / `Super + Shift + M` | Media shade · Music queue (`tmus`) · Wallpaper audio FX |
| `Super + Alt + A` | AI model limits panel |
| `Print` / `Super + Print` | Screenshot region / screen → `satty` |
| `Shift + Print` / `Super + Shift + Print` | Screen record region / monitor |
| `Super + P` | Color picker (`hyprpicker`) |

</details>

<br>

<a id="install"></a>
<p align="center"><img src="./assets/headers/install.svg" width="100%" alt="05 INSTALL — IDEMPOTENT SYMLINKS · PRIVATE OVERLAY"></p>

Requires Arch Linux / CachyOS with `systemd --user` (cgroup v2), `hyprland`, `quickshell`, `awww`, `fish`, `python3`, `git`, and `uwsm`.

```bash
git clone --recurse-submodules https://github.com/gudkovWay/.dotfiles.git ~/.dotfiles
~/.dotfiles/install.sh --dry-run   # preview symlinks & merges without changing $HOME
~/.dotfiles/install.sh             # apply public core (+ optional dotfiles-private overlay)
```

Existing differing regular files are never overwritten (`WARN` is printed; pass `--adopt` to link byte-identical files or `--no-private` to skip overlay auto-discovery).

> **Under the hood →** [Resource-aware development workflows, `guarded-run`, `wt ship`, and the public/private overlay model (`docs/worktrunk.md`)](docs/worktrunk.md)

---

<sub>Built with <a href="https://cachyos.org/">CachyOS</a>, <a href="https://hyprland.org/">Hyprland</a>, <a href="https://quickshell.org/">Quickshell</a>, <a href="https://github.com/noctalia-dev/noctalia">Noctalia</a>, <a href="https://github.com/stencil-hq/tern">Tern</a>, <a href="https://github.com/AyuGram/AyuGramDesktop">AyuGram</a>, <a href="https://github.com/can1357/oh-my-pi">OMP</a>, <a href="https://github.com/max-sixty/worktrunk">Worktrunk</a>, <a href="https://github.com/liixini/skwd-wall">skwd-wall</a>, <a href="https://codeberg.org/LGFae/awww">awww</a>, and <a href="https://github.com/BANANASJIM/flydigi-vader5">flydigi-vader5</a>.</sub>
