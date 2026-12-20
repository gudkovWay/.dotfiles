# .dotfiles

A Wayland workstation built for software engineering and parallel AI agents.

`CachyOS` · `Hyprland (Lua)` · `Quickshell` · `Tern` · `OMP` · `Worktrunk`

---

## Overview

Personal Linux desktop and engineering environment designed around two constraints: a responsive, keyboard-first Wayland desktop configured as real code, and predictable local execution when running multiple AI coding agents, compilers, and test suites in parallel.

- [The desktop](#the-desktop) — Lua-driven Hyprland, Quickshell shell, wallpaper & hardware sync
- [The development environment](#the-development-environment) — Tern, OMP, shared agent skills, editors
- [Resource-aware execution](#resource-aware-execution) — Worktrunk hooks and `guarded-run` persistent cgroup v2 profiler
- [Public core, private overlay](#public-core-private-overlay) — Clean separation of public configs, private repos, and local keys
- [Installation](#installation) — Dry-run, adoption, private overlay, and verification gates
- [Repository layout](#repository-layout) — Directory map and submodules

---

## The desktop

Hyprland is configured in **Lua** ([`config/hypr/hyprland.lua`](config/hypr/hyprland.lua)) split into focused modules (`monitors`, `workspaces`, `windowrules`, `binds`, `quickshell`, `autostart`, `gaming`, `agent_workspace_gallery`, `system_design_frame`). **Quickshell** serves as the primary desktop shell (bar, launcher, notifications, OSD, lockscreen, media shade, overview), with **Noctalia** configurations kept intact as a documented fallback.

Desktop visuals extend into physical hardware: wallpaper palettes drive GTK/Qt/terminal/editor themes, [`noctalia-openrgb-sync`](https://github.com/gudkovWay/noctalia-openrgb-sync) pushes Material You accents to OpenRGB devices, and `vader5d` handles custom Flydigi Vader 5 Pro gamepad layers and udev integration.

| Component | Implementation | Path |
|---|---|---|
| Compositor | Hyprland (Lua config + `hyprpm` plugins) | [`config/hypr/`](config/hypr/) |
| Desktop shell | Quickshell (primary) · Noctalia (fallback) | [`config/hypr/config/quickshell.lua`](config/hypr/config/quickshell.lua), [`config/noctalia/`](config/noctalia/) |
| Wallpapers | `awww-daemon` + [`skwd-wall`](https://github.com/gudkovWay/skwd-wall) | [`config/hypr/config/autostart.lua`](config/hypr/config/autostart.lua) |
| Screenshots & clipboard | `satty` + `wl-paste` / `cliphist` | [`config/satty/`](config/satty/) |
| Night light & RGB | `hyprsunset` + `night-mode.timer` + OpenRGB sync | [`systemd/user/`](systemd/user/), [`config/OpenRGB/`](config/OpenRGB/) |
| Gamepad & hardware | `vader5d` + udev rules + gamepad cover launcher | [`config/vader5/`](config/vader5/), [`system/`](system/) |
| Theming | Material You / Nibelung Dark across GTK 3/4, Qt 5/6, Rofi | [`config/gtk-3.0/`](config/gtk-3.0/), [`config/gtk-4.0/`](config/gtk-4.0/), [`config/qt6ct/`](config/qt6ct/) |

---

## The development environment

The daily workspace centers on **Tern** — a native Rust GPU terminal running in `Rail` layout (`dark-celestial`, `MonaspiceKr Nerd Font Mono`, `tmux`-style `Ctrl-a` prefix) with automatic ACP agent blocks, canvas views, and memory-board search wired directly into keybindings ([`config/tern/settings.json`](config/tern/settings.json)).

Agent behavior is shared cleanly across tools:
- **OMP** (`omp/`): hooks (`context-reanchor`), engineering rules (`heavy-jobs-resource-guard`, `git-history`, `verdict-first`, `artifact-hygiene`), custom skills, and Herdr local-file helpers.
- **Cross-harness skills** (`agents/skills/`): reusable skills symlinked into `~/.agents/skills/`.
- **Agent window isolation**: `hypr-agent-guard` + `windowrules.lua` keep spawned agent/headless windows off the active workspace.

| Role | Choice | Path |
|---|---|---|
| Primary terminal | Tern (Rust native, Rail layout, ACP) | [`config/tern/`](config/tern/) |
| Secondary terminals | Kitty · Alacritty | [`config/kitty/`](config/kitty/), [`config/alacritty/`](config/alacritty/) |
| Editors | Neovim (Lua + smoke suite) · Zed · Micro | [`config/nvim/`](config/nvim/), [`config/zed/`](config/zed/), [`config/micro/`](config/micro/) |
| Shell & prompt | Fish (CachyOS base) · Starship | [`config/fish/`](config/fish/), [`config/starship.toml`](config/starship.toml) |
| TUI utilities | Lazygit · Yazi · btop · cava · fastfetch | [`config/lazygit/`](config/lazygit/), [`config/yazi/`](config/yazi/), [`config/btop/`](config/btop/) |

---

## Resource-aware execution

> **Disposable worktrees. Persistent resource knowledge.**
>
> Each heavy job learns from previous executions, even after its Git worktree is removed or the machine reboots.

Running parallel AI agents across linked Git worktrees makes local builds, typechecks, and test suites collide easily — either freezing the desktop or starving concurrent runs with stale static guesses. [`config/worktrunk/projects/`](config/worktrunk/projects/) solves this with **`guarded-run`**: a deterministic `systemd` / cgroup v2 admission controller and persistent per-job RAM profiler.

```mermaid
flowchart TD
    A["Worktrunk / AI agents"] --> B["guarded-run"]
    P[("Persistent job profiles")] --> B
    B --> C{"Resource admission"}
    C -->|"Insufficient budget"| D["Queue / defer (exit 75)"]
    D --> C
    C -->|"Admitted"| E["systemd / cgroup v2 scope"]
    E --> F["Build · Test · Typecheck"]
    F --> G["Record memory.peak & OOM events"]
    G --> P
```

### How it works

1. **Repo-shared persistent profiles**: Profiles live outside any repository or worktree under `$XDG_STATE_HOME/omp-heavy-jobs/profiles.json`, keyed by `(git-common-dir, --job)` (falling back to a command digest when `--job` is omitted). All linked worktrees of a repository share learned memory profiles across `wt cleanup` and reboots.
2. **Real cgroup v2 feedback**: Every run executes inside a dedicated transient scope under `omp-heavy.slice` with verified `MemoryHigh` (soft reclaim/throttling pressure), `MemoryMax` (hard cap), `MemorySwapMax=0`, `TasksMax`, `CPUQuota`, and `IOWeight`. After exit, `guarded-run` records actual `memory.peak`, `pids.peak`, and `memory.events` (`oom_kill`).
3. **Adaptive sizing & OOM recovery**: Learned profiles adapt both upward and downward as workloads evolve across a decaying recent window. An observed OOM raises an `oom_floor` so retries are not under-provisioned, and clears that floor after consecutive clean runs.
4. **Shared admission & Node heap alignment**: Before launching or expanding an elastic job, admission checks live `MemAvailable` minus a reserved host floor and all currently unused memory promises across active scopes. For Node workloads, `NODE_OPTIONS` (`--max-old-space-size`) is automatically bounded inside the admitted cgroup limit.

<details>
<summary>Usage example & Worktrunk hook suite</summary>

```bash
# Run a profiled elastic job (learns real memory.peak under --job label)
~/.config/worktrunk/projects/guarded-run \
  --job typecheck:web \
  --need 3G --elastic --ceiling 6G --wait 60 \
  -- npm run typecheck
```

Reusable hooks in [`config/worktrunk/projects/`](config/worktrunk/projects/):
- `guarded-run`, `resource_guard.py`, `resource_policy.py`, `resource_executor.py` — cgroup v2 admission controller, elastic scaler, and persistent `ProfileStore`
- `deps-bootstrap` — isolated dependency bootstrap for fresh worktrees
- `project-environment`, `dev-session`, `ui-session`, `dev_support.py` — profile-driven dev/UI lifecycle reading optional local project definitions (`~/.config/worktrunk/projects.local.json`)
- `post-merge-cleanup` — fail-closed worktree cleanup with pluggable repository registry hooks
- `branch-name-limit` — configurable branch-length guard (`WORKTREE_BRANCH_LIMIT`, `WORKTREE_BRANCH_PREFIX`)

Policy constants and tests live in [`config/worktrunk/projects/resource_policy.py`](config/worktrunk/projects/resource_policy.py) and [`config/worktrunk/projects/tests/`](config/worktrunk/projects/tests/).

</details>

---

## Public core, private overlay

This repository contains only portable, public configuration. Private repository registries, work-specific Worktrunk `[projects.*]` mappings, host-specific overrides, and shell abbreviations live in a separate private repository overlaid at install time.

```mermaid
flowchart LR
    PUB["Public .dotfiles: desktop · shell · Worktrunk core"] --> INST["install.sh"]
    PRIV["Optional dotfiles-private/: overlays & local config"] --> INST
    KEYS["Local-only keys/ (never committed)"] -.->|"runtime env"| FISH["Fish / CLI tools"]
    INST --> HOME["~/.config · ~/.local/bin · ~/.omp/agent · ~/.agents"]
    INST --> WT["Merged ~/.config/worktrunk/config.toml"]
```

- **Config merging**: [`install.sh`](install.sh) concatenates `config/worktrunk/config.toml.example` with an optional private `config/worktrunk/config.local.toml` into `~/.config/worktrunk/config.toml`.
- **Secrets boundary**: `.gitignore` is a convenience, never a security guarantee. Raw API keys stay strictly outside Git (referenced via `DOTFILES_PRIVATE_KEYS_DIR` or `${XDG_CONFIG_HOME:-$HOME/.config}/dotfiles-private/keys`), and [`scripts/audit-public.py`](scripts/audit-public.py) runs as a fail-closed gate scanning tracked files and symlink targets for hardcoded `/home/<user>` paths, private IPs, token literals, personal emails, plus optional external regex rules via `--denylist` / `DOTFILES_AUDIT_DENYLIST`.
- **Reference template**: See [`dotfiles-private.example/`](dotfiles-private.example/) for the expected private overlay structure.

---

## Installation

### Requirements

- Arch Linux / CachyOS with `systemd --user` (cgroup v2 enabled)
- Core tools for the full stack: `hyprland`, `quickshell`, `awww`, `fish`, `python3`, `git`, `uwsm` (optional: `tern`, `omp`, `worktrunk`, `neovim`, `satty`, `cliphist`)

### Quickstart

```bash
git clone --recurse-submodules https://github.com/gudkovWay/.dotfiles.git ~/.dotfiles

# Preview every symlink and config merge without mutating $HOME
~/.dotfiles/install.sh --dry-run

# Apply public core (+ auto-overlay ~/.config/dotfiles-private or ../dotfiles-private if present)
~/.dotfiles/install.sh
```

Useful installer flags:
- `--dry-run` — print planned `link`, `adopt`, and `merge` actions without modifying files
- `--adopt` — replace an existing regular file with a symlink only when byte-for-byte identical
- `--no-private` — skip automatic `dotfiles-private` overlay discovery

Existing regular files that differ are never overwritten (`WARN` is printed instead).

### Verification

```bash
# Fail-closed public leak & portability audit
python3 ~/.dotfiles/scripts/audit-public.py

# Installer, private-keys boundary, and Neovim smoke tests
~/.dotfiles/tests/install-smoke.sh
~/.dotfiles/tests/private-keys-smoke.sh

# Worktrunk resource guard & persistent profile unit tests
python3 -m unittest discover -s ~/.dotfiles/config/worktrunk/projects/tests
```

---

## Repository layout

| Path | Contents |
|---|---|
| [`config/`](config/) | Desktop, terminal, editor, shell, hardware, and Worktrunk core configurations |
| [`local/bin/`](local/bin/) | User helper scripts (`qs`, `noctalia-session`, `noctalia-lyrics`, local model wrappers) |
| [`omp/`](omp/) | Public OMP hooks, engineering rules, custom skills, and Herdr helpers |
| [`agents/skills/`](agents/skills/) | Cross-harness agent skills linked into `~/.agents/skills/` |
| [`systemd/user/`](systemd/user/) | Portable `%h`-based user units (`night-mode`, `hyprsunset`, local AI helpers) |
| [`system/`](system/) | System-level udev rules and service templates (`vader5d@.service`, `wake-on-space.service`) |
| [`dotfiles-private.example/`](dotfiles-private.example/) | Blueprint for private Worktrunk/agent overlays and local key layout |
| [`scripts/audit-public.py`](scripts/audit-public.py) | Fail-closed leak, symlink, and portability scanner |
| [`tests/`](tests/) | Installer, Neovim, skill asset, and resource-guard test suites |
| [`vendor/`](.gitmodules) | Submodules ([`noctalia-gamepad-launcher`](https://github.com/gudkovWay/noctalia-gamepad-launcher), [`noctalia-openrgb-sync`](https://github.com/gudkovWay/noctalia-openrgb-sync)) |

---

## Credits

Built on top of [CachyOS](https://cachyos.org/), [Hyprland](https://hyprland.org/), [Quickshell](https://quickshell.org/), [Noctalia](https://github.com/noctalia-dev/noctalia), [Tern](https://github.com/stencil-hq/tern), [OMP](https://github.com/can1357/oh-my-pi), [Worktrunk](https://github.com/max-sixty/worktrunk), [skwd-wall](https://github.com/liixini/skwd-wall), [awww](https://codeberg.org/LGFae/awww), and [flydigi-vader5](https://github.com/BANANASJIM/flydigi-vader5).
