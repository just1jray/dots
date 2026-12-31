# Cheatsheet

Quick reference for what this setup adds or changes. For the tools themselves, see `git help`, `:Tutor` in Neovim, and `man tmux`.

---

## Zsh

### Modes & keybinds

| Key | Does | Notes |
| --- | --- | --- |
| `Esc` | Normal mode | Vi mode is enabled. |
| `Ctrl-p` | History search backward | Searches previous commands. |
| `Ctrl-n` | History search forward | Searches next commands. |
| `Alt-w` | `kill-region` | Only works if a region is selected. See below. |
| `Esc Esc` | Toggle `sudo` | From OMZP::sudo. Uses `sudo -e` for editor commands. |

**Kill region**
- Select text on the command line, then press `Alt-w` to delete it.
- Steps: set a mark (`Ctrl-Space` or `Ctrl-@`), move cursor to select, then `Alt-w`.

### Shell aliases (custom)

| Alias | Expands to | Purpose |
| --- | --- | --- |
| `zfig` | `$EDITOR ~/.zshrc` | Edit zshrc. |
| `zfresh` | `exec zsh` | Restart zsh with the current config. |
| `efresh` | function | Reload tmux config, then restart zsh. |
| `dev` | `cd ~/Developer && ll` | Jump + list (eza via `ll` when installed). |
| `src` | `cd ~/Developer/src && ll` | Jump + list (eza via `ll` when installed). |
| `dots` | `cd "$(dots_root)" && ll` | Jump to this clone. Defaults to `~/Developer/src/dots`. |
| `docs` | `cd ~/Documents` | Jump. |
| `dl` | `cd ~/Downloads` | Jump. |
| `dt` | `cd ~/Desktop` | Jump. |
| `..` / `...` / `....` | `cd ..` etc | Quick up navigation. |
| `-` | `cd -` | Back to previous directory. |
| `ll` | `eza -la --git` | Long list with git status (falls back to `ls -lah`). |
| `la` | `eza -la` | Long list (falls back to `ls -la`). |
| `lt` | `eza --tree --level=2` | Tree view, 2 levels, respects `.gitignore` (eza only). |
| `c` | `claude` | Claude Code CLI. |
| `clear`, `cls` | `printf` escape codes | Clear the screen and keep scrollback. |
| `path` | show `$PATH` entries | One per line. |
| `myip` | `curl -s ifconfig.me` | External IP. |
| `activate` | `source ./venv/bin/activate` | Python venv. |
| `mkvenv` | function | Create venv if missing. |

### Tmux helpers (shell)

| Alias | Does |
| --- | --- |
| `t` / `sesh` | Attach or create tmux session named `sesh`. |
| `treset` | Rebuild the `sesh` session (optional `-c` clears resurrect state). |
| `tfresh` | Reload `~/.tmux.conf`. |

---

## Git

### Core aliases (from `git/gitconfig`)
Use as `git <alias>`.

| Alias | Expands to | Purpose |
| --- | --- | --- |
| `st` | `status -sb` | Short status. |
| `co` | `checkout` | Checkout branch/file. |
| `cob` | `checkout -b` | Create branch. |
| `br` | `branch` | List branches. |
| `ci` | `commit` | Commit. |
| `cm` | `commit -m` | Commit with message. |
| `df` | `diff` | Working tree diff. |
| `dfc` | `diff --cached` | Staged diff. |
| `lg` | `log --oneline --graph --decorate` | Compact history graph. |
| `last` | `log -1 HEAD --stat` | Last commit details. |

---

## Neovim / Vim

### Your config basics

| Item | Value |
| --- | --- |
| Leader key | `Space` |
| Enter command-line | `;` |
| Exit insert | `jk` |
| Theme | Catppuccin (NVChad) |
| Plugin manager | `lazy.nvim` |

### NVChad specifics (from your config)

| Feature | Enabled | Where |
| --- | --- | --- |
| LSP servers | `lua_ls`, `bashls`, `jsonls`, `html`, `cssls` | `nvim/lua/configs/lspconfig.lua` |
| Formatters (on save) | `stylua` for Lua, `shfmt` for sh and bash | `nvim/lua/configs/conform.lua` |
| Plugins | minimal custom set | `nvim/lua/plugins/init.lua` |

### Moving between splits and tmux panes

| Keys | Action |
| --- | --- |
| `Ctrl-h/j/k/l` | left / down / up / right, across Neovim splits and tmux panes |
| `Ctrl-\` | previous split or pane |

### Plugins

Add a plugin to `nvim/lua/plugins/init.lua`, then run `:Lazy sync`. `:Lazy` lists what is installed.

---

## Tmux

### Prefix
- Prefix is **`Ctrl-a`**.

### Pane & window movement

| Keys | Action |
| --- | --- |
| `Prefix + h/j/k/l` | move between panes |
| `Alt + arrows` | move between panes (no prefix) |
| `Shift + Left/Right` | previous / next window (no prefix) |
| `Alt + Shift + h/l` | previous / next window (no prefix) |
| `Ctrl-h/j/k/l` | move between panes and Neovim splits (no prefix) |

### Splits

| Keys | Action |
| --- | --- |
| `Prefix + "` | new pane below |
| `Prefix + %` | new pane to the right |

### Copy mode (vi)

| Keys | Action |
| --- | --- |
| `Prefix + [` | enter copy mode |
| `v` | start selection |
| `Ctrl-v` | block selection |
| `y` | copy and exit |

### Session save/restore

| Keys | Action |
| --- | --- |
| `Prefix + S` | save session (resurrect) |
| `Prefix + R` | restore session |

### Plugins in use
- `tpm`, `tmux-sensible`, `tmux-resurrect`, `tmux-continuum`, `tmux-yank`, `vim-tmux-navigator`, `catppuccin/tmux`.

---

## Starship prompt

| Item | Value |
| --- | --- |
| Theme | Catppuccin Mocha |
| Git status | enabled by Starship (no OMZ git) |
| Config file | `starship/starship.toml` |

---

## Tooling quick hits

### Node / npm / nvm

| Item | Behavior |
| --- | --- |
| Node | The nvm default version is on `PATH` from the start |
| nvm | Lazy-loaded on first use of `nvm` (or of `node`/`npm`/`npx` when no default is installed) |

### Bun

| Item | Behavior |
| --- | --- |
| Completions | Auto-loaded from `~/.bun/_bun` if present |

### Pyenv

| Item | Behavior |
| --- | --- |
| Init | Runs if `pyenv` exists |

### fzf + fzf-tab

| Item | Behavior |
| --- | --- |
| fzf | Auto-init when installed |
| fzf-tab | Enabled, with previews for `cd` / zoxide |

### zoxide

| Item | Behavior |
| --- | --- |
| `cd` | Enhanced jumping based on history |

---

## Ghostty

| Item | Notes |
| --- | --- |
| Config | `ghostty/config` (theme). macOS keys: `ghostty/macos`. |
| Quick terminal (macOS) | Toggle with ``ctrl+` `` from any app |
| Splits (macOS) | `cmd+shift+enter` (right), `cmd+opt+enter` (down) |
| Close split (macOS) | `cmd+d` |

---

## Claude Code

| Item | Location |
| --- | --- |
| Hooks | `claude/hooks/` |
| Scripts | `claude/scripts/` |
| Skills | [agent-skills](https://github.com/just1jray/agent-skills) repo |
| Homelab device template | `llm/devices.env.template` |

---

## Setup / maintenance

| Task | Command |
| --- | --- |
| Install (minimal, default) | `./setup.sh` |
| Install full (includes remote) | `./setup.sh --profile full` |
| Assume yes (no prompt) | `./setup.sh --yes` |
| Install AI tools | `./setup.sh --profile ai` |
| Combine profiles | `./setup.sh --profile minimal --profile ai` |
| Rex + its Tailscale device | `./setup.sh --profile minimal --profile remote` |
| Dry run | `./setup.sh --dry-run` |
| Install font | `./setup.sh --install-font` (also automatic for `full`) |
| Check NVChad | `./setup.sh --check-nvchad` |
| Work tools | `export DOTS_LOAD_WORK=1` in `~/.config/zsh/hosts` |
| Machine-local zsh / git settings | `~/.config/zsh/local.zsh` (interactive shells), `~/.gitconfig.local` |
| Update (pull, relink, plugins) | `./update.sh` |
| Update dry run | `./update.sh --dry-run` |
| Update AI tools | `./update.sh --profile ai` |
| Update full profile | `./update.sh --profile full` |
| Re-sync Rex Tailscale drop-in | `./update.sh --profile remote` |
| Rex Tailscale first sign-in | `rex server tailscale login` |
| Reload zsh | `zfresh` or `efresh` |
| Reload tmux | `tfresh` |
