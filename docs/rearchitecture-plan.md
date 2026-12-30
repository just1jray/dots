# Plan: dots re-architecture

Date: 2026-12-24. Status: proposed. This is a plan only; nothing here is implemented.

It follows `docs/specs/2026-12-23-hardening.md`, whose six pull requests have all landed. That work made setup and update safe. This plan is about making them hard to break again.

## Summary

- `setup.sh` (1335 lines) and `update.sh` (787 lines) each carry their own logging, profile logic, link code and failure reporting. Most of the drift comes from that.
- The fix is to move shared code into `lib/`, one piece per pull request, with behavior tests already in place.
- NvChad and lazy.nvim stay. So do plain symlinks, bash 3.2 and the current profiles.
- Four bugs turned up while reading. They are steps 2, 3, 4 and 5 below and do not need the refactor.

## Mistakes that keep coming back

Taken from the fix commits in `git log`. Each one lists the check that would have caught it.

### 1. The same list or rule kept in two places

- `1cb52e1`: `scripts/` was missing from the Claude link list. `e2efe5c`: `eza` was in the Brewfile but not in the profile packages. `712a157` and #70: the README and cheatsheet no longer matched the repo.
- Still there: `detect_profiles` in `update.sh` names links by hand instead of reading `dots_link_table`. It leaves out Ghostty, the global gitignore, delta, aliases and others. With only Ghostty, the gitignore and the Claude hooks linked, `update.sh` picks `ai` and skips `minimal`.
- **Check:** a test that links each row of `dots_link_table` on its own and expects that row's profile to be detected. A second test compares the profile and package names in `--help` and the README with the code.

### 2. A step fails, or never runs, and the result still looks good

- `9403f1a`: nvm never loaded because the guard could not pass. `41ba7b6`: green review runs left no comment. #66: `additional_files` matched nothing and the hook tests were not in CI. #68: font and `jq` failures were not reported.
- Still there: with no `jq`, `setup.sh --profile ai` exits 1, but `update.sh --profile ai` prints "Update finished" and exits 0 without registering hooks.
- Still there: test suites are listed by hand in the workflow. #77 adds `tests/zshrc-regression.sh` and leaves it out of CI to avoid a conflict.
- **Check:** CI runs every `tests/*.sh` it finds and fails if it finds none. Each suite fails if a `test_*` function is missing from its `tests` array. Today both arrays are complete (63 and 45). For each step that can fail, one test breaks it and checks the exit code of both scripts.

### 3. macOS and Linux tools behave differently

- `ae3c6ab`: `stat -f` means something else on GNU. `3953b6f` and #68: `date` parsing in the status line. `c5841d8`: a Ghostty key renamed between versions.
- **Check:** `check-invariants.sh` flags `stat -f`, `stat -c`, `date -j`, `date -d`, `sed -i` and `readlink -f` unless the line has a waiver that names the fallback. The suites already run on both systems, so each flagged line also needs a test that reaches it.

### 4. Startup order in zsh and tmux

- `e6943c8`: `path_helper` moved the user's PATH back. `1c7f5e6`: zoxide started twice. `8cdac27`: Grok was only on PATH in interactive shells. `b4f5eab`: plugin load order broke the prompt. `10ef699`: Catppuccin options were set after the plugin loaded. #75 and #77 are open fixes of the same kind.
- CI only parses the zsh files. Two tests check line order by searching the text of `zshrc`, which does not show that a shell starts.
- **Check:** start real shells in a temporary HOME with stub plugins: `zsh -c`, `zsh -lc` and `zsh -ic`. Expect nothing on stderr and check the order of the first PATH entries. #77 has most of the harness.

### 5. Programs write into tracked files

- `abc473f`: btop saved UI changes to the repo. `bc3eb6d`: Ghostty wrote state beside its config. `f7e003c`: the Grok installer appended to `zshrc`. `.gitignore` also lists `claude/hooks/herdr-agent-state.sh`, written by another tool through the `~/.claude/hooks` link.
- The cause is linking a whole directory. Anything written there lands in the clone.
- **Check:** the invariants script lists the directories in `dots_link_table` (`ghostty`, `nvim`, `claude/hooks`, `claude/scripts`) and fails on a new one that is not on an allowed list with a reason. See decision 2.

### 6. Cleanup and guards that guess

- #67: cleanup had to stop inferring that a user's hook was stale. #68: hooks moved aside by setup went quiet. `cd48268` and #69: the force-push hook misread commands twice.
- **Check:** already mostly covered by the HOME snapshot tests and the hook test matrix. Keep two rules: delete only what is on an explicit list, and every hook bug adds a case to the matrix before the fix.

## Boundaries

What each part owns, and what it must not do:

| Part | Owns | Must not |
| --- | --- | --- |
| `setup.sh` | Flags, order of steps, first install | Hold link, profile or logging code |
| `update.sh` | Pull, re-run after a pull, order of steps | Install packages or ask questions |
| `lib/ui.sh` (new) | `log_*`, `command_exists`, `record_failure`, final summary | Know about profiles |
| `lib/profiles.sh` (new) | Profile names, validation, `profile_active`, detection | Change anything on disk |
| `lib/links.sh` | The link table and one link function | Decide policy; the caller passes it |
| `lib/packages.sh` (new) | brew, apt, Starship installer, package lists | Link configs |
| `lib/plugins.sh` (new) | Zinit, TPM, Neovim: install and refresh | Edit plugin lists |
| `lib/rex.sh`, `claude-hooks.sh`, `cursor-config.sh`, `agent-skills.sh` | One tool each, as now | Define their own logging or counters |
| `zsh/`, `nvim/`, `tmux/` and other configs | Settings only | Depend on `lib/`, except `lib/dots-root.sh` |

Rules for all of `lib/`:

- Files define functions and constants. Sourcing one does nothing visible.
- The script that sources them sets `DRY_RUN`, `DOTS_REPO_DIR` and `PROFILES`. No other globals go in.
- `lib/dots-root.sh` stays separate because zsh sources it too.

Two differences between setup and update are deliberate and must survive:

- **Foreign files.** Setup backs up a file or link it does not own, then replaces it. Update leaves it alone and warns. The shared link function takes this as an argument (`backup` or `keep`).
- **Self-update.** `update.sh` loads fully before `main` runs, and re-runs itself when the pull changed `update.sh` or `lib/`. If shared code ever moves elsewhere, that path has to be added to `reexec_if_updated`.

## Steps

One micro PR each, in this order. Refactor steps change no output, and the current suites must pass without edits to their assertions.

**Before starting:** settle #73 to #78. #73 and #78 both edit `setup.sh`, and #77 and #78 both edit `zshrc`. #73 also copies `configure_noninteractive_git` into `setup.sh`, which step 6 removes again.

### Checks and bug fixes

1. **`chore/ci-run-all-suites`**: run every `tests/*.sh`, fail on none found, and check the `tests` arrays. Keep the job names, since the ruleset refers to them.
2. **`fix/test-brew-escape`**: `find_brew` tries `/opt/homebrew` and `/usr/local` even when PATH is restricted, so a sandboxed run on a Mac can install real packages. This happened while writing this plan. Add an override for the search paths, like `REX_APT_ETC`, and set it in both suites.
3. **`fix/update-missing-jq`**: make `update.sh` record the failure as setup does. See decision 1.
4. **`fix/detect-profiles-from-table`**: detect from `dots_link_table`, with the per-row test. Any `full` row means `full`.
5. **`fix/shell-indent-editorconfig`**: Neovim formats shell files on save with `shfmt`. With NvChad's 2-space default and no `.editorconfig`, saving `setup.sh` would re-indent a 4-space file. Add an `.editorconfig` for shell files. Run `shfmt -d` first and put the remaining diff size in the pull request.

### Shared code

6. **`chore/lib-ui`**: move logging, `command_exists` and `configure_noninteractive_git`. Setup uses `echo -e` and update uses `printf`; keep `printf`.
7. **`chore/lib-failures`**: one `record_failure` with names. This replaces the four counters in `update.sh`, so its summary says what failed and not only how many. This one changes output, so its assertions change too. Also move the `install_cursor_cli_config` wrapper, which both scripts define, into `lib/cursor-config.sh`.
8. **`chore/lib-profiles`**: move names, validation, `profile_active` and detection.
9. **`chore/one-link-function`**: merge `link_item` and `ensure_link` behind the `backup` or `keep` argument. This is the riskiest step. First add tests that run both scripts over the same cases: missing, correct, old checkout, foreign link, dangling link, real file, real directory.
10. **`chore/lib-packages`**: move brew, apt and font code. Moves only.
11. **`chore/lib-plugins`**: put install and refresh for TPM and Neovim side by side, so both use `</dev/null` and report failures the same way.

### Configs

12. **`chore/zsh-startup-test`**: the real-shell test from mistake 4, built on #77.
13. **`chore/nvim-parse-check`**: CI has no Neovim check. Parse `nvim/**/*.lua` and run `stylua --check`. No plugin install, no change to NvChad or lazy.nvim. See decision 4.
14. **`chore/portable-commands-check`**: the invariant from mistake 3.
15. **`chore/linked-dirs-check`**: the invariant from mistake 5, after decision 2.

Stop after any step and the repo is still in a good state. Steps 1 to 5 are worth doing even if the rest is dropped.

## Decisions for J Ray

1. **Should update fail when `jq` is missing?** Recommended: yes for `ai` and `full`, matching setup. A machine without `jq` would start exiting 1 until it is installed.
2. **Link `claude/hooks` file by file instead of as a directory?** Recommended: yes, as its own pull request. User hooks would stay in place, and other tools would stop writing into the clone. The cost is a migration for machines that already have the directory link. `nvim` and `ghostty` can stay as directories.
3. **Should a plain `update.sh` detect `remote`?** Today it needs the flag unless `full` is linked. Recommended: yes, when the Tailscale drop-in has the "Written by dots" header. Fits after step 8.
4. **How far should the Neovim check go?** Recommended: parse and format only. A headless start would catch more, but it downloads NvChad on each run, and with `lazy-lock.json` untracked it can fail for reasons outside this repo.
5. **When can the old `llm/skills` pruning go?** Carried over from the hardening spec. It needs confirmation that every machine has run `update.sh`.
6. **Delete `add-bats-tests` and `claude/stow-dotfiles-evaluation-42Mqb`?** Both are January branches for a different test framework and dotfile manager. Recommended: delete, since this plan keeps the bash suites and symlinks.

## Not in this plan

- Moving off NvChad or lazy.nvim, or tracking `lazy-lock.json`.
- chezmoi, stow, Ansible or bats.
- New profiles, new tools, or theme changes. Catppuccin Mocha stays everywhere.
- Rewriting `lib/rex.sh`. It is long but self-contained and well tested.

## Done when

- `setup.sh` and `update.sh` define no function that the other also defines, apart from `main` and `print_usage`.
- Adding a config means one line in `dots_link_table` plus the file.
- Both suites pass on macOS bash 3.2 and Ubuntu, and each new test has been seen to fail against the broken code.
