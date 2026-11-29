# dots ⚫️🔵🔴⚪️

[![ShellCheck](https://github.com/just1jray/dots/actions/workflows/shellcheck.yml/badge.svg)](https://github.com/just1jray/dots/actions/workflows/shellcheck.yml)

A collection of dotfiles to make my life at the command line easier (or harder).

Found, borrowed, stolen, picked, and pulled from peers, colleagues, blogs, forums, posts, AI, Claude, and more. Refined through daily use at home, on the job, and remotely.

Used across various platforms for various things.

---

## ✨ Features

- 🎨 **Catppuccin Mocha theme** across Ghostty, Starship, fzf, and Neovim on every OS
- ⚙️ **Automated setup** with intelligent backup and symlink management
- 💻 **Platform-specific profiles** for macOS and Linux
- 🚀 **Modern tooling** with Starship prompt, Zinit plugin manager, and NVChad
- ⌨️ **Vi mode** keybindings in zsh for modal editing
- 🐂 **[herdr](https://herdr.dev)** as the daily agent/terminal workspace (Brewfile); tmux config remains for `full` when you still want it
- 🦖 **[Rex](https://www.superlogical.com/rex/docs/installation)** terminal multiplexer (closed beta) with its own Tailscale device, through the `remote` profile (and `full`)
- 📋 **[eza](https://github.com/eza-community/eza)**-backed `ll` / `la` / jump+list aliases (`dev`, `src`, `dots`) with icons when installed
- 🤖 **Claude Code configuration** with custom skills and git safety hooks

## 🔧 Tools & Prerequisites

**Required:**
- 🔗 **[Git](https://git-scm.com/)** - Version control (required for setup and plugin management)
- 🐚 **[zsh](https://www.zsh.org/)** - Shell (recommended as default shell)
- 📥 **curl** or **wget** - For downloading plugins

**🍎 macOS:**
- 🍺 **[Homebrew](https://brew.sh/)** - Package manager for Apple Silicon (`/opt/homebrew`) and Intel (`/usr/local`). The curated `Brewfile` installs daily-driver apps via `./setup.sh --brew` or `brew bundle`. Profile setup itself only installs zsh, git, and Starship (plus Neovim, tmux, and a font for `full`).

**Recommended:**
- 👻 **[Ghostty](https://ghostty.org/)** - Fast, feature-rich terminal emulator
- 🔤 **[JetBrains Mono Nerd Font](https://www.nerdfonts.com/font-downloads)** - Nerd Font with icon support (required for prompt and eza icons)
- 🌟 **[Starship](https://starship.rs/)** - Fast, customizable cross-shell prompt
- 📝 **[Neovim](https://neovim.io/)** - Modern vim with [NVChad](https://nvchad.com/) configuration
- 🐂 **[herdr](https://herdr.dev)** - Terminal workspace manager for AI coding agents (preferred over tmux day-to-day)
- 🦖 **[Rex](https://www.superlogical.com/rex/docs/installation)** - Superlogical's terminal multiplexer. Installed by the `remote` profile (and `full`); see [Rex](#-rex)
- 📋 **[eza](https://github.com/eza-community/eza)** - Modern `ls` with colors, icons, and git status (`ll` / `la` / `lt`)
- 🔍 **[fzf](https://github.com/junegunn/fzf)** - Fuzzy finder for command history and file search
- 📂 **[zoxide](https://github.com/ajeetdsouza/zoxide)** - Smarter cd command

**Optional:**
- 🪟 **[tmux](https://github.com/tmux/tmux)** - Still linked and TPM-managed for the `full` profile; herdr is the primary multiplexer now
- 🎨 **[vivid](https://github.com/sharkdp/vivid)** - LS_COLORS generator (Catppuccin theme; used when `eza` is absent or for plain `ls`)
- 📡 **[mosh](https://mosh.org/)** - Mobile shell for better remote connections
- 🐍 **[pyenv](https://github.com/pyenv/pyenv)** - Python version manager
- 📦 **[nvm](https://github.com/nvm-sh/nvm)** - Node version manager
- 🥟 **[Bun](https://bun.sh/)** - Fast JavaScript runtime and package manager
- 🤖 **[Claude Code](https://docs.anthropic.com/en/docs/claude-code)** - AI-powered coding assistant CLI
- 🖱️ **[Cursor CLI](https://cursor.com/docs/cli/overview)** - Agent CLI whose portable preferences are safely merged into the live config (`jq` required)

*The setup script installs [Zinit](https://github.com/zdharma-continuum/zinit) (shallow clone) for the `minimal` profile. NVChad and Tmux Plugin Manager run only for `full`. `eza` installs with the `minimal` profile (apt on Linux; skipped where apt lacks it, e.g. Debian 12). `herdr` comes from the Brewfile (`./setup.sh --brew`). `nvim/lazy-lock.json` is gitignored on purpose: Neovim plugin versions drift per machine.*

## 🖥️ Platforms

- 🍎 macOS (Apple Silicon and Intel)
- 🐧 Linux, including Raspberry Pi and Linux VMs or containers

`./setup.sh` uses Homebrew on macOS and apt on Linux when `apt-get` is present. If apt is not the manager, setup says so and does not guess. Linuxbrew is used only with `--brew`. There is no Windows or WSL-specific path, and no iPadOS/Blink profile.

---

## 📦 Installation

### ✅ Check Prerequisites

Run this command to check which tools are installed:

```bash
for cmd in git zsh curl wget starship nvim herdr rex eza fzf zoxide; do command -v $cmd >/dev/null && echo "✓ $cmd" || echo "✗ $cmd"; done
```

### 🚀 Quick Start

```bash
git clone https://github.com/just1jray/dots.git ~/Developer/src/dots
cd ~/Developer/src/dots
./setup.sh
```

`~/Developer/src/dots` is only the default location. Any clone path works: `./setup.sh` links the directory you are in, and `./update.sh` uses the clone that contains the script.

### 🎛️ Setup Script Options

```bash
./setup.sh [options]

Options:
  -h, --help              Show help message
  -f, --force             Force overwrite without backup
  -n, --dry-run           Preview changes without applying
  -s, --skip-plugins      Skip plugin installation
  -c, --check-nvchad      Check NVChad installation status
  -i, --install-font      Install JetBrains Mono Nerd Font
  -y, --yes               Continue when commands are missing (no prompt)
  -b, --brew              Install the Brewfile with Homebrew. On Linux this chooses Linuxbrew
  -p, --profile <name>    Install a specific profile (repeatable, stackable)

Profiles:
  minimal   Shell essentials: zsh, starship, git, ghostty (default)
  ai        AI tools: Claude Code config, agent skills, Cursor CLI
  full      Everything: minimal, ai, and remote, plus vim, tmux, Neovim, opencode, and a Nerd Font
  remote    Remote access: Rex and its own Tailscale device

`minimal` installs zsh, git, and Starship. `full` also installs Neovim, tmux, and JetBrains Mono Nerd Font. pyenv, nvm, Bun, Claude, and Ghostty stay optional. macOS uses Homebrew (Apple Silicon or Intel). Linux uses apt (as root, or through `sudo`; a non-terminal run needs passwordless `sudo`), or Linuxbrew only when `--brew` is passed. Starship is not in Debian or Ubuntu repositories, so setup installs it with the official installer into `~/.local/bin`.

Setup exits `1` when a required profile package could not be installed on any OS (a failed `brew install`, a failed `apt-get install`, or a failed fallback installer). Every other step still runs first. A missing package manager is only a warning; install it and re-run.
```

### 🔄 Update

From the clone, in any directory:

```bash
./update.sh
```

`./update.sh`:

1. `git pull --ff-only` in the clone that contains the script
2. Recreates missing symlinks and relinks links that point into this or
   another `dots` checkout (a directory containing `setup.sh` and
   `zsh/zshrc`, including clones made before this command existed).
   Existing files and unrelated symlinks, including ambiguous dangling
   links, are left alone and reported.
3. Refreshes only the plugin managers the active profile uses

Update removes a symlink only when it is dangling *and* points into a `dots`
checkout at a path this repo used to ship (for example a skill from the old
`llm/skills` layout). A link that still resolves is never removed, even if this
clone no longer has the file; it is reported instead.

| Profile | Plugin managers |
| --- | --- |
| `minimal` | Zinit |
| `full` | Zinit, TPM, and Neovim (Lazy) |
| `ai` | none |
| `remote` | none; re-syncs Rex's Tailscale drop-in if dots wrote one (also part of `full`) |

`minimal` does not refresh TPM or Neovim. The script never reads from the terminal, so a non-TTY run cannot hang on a prompt. If no profile is linked yet, update assumes `minimal` (the setup default).

```bash
./update.sh --dry-run
./update.sh --profile ai
./update.sh --profile full
./update.sh --profile remote
```

`remote` has no symlinks, so a plain `./update.sh` finds it only through `full`; on a `minimal` host with Rex, pass `--profile remote`. Update never adds Tailscale on its own: it only re-syncs a `~/.config/systemd/user/rex.service.d/tailscale.conf` that setup wrote, keeping its device name and allow flag, and only when the result differs (for example after the package's `ExecStart` changes). Then it runs `systemctl --user daemon-reload`. With no drop-in (setup ran with `DOTS_REX_TAILSCALE=0`) or a hand-written one, it prints a hint and changes nothing. It never installs Rex, touches apt, or restarts a running server, and a stopped server stays stopped. `apt upgrade` upgrades Rex itself.

Exit status is `0` only when every step succeeded. A failed `git pull`, plugin
refresh, or relink is reported at the end and exits `1`, but the remaining
steps still run. `--dry-run` exits `1` when it finds a relink the real run
could not perform.

The `dots` shortcut jumps to the linked clone. It uses `~/Developer/src/dots` only when that clone cannot be detected. Override it with `DOTS_DIR`.

### 📋 What the Setup Script Does

0. 📦 **Installs profile packages**. `minimal`: zsh, git, Starship. `full`: also Neovim, tmux, and a Nerd Font. macOS uses Homebrew. Linux uses apt, or Linuxbrew only with `--brew`.
1. 🍺 **Installs Homebrew packages** from `Brewfile` (only with `--brew`)
2. 🦖 **Installs Rex and its Tailscale device** for `remote` and `full`. See [Rex](#-rex)
3. 📁 **Creates necessary directories** for configs and plugins
4. 💾 **Backs up existing configs** (unless `--force` is used)
5. 🔗 **Symlinks config files** to proper locations:
   - `~/.zshrc` → `zsh/zshrc`
   - `~/.config/starship.toml` → `starship/starship.toml`
   - `~/.config/nvim/` → `nvim/`
   - `~/.tmux.conf` → `tmux/tmux.conf`
   - `~/.vimrc` → `vim/vimrc`
   - `~/.claude/hooks` → `claude/hooks`
   - `~/.claude/scripts` → `claude/scripts`
   - `~/.claude/CLAUDE.md` → `claude/CLAUDE.md`
   - Skills: clones the private [agent-skills](https://github.com/just1jray/agent-skills) repo to `~/Developer/src/agent-skills` and runs its `scripts/install.sh`, which symlinks each skill into every installed agent (Claude Code, Codex, Gemini, Cursor, Copilot, OpenCode). `update.sh` fast-forwards that clone. Override with `AGENT_SKILLS_REPO` / `AGENT_SKILLS_DIR`.
6. 🔀 **Merges Cursor CLI preferences** from `cursor/cli-config.json` into `~/.cursor/cli-config.json` for `ai` and `full`. Tracked preferences win; live authentication, caches, permissions, and other machine state are preserved.
7. 🔌 **Installs Zinit** plugin manager for zsh (shallow clone, on first shell launch)
8. 📝 **Installs NVChad** for Neovim only when the `full` profile is active
9. 🪟 **Installs Tmux Plugin Manager** (TPM) and plugins only for `full` (not the unused tmux-battery clone)
10. 💻 **Loads platform-specific profiles** based on OS

## 🛠️ Customization

### 💻 Platform-Specific Settings

The zshrc automatically loads platform-specific profiles:
- 🍎 **macOS**: Sources `~/.config/zsh/profile-macos` and initializes Homebrew (`brew shellenv`) for Apple Silicon or Intel
- 🐧 **Linux**: Sources `~/.config/zsh/profile-linux`. Starship stays on Catppuccin Mocha. Linuxbrew is loaded only after `./setup.sh --brew`

Work tools in `zsh/profile-work` (GAM, Tailscale Jamf) are not sourced on every machine. Opt in from the gitignored host file `~/.config/zsh/hosts`:

```bash
export DOTS_LOAD_WORK=1
```

Anything else that is specific to one machine (company setup scripts, gcloud, extra aliases) goes in `~/.config/zsh/local.zsh`. The zshrc sources it near the end, after the plugins and the prompt, so its settings win. It is a plain file outside the repo. `~/.zshrc` is a symlink to the tracked `zsh/zshrc`, so when an installer appends to `~/.zshrc`, move those lines into `local.zsh`. Only interactive shells read it: a PATH entry that scripts or `ssh host cmd` also need goes in `zsh/zshenv` (`add_to_path` skips directories that don't exist). Git-specific overrides (identity, credential helpers, `maintenance.repo`) go in `~/.gitconfig.local`.

### 🌟 Starship Prompt

Edit `starship/starship.toml` to customize your prompt. The palette is Catppuccin Mocha on macOS and Linux. `STARSHIP_CONFIG` points at `~/.config/starship.toml` and is not unset on Linux.

### 👻 Ghostty

The `ghostty/config` theme is Catppuccin Mocha on every OS. macOS-only keys (`macos-titlebar-style`, blur, and `cmd` chords) live in `ghostty/macos` and are linked only on Darwin, so a Linux Ghostty still starts with the Mocha theme.

Setup applies its normal backup rules to both `~/.config/ghostty` and the
macOS app config before linking: regular files get a timestamped `.old_*`
copy, directories get a timestamped `.backup_*` copy, and existing symlinks
are replaced without a backup. `--force` removes regular files or directories
instead of backing them up.

- ⚡ **Quick terminal** - Toggle terminal with `ctrl+`` ` (requires Ghostty 1.1+, macOS global bind)
- ✂️ **macOS split keybindings** (`ghostty/macos`):
  - `cmd+shift+enter` - Horizontal split
  - `cmd+opt+enter` - Vertical split
  - `cmd+d` - Close split

### 📝 NVChad

Customize Neovim by editing files in `nvim/lua/`. Plugin versions are per machine: `nvim/lazy-lock.json` is gitignored so updates are not pinned to one lockfile.
- `chadrc.lua` - NVChad theme and UI settings
- `options.lua` - Vim options
- `mappings.lua` - Custom keybindings
- `plugins/` - Plugin configurations

### 🦖 Rex

[Rex](https://www.superlogical.com/rex/docs/installation) is in closed beta. `./setup.sh` installs it with the `remote` profile, which `full` includes. `minimal` and `ai` never install it:

```bash
./setup.sh --profile full                        # everything, Rex included
./setup.sh --profile minimal --profile remote    # a lean host you still want to reach
```

`remote` is its own profile because it does more than add config: it runs a long-lived server and puts the machine on the tailnet. Re-running setup is safe. `./update.sh --profile remote` (or `full`) re-syncs the Tailscale drop-in setup wrote, and `apt upgrade` upgrades Rex. Set `DOTS_SKIP_REX=1` to skip Rex on a machine, including under `full`.

**🐧 Linux (Debian, Ubuntu, Raspberry Pi OS; amd64 and arm64).** Setup does what the official `install.sh` does for apt, as separate steps you can read in `lib/rex.sh`:

1. Downloads `https://pkgs.superlogical.com/rex/keys/rex-archive-keyring.gpg`, checks its fingerprint is `E28636AC71905C6DDE40C1EDFAA6B80F641307A7`, and saves it to `/etc/apt/keyrings/rex-archive-keyring.gpg`. Installs `gnupg` first if `gpg` is missing.
2. Writes `/etc/apt/sources.list.d/rex.sources` for the `stable` channel. Rex has no stable release yet, so until it does setup uses `preview` and says so. Once stable ships, the next setup run switches to it, and a machine on stable never goes back to preview.
3. Writes `/etc/apt/preferences.d/rex`. Debian and Ubuntu ship an unrelated Perl tool also called `rex`, (R)?ex; the pin makes apt take Rex from Superlogical and never install the other one.
4. Runs `apt-get update` and `apt-get install rex`, after checking apt's candidate comes from Superlogical's repo. Later upgrades come with normal `apt upgrade`.
5. Enables the personal server for your user: `systemctl --user enable --now rex.socket`, which starts the user `rex.service` on first connect, and `loginctl enable-linger $USER` so it keeps running after you log out. A host that already runs `rex.service` directly (the unit's documented alternative to the socket) is left that way. The server listens on its local unix socket, `/run/user/<uid>/rex/server.sock`.
6. Writes the user drop-in `~/.config/systemd/user/rex.service.d/tailscale.conf`, which repeats the package's `ExecStart` with `--tailscale --tailscale-hostname <short hostname>-rex` added (`host-rex`, `host2-rex`), then runs `systemctl --user daemon-reload`. A running server is not restarted, because that ends the programs in its terminals; setup says to run `systemctl --user restart rex.service` when that's fine. The file starts with a `# Written by dots` header. Setup overwrites its own file in place and backs up anything else (a hand-written `tailscale.conf`) to `tailscale.conf.old_<date>` first. It warns when another `rex.service.d/*.conf`, such as `systemctl --user edit`'s `override.conf`, also sets `ExecStart`, since one of them loses its flags.

Other architectures (such as 32-bit `armhf`) and non-apt systems are skipped with a message. Steps 5 and 6 need your systemd user manager. Setup finds it through `/run/user/<uid>` when `XDG_RUNTIME_DIR` is unset (as under `sudo -iu`, `su`, or cron); if it still can't reach one, it warns and exits `1`. As root it warns and skips them; run setup as your own user. Root and sudo are needed for steps 1 to 4; without a terminal, sudo must not ask for a password.

**🌐 Tailscale.** This is Rex's [built-in Tailscale](https://www.superlogical.com/rex/docs/linux/remote-access.md#built-in-tailscale): each server is its own tailnet device, `<host>-rex`, reached at `https://<host>-rex.<tailnet>.ts.net`, and the machine doesn't need `tailscaled`. It doesn't use `tailscale serve`, whose `:443` is already taken on some hosts by other services. Only the Tailscale user who owns the device can connect. The tailnet needs MagicDNS and HTTPS certificates.

The first sign-in is interactive and nothing is stored in this repo. Once the server runs with the flags, run `rex server tailscale login` and open the link (it's also in `rex --autostart=false server status --json`). Setup and update print the link when a running server is waiting for one. They never ask a stopped server, because connecting to `rex.socket` would start it. The server keeps its login after that.

| Variable | Effect |
| --- | --- |
| `DOTS_REX_TAILSCALE=0` | Install Rex but skip Tailscale. An existing drop-in is left alone, and update won't add one |
| `DOTS_REX_TAILSCALE_HOSTNAME=name` | Device name instead of `<short hostname>-rex` |
| `DOTS_REX_TAILSCALE_ALLOW_TAILNET_MEMBERS=1` | Adds `--tailscale-allow-tailnet-members`: anyone your tailnet ACLs allow, not only you. Off by default; `=0` turns it off again |

The device name and allow flag stick: later setup and update runs keep what the drop-in already has until you set one of these variables.

**🍎 macOS: manual step.** Install Rex for Mac yourself. It runs its own server, so there is no launchd or systemd unit to manage. It has no Homebrew cask and no scripted installer, so setup only checks for `Rex.app` and prints a reminder when it's missing:

1. Sign in to the [Rex docs](https://www.superlogical.com/rex/docs/installation) with Discord (beta testers) and download Rex for Mac.
2. Move `Rex.app` to `/Applications` and open it.
3. For Tailscale, open **Settings > Server > Tailscale**: turn on **Serve over Tailscale**, set **Preferred Hostname** to `<host>-rex` (a Mac named `host2` uses `host2-rex`), keep **Limit access to your Tailscale account** on, and sign in. Setup prints these steps with the name filled in. The app saves these settings; `rex server tailscale on` would last only until the server restarts. The CLI inside the app is `~/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex`.

**🐚 Shell.** Rex puts its own `rex` first in `PATH` and sets `REX_BIN_DIR` in its terminals. The very end of `zsh/zshrc`, after `local.zsh`, puts `REX_BIN_DIR` back at the front, so `rex` always matches the server even if `local.zsh` changes `PATH`.

### 🤖 Claude Code

The dotfiles include Claude Code configuration in `claude/`. Skills live in the separate [agent-skills](https://github.com/just1jray/agent-skills) repo so every agent shares them:

- 🪝 **claude/hooks/** - Custom hook scripts
  - `stop-hook-git-check.sh` - Git safety hook that prevents closing sessions with uncommitted/unpushed changes
    - To leave intentional local edits uncommitted, list their paths (one per line, relative to the repo root, globs and `#` comments allowed) in `.claude-stop-hook-ignore` (committed, shared by every clone) or `.git/info/stop-hook-ignore` (this clone only)
- 📜 **claude/scripts/** - Helper scripts (e.g., `context-bar.sh`)
- 🧠 **Skills** - installed from agent-skills by `setup.sh` / `update.sh` (see its README)
- 🏠 **llm/devices.env.template** - Device inventory template for the homelab skills

The setup script creates `~/.claude/` as a directory and symlinks individual items into it. This allows Claude's ephemeral runtime data to coexist with your dotfiles config, and lets skills from other sources live alongside repo-managed ones.

**Note:** Claude Code will create additional files in `~/.claude/` for session data, plans, and other runtime state. These are managed by Claude and not tracked in this dotfiles repository.

### 🖱️ Cursor CLI

`cursor/cli-config.json` tracks portable Cursor CLI preferences, including `approvalMode: auto-review`, Vim mode, display settings, sandbox settings, attribution, and a status line that reuses `~/.claude/scripts/context-bar.sh`. Setup and update shallow-merge those preferences into `~/.cursor/cli-config.json` with `jq` for the `ai` and `full` profiles.

The live file is never symlinked because Cursor also writes authentication, caches, timestamps, and other machine state there. Merge failures leave it untouched, and symlink targets are refused. The command allowlist (`permissions`) is deliberately not tracked or applied, so interactive permissions remain local.

---

Open to suggestions, feedback, pull requests, forks, and/or ridicule.
