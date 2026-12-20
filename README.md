<div align="center">

# .dotfiles

A personal Wayland desktop built around **Hyprland (Lua)** and **Quickshell**.

<p>
  <img src="./assets/badges/cachyos.svg" height="28" alt="CachyOS">
  <img src="./assets/badges/hyprland.svg" height="28" alt="Hyprland Lua">
  <img src="./assets/badges/quickshell.svg" height="28" alt="Quickshell">
  <img src="./assets/badges/tern.svg" height="28" alt="Tern">
  <img src="./assets/badges/worktrunk.svg" height="28" alt="Worktrunk">
</p>

<a href="./assets/desktop.webp"><img src="./assets/showcase.gif" width="100%" alt="Hyprland + Quickshell live desktop showcase"></a>

<br><br>

<a href="#gallery"><kbd>&ensp;Gallery&ensp;</kbd></a>&ensp;
<a href="#fetch"><kbd>&ensp;Fetch&ensp;</kbd></a>&ensp;
<a href="#stack"><kbd>&ensp;Stack&ensp;</kbd></a>&ensp;
<a href="#keybindings"><kbd>&ensp;Keybindings&ensp;</kbd></a>&ensp;
<a href="#install"><kbd>&ensp;Install&ensp;</kbd></a>&ensp;
<a href="./docs/worktrunk.md"><kbd>&ensp;Worktrunk&ensp;</kbd></a>

</div>

---

<a id="gallery"></a>

## Gallery

<table>
  <tr>
    <td width="50%" align="center">
      <a href="./assets/desktop.webp"><img src="./assets/desktop.webp" alt="Tiled Hyprland desktop with Quickshell bar, live wallpaper, pixfetch, btop and hyprland.lua"></a>
      <br><sub><b>Desktop</b> — Hyprland Lua · Quickshell bar · live wallpaper</sub>
    </td>
    <td width="50%" align="center">
      <a href="./assets/quicksettings.webp"><img src="./assets/quicksettings.webp" alt="Quickshell QuickSettings card styled with live wallpaper accent"></a>
      <br><sub><b>Quick settings</b> — Wallpaper-matched accent controls</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" align="center">
      <a href="./assets/wallpaper-picker.webp"><img src="./assets/wallpaper-picker.webp" alt="Quickshell WallpaperPicker carousel over live wallpaper"></a>
      <br><sub><b>Wallpaper picker</b> — Carousel preview over live engine</sub>
    </td>
    <td width="50%" align="center">
      <a href="./assets/overview.webp"><img src="./assets/overview.webp" alt="Quickshell 3D CoverFlow workspace overview"></a>
      <br><sub><b>Overview</b> — 3D CoverFlow workspace switcher</sub>
    </td>
  </tr>
</table>

<a id="fetch"></a>

<div align="center">
  <br>
  <img src="./assets/fetch.png" width="72%" alt="pixfetch system summary inside Tern on CachyOS + Hyprland">
</div>

---

<a id="stack"></a>

## What's inside

| Component | Implementation | Config / Repo |
|---|---|---|
| **Compositor** | Hyprland configured in Lua (`hyprland.lua` + `config/*.lua`) | [`config/hypr/`](config/hypr/) |
| **Desktop shell** | Quickshell (primary) · Noctalia (fallback) | [`config/hypr/config/quickshell.lua`](config/hypr/config/quickshell.lua), [`config/noctalia/`](config/noctalia/) |
| **Wallpapers** | `awww-daemon` + [`skwd-wall`](https://github.com/gudkovWay/skwd-wall) / [`skwd-paper`](https://github.com/gudkovWay/skwd-paper) | [`config/hypr/config/autostart.lua`](config/hypr/config/autostart.lua) |
| **Terminal & AI** | [`Tern`](https://github.com/gudkovWay/tern) (Rail layout, ACP) · [`tern-companion`](https://github.com/gudkovWay/tern-companion) · OMP | [`config/tern/`](config/tern/), [`omp/`](omp/), [`agents/skills/`](agents/skills/) |
| **Editors & shell** | Neovim (Lua) · Zed · Fish · Starship · Kitty · Alacritty | [`config/nvim/`](config/nvim/), [`config/zed/`](config/zed/), [`config/fish/`](config/fish/) |
| **Hardware & RGB** | [`shell-openrgb-sync`](https://github.com/gudkovWay/shell-openrgb-sync) · [`shell-gamepad-launcher`](https://github.com/gudkovWay/shell-gamepad-launcher) · `vader5d` | [`config/OpenRGB/`](config/OpenRGB/), [`config/vader5/`](config/vader5/), [`system/`](system/) |
| **Utilities** | `satty` · `cliphist` · `hyprsunset` · Lazygit · Yazi · btop · cava | [`config/satty/`](config/satty/), [`systemd/user/`](systemd/user/) |
| **Agent execution** | Worktrunk hooks · `guarded-run` cgroup v2 profiler · `wt ship` | [`config/worktrunk/`](config/worktrunk/) |

---

<a id="keybindings"></a>

## Keybindings

<details>
<summary><b>Cheat sheet</b> — Hyprland &amp; Quickshell shortcuts (from <code>config/hypr/config/binds.lua</code> &amp; <code>quickshell.lua</code>)</summary>

<br>

#### Windows &amp; Workspaces
| Keys | Action |
|---|---|
| `Super + H / J / K / L` | Focus window (Vim directions; arrows also bound) |
| `Super + Shift + H / J / K / Right` | Move focused window |
| `Super + Q` / `Super + F` / `Super + A` | Close · Fullscreen · Toggle centered `1280×720` float |
| `Super + Tab` / `Super + Shift + Tab` | Quickshell workspace overview / reverse |
| `Super + [0–9]` | Switch workspace (`1–10` on `DP-3`, `11–20` on `DP-2`) |
| `Super + Shift + [0–9]` / `Super + Ctrl + [0–9]` | Move window to workspace (follow / silent) |
| `Super + S` / `Super + Shift + S` | Toggle scratchpad (`special:magic`) / send window |

#### Shell, Panels &amp; Visuals
| Keys | Action |
|---|---|
| `Super + Space` / `Super + R` | Quickshell launcher |
| `Super + X` / `Super + I` | Quick settings panel |
| `Super + Z` / `Super + ,` | Shell settings |
| `Super + Shift + W` | Wallpaper picker (`skwd-wall`) |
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

---

<a id="install"></a>

## Install

Requires Arch Linux / CachyOS with `systemd --user` (cgroup v2), `hyprland`, `quickshell`, `awww`, `fish`, `python3`, `git`, and `uwsm`.

```bash
git clone --recurse-submodules https://github.com/gudkovWay/.dotfiles.git ~/.dotfiles
~/.dotfiles/install.sh --dry-run   # preview symlinks & merges without changing $HOME
~/.dotfiles/install.sh             # apply public core (+ optional dotfiles-private overlay)
```

Existing differing regular files are never overwritten (`WARN` is printed; pass `--adopt` to link byte-identical files or `--no-private` to skip overlay auto-discovery).

> **Under the hood →** [Resource-aware development workflows, `guarded-run`, `wt ship`, and the public/private overlay model (`docs/worktrunk.md`)](docs/worktrunk.md)

---

## Credits

Built with [CachyOS](https://cachyos.org/), [Hyprland](https://hyprland.org/), [Quickshell](https://quickshell.org/), [Noctalia](https://github.com/noctalia-dev/noctalia), [Tern](https://github.com/stencil-hq/tern), [OMP](https://github.com/can1357/oh-my-pi), [Worktrunk](https://github.com/max-sixty/worktrunk), [skwd-wall](https://github.com/liixini/skwd-wall), [awww](https://codeberg.org/LGFae/awww), and [flydigi-vader5](https://github.com/BANANASJIM/flydigi-vader5).
