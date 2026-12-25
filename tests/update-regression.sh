#!/usr/bin/env bash

set -euo pipefail

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
ORIGINAL_PATH=$PATH
JQ_BIN=$(command -v jq)
TEST_ROOT=$(mktemp -d)
trap 'rm -rf "$TEST_ROOT"' EXIT

pass_count=0
failure_count=0

fail() {
    printf 'not ok - %s\n' "$1" >&2
    exit 1
}

assert_eq() {
    local expected=$1
    local actual=$2
    local message=$3
    [ "$expected" = "$actual" ] || fail "$message (expected '$expected', got '$actual')"
}

assert_contains() {
    local needle=$1
    local file=$2
    local message=$3
    if ! grep -F -- "$needle" "$file" >/dev/null; then
        fail "$message (missing '$needle')"
    fi
}

assert_not_contains() {
    local needle=$1
    local file=$2
    local message=$3
    if grep -F -- "$needle" "$file" >/dev/null; then
        fail "$message (unexpected '$needle')"
    fi
}

count_matches() {
    grep -c -F "$1" "$2" || true
}

new_case() {
    local name=$1
    local tool
    CASE_ROOT="$TEST_ROOT/$name"
    HOME="$CASE_ROOT/home"
    FAKE_BIN="$CASE_ROOT/bin"
    OUTPUT="$CASE_ROOT/output"
    mkdir -p "$HOME" "$FAKE_BIN"
    export HOME
    PATH="$FAKE_BIN:$ORIGINAL_PATH"
    export PATH
    # The suite must never reach the real plugin managers, package managers,
    # or the network. setup.sh installs profile packages, so stub those too.
    unset ZINIT_HOME AGENT_SKILLS_DIR AGENT_SKILLS_REPO
    DOTS_SKIP_REX=1
    export DOTS_SKIP_REX
    for tool in git nvim tmux zsh sudo apt-get apt-cache brew; do
        printf '#!/bin/bash\nexit 0\n' >"$FAKE_BIN/$tool"
        chmod +x "$FAKE_BIN/$tool"
    done
}

make_old_checkout() {
    local root=$1
    mkdir -p "$root/lib" "$root/zsh" "$root/btop/themes"
    : >"$root/setup.sh"
    : >"$root/lib/dots-root.sh"
    : >"$root/zsh/zshrc"
    : >"$root/btop/btop.conf"
    : >"$root/btop/themes/catppuccin_mocha.theme"
}

# A checkout cloned before lib/dots-root.sh existed.
make_legacy_checkout() {
    local root=$1
    mkdir -p "$root/zsh" "$root/vim"
    : >"$root/setup.sh"
    : >"$root/zsh/zshrc"
    : >"$root/vim/vimrc"
}

# A Linux (arm64) host named host with Rex installed and a running user
# rex.service. systemctl, apt, and rex calls are logged to $TOOL_LOG.
fake_rex_host() {
    unset DOTS_SKIP_REX XDG_CONFIG_HOME DOTS_REX_TAILSCALE DOTS_REX_TAILSCALE_HOSTNAME \
        DOTS_REX_TAILSCALE_ALLOW_TAILNET_MEMBERS
    TOOL_LOG="$CASE_ROOT/tools.log"
    REX_USER_UNIT="$CASE_ROOT/rex.service"
    REX_RUN_USER_BASE="$CASE_ROOT/run"
    REX_DROPIN="$HOME/.config/systemd/user/rex.service.d/tailscale.conf"
    export TOOL_LOG REX_USER_UNIT REX_RUN_USER_BASE
    : >"$TOOL_LOG"
    # Not REX_DEFAULT_EXEC_START, so the tests show the unit is really parsed.
    printf '%s\n' '[Service]' 'ExecStart=/usr/bin/rex server run --log-format text --max-sessions 9' \
        >"$REX_USER_UNIT"
    printf '%s\n' '#!/bin/bash' 'echo arm64' >"$FAKE_BIN/dpkg"
    printf '%s\n' '#!/bin/bash' 'printf "rex %s\n" "$*" >>"$TOOL_LOG"' >"$FAKE_BIN/rex"
    chmod +x "$FAKE_BIN/dpkg" "$FAKE_BIN/rex"
    printf '%s\n' '#!/bin/bash' 'case "${1:-}" in -n) echo host.lan ;; *) echo Linux ;; esac' \
        >"$FAKE_BIN/uname"
    printf '%s\n' '#!/bin/bash' 'case "${1:-}" in -un) echo jray ;; *) echo 1000 ;; esac' >"$FAKE_BIN/id"
    printf '%s\n' '#!/bin/bash' 'printf "systemctl %s\n" "$*" >>"$TOOL_LOG"' 'exit 0' >"$FAKE_BIN/systemctl"
    local tool
    for tool in sudo apt-get; do
        printf '%s\n' '#!/bin/bash' "printf '$tool %s\\n' \"\$*\" >>\"\$TOOL_LOG\"" >"$FAKE_BIN/$tool"
    done
    chmod +x "$FAKE_BIN/uname" "$FAKE_BIN/id" "$FAKE_BIN/systemctl" "$FAKE_BIN/sudo" "$FAKE_BIN/apt-get"
}

# A drop-in as an earlier setup wrote it, with an older package ExecStart.
# $1 is the extra flags after --tailscale.
write_dots_dropin() {
    mkdir -p "$(dirname "$REX_DROPIN")"
    printf '%s\n' \
        "# Written by dots (lib/rex.sh). Re-run setup to change it; edits are replaced." \
        "# Rex's built-in Tailscale: this server is its own tailnet device." \
        '[Service]' 'ExecStart=' \
        "ExecStart=/usr/bin/rex server run --log-format text --tailscale $1" >"$REX_DROPIN"
}

assert_no_backups() {
    local old
    for old in "$REX_DROPIN".old_*; do
        [ ! -e "$old" ] || fail "$1"
    done
}

run_update() {
    set +e
    "$BASH" "$REPO_ROOT/update.sh" "$@" >"$OUTPUT" 2>&1
    UPDATE_STATUS=$?
    set -e
}

# Restrict PATH to the fake bin so a tool removed from it is truly absent.
restrict_path_to_fake_bin() {
    local tool
    for tool in bash readlink dirname basename mkdir ln rm grep ls; do
        [ -e "$FAKE_BIN/$tool" ] || ln -s "$(command -v "$tool")" "$FAKE_BIN/$tool"
    done
    PATH="$FAKE_BIN"
    export PATH
}

test_unrelated_symlink_is_preserved() {
    new_case unrelated-link
    mkdir -p "$CASE_ROOT/user"
    : >"$CASE_ROOT/user/zshrc"
    ln -s "$CASE_ROOT/user/zshrc" "$HOME/.zshrc"

    run_update --profile minimal

    assert_eq "0" "$UPDATE_STATUS" "unrelated symlink should not fail the update"
    assert_eq "$CASE_ROOT/user/zshrc" "$(readlink "$HOME/.zshrc")" \
        "unrelated symlink should remain unchanged"
    assert_contains "Leaving unrelated symlink in place: $HOME/.zshrc" "$OUTPUT" \
        "preservation should be reported"
}

test_old_checkout_is_detected_and_relinked() {
    new_case old-checkout
    local old_root="$CASE_ROOT/old-dots"
    make_old_checkout "$old_root"
    ln -s "$old_root/zsh/zshrc" "$HOME/.zshrc"

    run_update

    assert_eq "0" "$UPDATE_STATUS" "valid old checkout should relink cleanly"
    assert_contains "Active profiles: minimal" "$OUTPUT" "minimal profile should be detected"
    assert_eq "$REPO_ROOT/zsh/zshrc" "$(readlink "$HOME/.zshrc")" \
        "old checkout link should point to the current clone"
}

test_unrelated_dangling_suffix_is_rejected() {
    new_case unrelated-dangling
    ln -s "$CASE_ROOT/not-a-checkout/zsh/zshrc" "$HOME/.zshrc"

    run_update

    assert_eq "0" "$UPDATE_STATUS" "unrelated dangling link should not fail the update"
    assert_eq "$CASE_ROOT/not-a-checkout/zsh/zshrc" "$(readlink "$HOME/.zshrc")" \
        "suffix-only dangling link should remain unchanged"
    assert_contains "Leaving unrelated symlink in place: $HOME/.zshrc" "$OUTPUT" \
        "ambiguous dangling link should be reported"
}

test_dangling_claude_parent_is_controlled_failure() {
    new_case dangling-claude
    ln -s "$CASE_ROOT/missing-claude" "$HOME/.claude"

    run_update --profile ai

    assert_eq "1" "$UPDATE_STATUS" "dangling Claude parent should produce final failure"
    assert_eq "$CASE_ROOT/missing-claude" "$(readlink "$HOME/.claude")" \
        "dangling Claude parent should remain unchanged"
    assert_contains "Cannot relink Claude config through dangling symlink: $HOME/.claude" "$OUTPUT" \
        "dangling parent should have a clear error"
    assert_contains "relink failure" "$OUTPUT" "relink failure should reach final summary"
}

test_resolving_claude_parent_is_used() {
    new_case resolving-claude
    mkdir -p "$CASE_ROOT/cloud-claude"
    ln -s "$CASE_ROOT/cloud-claude" "$HOME/.claude"

    run_update --profile ai

    assert_eq "0" "$UPDATE_STATUS" "resolving Claude parent should remain usable"
    assert_eq "$CASE_ROOT/cloud-claude" "$(readlink "$HOME/.claude")" \
        "resolving Claude parent should remain unchanged"
    [ -L "$CASE_ROOT/cloud-claude/CLAUDE.md" ] || \
        fail "Claude config should be linked through the parent symlink"
}

test_btop_old_checkout_is_detected_and_relinked() {
    new_case btop-relink
    local old_root="$CASE_ROOT/old-dots"
    make_old_checkout "$old_root"
    mkdir -p "$HOME/.config/btop/themes"
    ln -s "$old_root/btop/btop.conf" "$HOME/.config/btop/btop.conf"
    ln -s "$old_root/btop/themes/catppuccin_mocha.theme" \
        "$HOME/.config/btop/themes/catppuccin_mocha.theme"

    run_update

    assert_eq "0" "$UPDATE_STATUS" "btop links from an old checkout should relink"
    assert_contains "Active profiles: full" "$OUTPUT" "btop should identify the full profile"
    assert_eq "$REPO_ROOT/btop/btop.conf" "$(readlink "$HOME/.config/btop/btop.conf")" \
        "btop config should point to current clone"
    assert_eq "$REPO_ROOT/btop/themes/catppuccin_mocha.theme" \
        "$(readlink "$HOME/.config/btop/themes/catppuccin_mocha.theme")" \
        "Catppuccin Mocha btop theme should point to current clone"
}

test_relink_failures_are_aggregated() {
    new_case relink-failure
    cat >"$FAKE_BIN/ln" <<EOF
#!/usr/bin/env bash
if [ "\${*: -1}" = "$HOME/.zshrc" ]; then
    exit 1
fi
exec /bin/ln "\$@"
EOF
    chmod +x "$FAKE_BIN/ln"

    run_update --profile minimal

    assert_eq "1" "$UPDATE_STATUS" "a relink failure should produce final nonzero status"
    [ -L "$HOME/.gitconfig" ] || fail "safe links after a failed relink should still be created"
    assert_contains "Failed to link: $REPO_ROOT/zsh/zshrc -> $HOME/.zshrc" "$OUTPUT" \
        "failed relink should be reported"
    assert_contains "1 relink failure(s)" "$OUTPUT" \
        "relink failure count should reach final summary"
}

test_stale_managed_child_is_pruned() {
    new_case stale-child
    local old_root="$CASE_ROOT/old-dots"
    make_old_checkout "$old_root"
    mkdir -p "$old_root/llm/commands" "$HOME/.claude/commands"
    ln -s "$old_root/llm/commands/removed.md" "$HOME/.claude/commands/removed.md"

    run_update --profile ai

    assert_eq "0" "$UPDATE_STATUS" "stale managed child should prune cleanly"
    [ ! -L "$HOME/.claude/commands/removed.md" ] || \
        fail "stale link proven to belong to an old checkout should be removed"
    assert_contains "Pruned stale managed symlink: $HOME/.claude/commands/removed.md" "$OUTPUT" \
        "managed stale-link pruning should be reported"
}

test_links_to_removed_zsh_profiles_are_pruned() {
    new_case removed-profiles
    local zsh_dir="$HOME/.config/zsh"
    mkdir -p "$zsh_dir"
    ln -s "$REPO_ROOT/zsh/profile-macos" "$zsh_dir/profile-macos"
    ln -s "$CASE_ROOT/mine" "$zsh_dir/profile-linux"

    run_update --profile minimal

    assert_eq "0" "$UPDATE_STATUS" "pruning the old profile link should succeed"
    [ ! -L "$zsh_dir/profile-macos" ] || fail "the dangling link into this clone should be removed"
    assert_eq "$CASE_ROOT/mine" "$(readlink "$zsh_dir/profile-linux")" \
        "a link that does not point into a dots checkout must stay"
}

test_neovim_refresh_failure_is_aggregated() {
    new_case nvim-failure
    printf '#!/bin/bash\nexit 1\n' >"$FAKE_BIN/nvim"
    chmod +x "$FAKE_BIN/nvim"

    run_update --profile full

    assert_eq "1" "$UPDATE_STATUS" "a Neovim refresh failure should produce final nonzero status"
    assert_contains "Neovim plugin refresh failed." "$OUTPUT" "Neovim failure should be reported"
    assert_contains "1 plugin refresh failure(s)" "$OUTPUT" \
        "refresh failure count should reach final summary"
}

test_legacy_checkout_without_lib_is_relinked() {
    new_case legacy-checkout
    local old_root="$CASE_ROOT/legacy-dots"
    make_legacy_checkout "$old_root"
    ln -s "$old_root/zsh/zshrc" "$HOME/.zshrc"
    ln -s "$old_root/vim/vimrc" "$HOME/.vimrc"

    run_update

    assert_eq "0" "$UPDATE_STATUS" "legacy checkout should relink cleanly"
    assert_contains "Active profiles: full" "$OUTPUT" \
        "vimrc from a legacy checkout should identify the full profile"
    assert_eq "$REPO_ROOT/zsh/zshrc" "$(readlink "$HOME/.zshrc")" \
        "legacy zshrc link should point to the current clone"
    assert_eq "$REPO_ROOT/vim/vimrc" "$(readlink "$HOME/.vimrc")" \
        "legacy vimrc link should point to the current clone"
}

test_resolving_managed_link_is_not_pruned() {
    new_case resolving-managed
    local old_root="$CASE_ROOT/old-dots"
    make_old_checkout "$old_root"
    mkdir -p "$old_root/llm/commands" "$HOME/.claude/commands"
    : >"$old_root/llm/commands/local-only.md"
    ln -s "$old_root/llm/commands/local-only.md" "$HOME/.claude/commands/local-only.md"

    run_update --profile ai

    assert_eq "0" "$UPDATE_STATUS" "a resolving managed link should not fail the update"
    assert_eq "$old_root/llm/commands/local-only.md" \
        "$(readlink "$HOME/.claude/commands/local-only.md")" \
        "managed link with an intact target must not be pruned"
    assert_contains \
        "Leaving managed symlink whose source is missing from this clone: $HOME/.claude/commands/local-only.md" \
        "$OUTPUT" "skipped prune should be reported"
}

test_dry_run_reports_relink_failures() {
    new_case dry-run-failure
    ln -s "$CASE_ROOT/missing-claude" "$HOME/.claude"

    run_update --dry-run --profile ai

    assert_eq "1" "$UPDATE_STATUS" "dry run should exit nonzero when the real run would fail"
    assert_contains "Dry run found 1 relink failure(s). No changes were made." "$OUTPUT" \
        "dry run should summarise relink failures"
    assert_eq "$CASE_ROOT/missing-claude" "$(readlink "$HOME/.claude")" \
        "dry run must not modify anything"
}

test_managed_skills_symlink_becomes_real_dir() {
    new_case managed-skills-link
    local old_root="$CASE_ROOT/old-dots"
    make_old_checkout "$old_root"
    mkdir -p "$old_root/llm/skills" "$HOME/.claude"
    ln -s "$old_root/llm/skills" "$HOME/.claude/skills"

    run_update --profile ai

    assert_eq "0" "$UPDATE_STATUS" "managed skills symlink should convert cleanly"
    if [ -L "$HOME/.claude/skills" ] || [ ! -d "$HOME/.claude/skills" ]; then
        fail "skills should become a real directory"
    fi
    [ -z "$(ls -A "$old_root/llm/skills")" ] || fail "nothing may be written into the old checkout"
    assert_contains "Replaced managed directory symlink with a real directory: $HOME/.claude/skills" \
        "$OUTPUT" "conversion should be reported"
}

test_unrelated_skills_symlink_is_not_written_into() {
    new_case unrelated-skills-link
    mkdir -p "$CASE_ROOT/other-tool/skills" "$HOME/.claude"
    ln -s "$CASE_ROOT/other-tool/skills" "$HOME/.claude/skills"

    run_update --profile ai

    assert_eq "0" "$UPDATE_STATUS" "unrelated skills symlink should be a warning, not a failure"
    assert_eq "$CASE_ROOT/other-tool/skills" "$(readlink "$HOME/.claude/skills")" \
        "unrelated skills symlink should remain unchanged"
    [ -z "$(ls -A "$CASE_ROOT/other-tool/skills")" ] || \
        fail "nothing may be written through an unrelated directory symlink"
    assert_contains "Leaving unrelated directory symlink in place; not linking into it: $HOME/.claude/skills" \
        "$OUTPUT" "skip should be reported"
}

test_tpm_refresh_skips_without_tmux() {
    new_case tpm-no-tmux
    mkdir -p "$HOME/.tmux/plugins/tpm/bin"
    printf '#!/bin/bash\n: >"%s/updater-ran"\nexit 1\n' "$CASE_ROOT" \
        >"$HOME/.tmux/plugins/tpm/bin/update_plugins"
    chmod +x "$HOME/.tmux/plugins/tpm/bin/update_plugins"
    rm "$FAKE_BIN/tmux"
    restrict_path_to_fake_bin

    run_update --profile full

    assert_eq "0" "$UPDATE_STATUS" "missing tmux should skip TPM, not fail"
    assert_contains "tmux is not installed; skipping TPM refresh." "$OUTPUT" "skip should be reported"
    [ ! -e "$CASE_ROOT/updater-ran" ] || fail "TPM updater must not run without tmux"
}

test_setup_through_symlinked_clone_needs_no_relink() {
    new_case symlinked-clone
    ln -s "$REPO_ROOT" "$CASE_ROOT/clone"
    (cd "$CASE_ROOT/clone" && "$BASH" ./setup.sh --profile minimal --skip-plugins --yes \
        >"$CASE_ROOT/setup-output" 2>&1) \
        || fail "setup.sh through a symlinked clone should succeed"

    run_update --dry-run

    assert_eq "0" "$UPDATE_STATUS" "dry run after setup should succeed"
    assert_contains "Config links already point at this clone." "$OUTPUT" \
        "setup and update must agree on the clone path"
}

test_ai_profile_updates_claude_and_cursor_config() {
    new_case ai-profile

    run_update --profile ai

    assert_eq "0" "$UPDATE_STATUS" "AI profile should update non-interactively"
    assert_contains "Active profiles: ai" "$OUTPUT" "AI should be the canonical profile name"
    [ -L "$HOME/.claude/CLAUDE.md" ] || fail "AI profile should relink Claude config"
    [ -f "$HOME/.cursor/cli-config.json" ] || fail "AI profile should install Cursor preferences"
}

test_claude_profile_is_rejected() {
    new_case rejected-claude-profile

    run_update --profile claude

    assert_eq "1" "$UPDATE_STATUS" "legacy claude profile should be rejected"
    assert_contains "Unknown profile: claude (valid: minimal, ai, full, remote)" "$OUTPUT" \
        "rejection should identify canonical profiles"
}

test_ai_profile_is_detected_from_claude_links() {
    new_case detected-ai-profile
    local old_root="$CASE_ROOT/old-dots"
    make_old_checkout "$old_root"
    mkdir -p "$old_root/claude" "$HOME/.claude"
    : >"$old_root/claude/CLAUDE.md"
    ln -s "$old_root/claude/CLAUDE.md" "$HOME/.claude/CLAUDE.md"

    run_update

    assert_eq "0" "$UPDATE_STATUS" "AI profile detection should update cleanly"
    assert_contains "Active profiles: ai" "$OUTPUT" "Claude links should detect the AI profile"
    assert_eq "$REPO_ROOT/claude/CLAUDE.md" "$(readlink "$HOME/.claude/CLAUDE.md")" \
        "detected AI profile should relink Claude config"
    [ -f "$HOME/.cursor/cli-config.json" ] || fail "detected AI profile should merge Cursor config"
}

test_update_cursor_merge_preserves_live_state() {
    new_case cursor-merge
    mkdir -p "$HOME/.cursor"
    cat >"$HOME/.cursor/cli-config.json" <<'JSON'
{
  "authInfo": {"email": "user@example.com"},
  "serverConfigCache": {"region": "local"},
  "privacyCache": {"enabled": true},
  "untracked": {"keep": true},
  "permissions": ["Shell(git)"],
  "approvalMode": "manual"
}
JSON

    run_update --profile ai

    assert_eq "0" "$UPDATE_STATUS" "AI update should merge Cursor preferences"
    "$JQ_BIN" -e '
      .authInfo.email == "user@example.com" and
      .serverConfigCache.region == "local" and
      .privacyCache.enabled == true and
      .untracked.keep == true and
      .permissions == ["Shell(git)"] and
      .approvalMode == "auto-review"
    ' "$HOME/.cursor/cli-config.json" >/dev/null || \
        fail "update should preserve live state while applying preferences"
}

test_update_cursor_failure_is_aggregated() {
    new_case cursor-jq-failure
    mkdir -p "$HOME/.cursor"
    printf '{"authInfo":{"email":"safe@example.com"}}\n' >"$HOME/.cursor/cli-config.json"
    printf '#!/usr/bin/env bash\nexit 7\n' >"$FAKE_BIN/jq"
    chmod +x "$FAKE_BIN/jq"

    run_update --profile ai

    assert_eq "1" "$UPDATE_STATUS" "Cursor merge failure should reach the final update status"
    assert_contains "1 config failure(s)" "$OUTPUT" "config failure should be aggregated"
    assert_eq "safe@example.com" \
        "$("$JQ_BIN" -r '.authInfo.email' "$HOME/.cursor/cli-config.json")" \
        "failed update merge should leave live config untouched"
}

test_update_cursor_invalid_and_empty_json_fail_in_dry_run() {
    new_case cursor-empty-dry-run
    mkdir -p "$HOME/.cursor"
    : >"$HOME/.cursor/cli-config.json"

    run_update --dry-run --profile ai

    assert_eq "1" "$UPDATE_STATUS" "empty Cursor config should fail in dry run"
    assert_contains "Dry run found 1 config failure(s)" "$OUTPUT" \
        "dry run should report config failure"
    assert_eq "" "$(cat "$HOME/.cursor/cli-config.json")" \
        "dry run must not touch empty Cursor config"

    new_case cursor-invalid-dry-run
    mkdir -p "$HOME/.cursor"
    printf '{invalid\n' >"$HOME/.cursor/cli-config.json"

    run_update --dry-run --profile ai

    assert_eq "1" "$UPDATE_STATUS" "invalid Cursor JSON should fail in dry run"
    assert_contains "Dry run found 1 config failure(s)" "$OUTPUT" \
        "dry run should report invalid JSON as a config failure"
    assert_eq "{invalid" "$(tr -d '\n' <"$HOME/.cursor/cli-config.json")" \
        "dry run must not touch invalid Cursor config"
}

test_update_cursor_merge_is_idempotent() {
    new_case cursor-idempotent

    run_update --profile ai
    assert_eq "0" "$UPDATE_STATUS" "first AI update should succeed"
    cp "$HOME/.cursor/cli-config.json" "$CASE_ROOT/first.json"

    run_update --profile ai
    assert_eq "0" "$UPDATE_STATUS" "second AI update should succeed"
    cmp -s "$CASE_ROOT/first.json" "$HOME/.cursor/cli-config.json" || \
        fail "second AI update must leave cli-config.json byte-identical"
    assert_contains "Cursor CLI preferences already up to date" "$OUTPUT" \
        "unchanged Cursor config should be reported as up to date"
    assert_not_contains "Merged Cursor CLI preferences" "$OUTPUT" \
        "unchanged Cursor config should not be rewritten"
}

test_update_dry_run_is_noninteractive_on_linux_and_darwin() {
    local os
    for os in Linux Darwin; do
        new_case "dry-run-${os}"
        printf '#!/usr/bin/env bash\nprintf "%%s\\n" "%s"\n' "$os" >"$FAKE_BIN/uname"
        chmod +x "$FAKE_BIN/uname"

        run_update --dry-run --profile full

        assert_eq "0" "$UPDATE_STATUS" "$os non-TTY dry run should succeed"
        assert_contains "Dry run finished. No changes were made." "$OUTPUT" \
            "$os dry run should complete"
        [ ! -e "$HOME/.cursor/cli-config.json" ] || fail "$os dry run must not write Cursor config"
    done
}

test_ai_relink_registers_hooks() {
    new_case claude-hooks
    mkdir -p "$HOME/.claude"
    printf '{"model": "opus"}\n' >"$HOME/.claude/settings.json"

    run_update --profile ai
    assert_eq "0" "$UPDATE_STATUS" "ai relink should succeed"
    cp "$HOME/.claude/settings.json" "$CASE_ROOT/first.json"
    run_update --profile ai

    assert_eq "0" "$UPDATE_STATUS" "a second ai relink should succeed"
    assert_eq "opus" "$(jq -r .model "$HOME/.claude/settings.json")" \
        "unrelated settings must be preserved"
    assert_eq "1" "$(count_matches "block-force-push.sh" "$HOME/.claude/settings.json")" \
        "the managed hook should be registered once"
    cmp -s "$CASE_ROOT/first.json" "$HOME/.claude/settings.json" || \
        fail "a second merge must leave settings.json unchanged"
}

# Relinking the hooks directory leaves an untracked hook behind in the old
# checkout, so its script is missing from the new one. It is still the user's.
test_update_removes_only_the_retired_hook() {
    new_case retired-hook
    local old_root="$CASE_ROOT/old-dots" settings="$HOME/.claude/settings.json"
    make_old_checkout "$old_root"
    mkdir -p "$old_root/claude/hooks" "$HOME/.claude"
    : >"$old_root/claude/hooks/herdr-agent-state.sh"
    ln -s "$old_root/claude/hooks" "$HOME/.claude/hooks"
    printf '{"hooks":{"Stop":[{"hooks":[%s,%s]}]}}\n' \
        "{\"type\":\"command\",\"command\":\"bash '$HOME/.claude/hooks/stop-hook-git-check.sh'\"}" \
        "{\"type\":\"command\",\"command\":\"bash $HOME/.claude/hooks/herdr-agent-state.sh\"}" >"$settings"

    run_update --profile ai

    assert_eq "0" "$UPDATE_STATUS" "removing a retired hook should succeed"
    [ ! -e "$HOME/.claude/hooks/herdr-agent-state.sh" ] || fail "this case needs a missing script"
    assert_eq "bash $HOME/.claude/hooks/herdr-agent-state.sh" \
        "$("$JQ_BIN" -r '.hooks.Stop[].hooks[].command' "$settings")" \
        "only the retired hook should be removed"
    assert_contains "Removed retired hook from Stop" "$OUTPUT" "the removal should be logged"
}

test_ai_update_installs_agent_skills() {
    new_case agent-skills
    AGENT_SKILLS_DIR="$CASE_ROOT/agent-skills"
    export AGENT_SKILLS_DIR
    mkdir -p "$AGENT_SKILLS_DIR/.git" "$AGENT_SKILLS_DIR/scripts"
    printf '%s\n' '#!/usr/bin/env bash' "touch \"$CASE_ROOT/installed\"" \
        >"$AGENT_SKILLS_DIR/scripts/install.sh"

    run_update --profile ai

    assert_eq "0" "$UPDATE_STATUS" "ai update should succeed"
    [ -e "$CASE_ROOT/installed" ] || fail "update should run the agent-skills installer"
}

test_ai_update_creates_cursor_dir_before_agent_skills() {
    new_case agent-skills-cursor-order
    AGENT_SKILLS_DIR="$CASE_ROOT/agent-skills"
    export AGENT_SKILLS_DIR
    mkdir -p "$AGENT_SKILLS_DIR/.git" "$AGENT_SKILLS_DIR/scripts"
    cat >"$AGENT_SKILLS_DIR/scripts/install.sh" <<EOF
#!/usr/bin/env bash
if [ -d "\$HOME/.cursor" ]; then
    printf 'cursor-present\n' >"$CASE_ROOT/state"
else
    printf 'cursor-missing\n' >"$CASE_ROOT/state"
fi
EOF

    run_update --profile ai

    assert_eq "0" "$UPDATE_STATUS" "ai update should succeed"
    assert_eq "cursor-present" "$(cat "$CASE_ROOT/state")" \
        "Cursor config directory should exist before agent-skills/scripts/install.sh runs"
}

test_invalid_settings_json_is_a_relink_failure() {
    new_case claude-bad-json
    mkdir -p "$HOME/.claude"
    printf '{ not json\n' >"$HOME/.claude/settings.json"

    run_update --profile ai

    assert_eq "1" "$UPDATE_STATUS" "a failed hook merge should produce final nonzero status"
    assert_contains "is not valid JSON; skipping hook merge" "$OUTPUT" "the bad file should be named"
    [ -L "$HOME/.claude/CLAUDE.md" ] || fail "relinking should not stop at the failed merge"
}

test_pull_that_changes_updater_reexecs_once() {
    new_case reexec
    cat >"$FAKE_BIN/git" <<'EOF'
#!/bin/bash
case "$*" in
    *"rev-parse HEAD"*) echo old-head ;;
    *"diff --quiet"*) exit 1 ;;
esac
exit 0
EOF
    chmod +x "$FAKE_BIN/git"

    run_update --profile minimal

    assert_eq "0" "$UPDATE_STATUS" "the re-executed update should succeed"
    assert_eq "1" "$(count_matches "re-running the new version" "$OUTPUT")" \
        "the updater should re-exec exactly once"
    assert_eq "2" "$(count_matches "Dotfiles Update" "$OUTPUT")" \
        "the new version should run after the pull"
    assert_contains "Active profiles: minimal" "$OUTPUT" "arguments should survive the re-exec"
}

test_unchanged_pull_does_not_reexec() {
    new_case no-reexec

    run_update --profile minimal

    assert_eq "0" "$UPDATE_STATUS" "update should succeed"
    assert_eq "1" "$(count_matches "Dotfiles Update" "$OUTPUT")" \
        "an update that pulled nothing new should run once"
}

test_remote_resyncs_dots_dropin_keeping_its_choices() {
    new_case remote-resync
    fake_rex_host
    write_dots_dropin "--tailscale-hostname pi-custom --tailscale-allow-tailnet-members"

    run_update --profile remote

    assert_eq "0" "$UPDATE_STATUS" "the remote update should succeed"
    assert_contains "ExecStart=/usr/bin/rex server run --log-format text --max-sessions 9 --tailscale --tailscale-hostname pi-custom --tailscale-allow-tailnet-members" \
        "$REX_DROPIN" "the new package ExecStart should be used with the setup choices kept"
    assert_contains "systemctl --user daemon-reload" "$TOOL_LOG" "the user manager should reload"
    assert_not_contains "restart" "$TOOL_LOG" "a running server must not be restarted"
    assert_not_contains "apt-get" "$TOOL_LOG" "update must not touch apt"
    assert_not_contains "sudo" "$TOOL_LOG" "update must not need root"
    assert_no_backups "dots' own drop-in must be rewritten in place"

    : >"$TOOL_LOG"
    run_update --profile remote

    assert_eq "0" "$UPDATE_STATUS" "the second remote update should succeed"
    assert_contains "Tailscale drop-in already up to date (pi-custom)" "$OUTPUT" "the rerun should be a no-op"
    assert_not_contains "daemon-reload" "$TOOL_LOG" "an unchanged drop-in needs no reload"
}

test_remote_keeps_setup_opt_out() {
    new_case remote-opted-out
    fake_rex_host

    run_update --profile full

    assert_eq "0" "$UPDATE_STATUS" "a host set up with DOTS_REX_TAILSCALE=0 should update cleanly"
    [ ! -e "$REX_DROPIN" ] || fail "update must not turn Tailscale on"
    assert_contains "./setup.sh --profile remote adds it" "$OUTPUT" "update should say how to add it"
    assert_not_contains "daemon-reload" "$TOOL_LOG" "nothing changed, so no reload"
}

test_remote_leaves_foreign_dropin_alone() {
    new_case remote-foreign
    fake_rex_host
    mkdir -p "$(dirname "$REX_DROPIN")"
    printf '%s\n' '[Service]' 'ExecStart=' 'ExecStart=/usr/bin/rex server run --tailscale' >"$REX_DROPIN"
    cp "$REX_DROPIN" "$CASE_ROOT/before"

    run_update --profile remote

    assert_eq "0" "$UPDATE_STATUS" "a hand-written drop-in is not a failure"
    cmp -s "$CASE_ROOT/before" "$REX_DROPIN" || fail "update must not change a drop-in dots didn't write"
    assert_no_backups "update must not back up a drop-in it leaves alone"
}

test_remote_probe_skips_stopped_server() {
    new_case remote-probe
    fake_rex_host
    write_dots_dropin "--tailscale-hostname host-rex"
    printf '%s\n' '#!/bin/bash' 'printf "systemctl %s\n" "$*" >>"$TOOL_LOG"' \
        'case "$*" in *is-active*) exit 3 ;; esac' >"$FAKE_BIN/systemctl"

    run_update --profile remote
    run_update --profile remote

    assert_eq "0" "$UPDATE_STATUS" "update should succeed with the server stopped"
    assert_not_contains "rex --autostart" "$TOOL_LOG" "a stopped server must not be probed (that starts it)"
}

test_remote_dry_run_changes_nothing() {
    new_case remote-dry-run
    fake_rex_host
    write_dots_dropin "--tailscale-hostname host-rex"
    cp "$REX_DROPIN" "$CASE_ROOT/before"

    run_update --dry-run --profile remote

    assert_eq "0" "$UPDATE_STATUS" "the dry run should succeed"
    assert_contains "Would rewrite $REX_DROPIN" "$OUTPUT" "the dry run should say what it would write"
    cmp -s "$CASE_ROOT/before" "$REX_DROPIN" || fail "a dry run must not change the drop-in"
    assert_not_contains "daemon-reload" "$TOOL_LOG" "a dry run must not reload"
}

test_remote_without_user_manager_is_a_failure() {
    new_case remote-no-manager
    fake_rex_host
    write_dots_dropin "--tailscale-hostname host-rex"
    unset XDG_RUNTIME_DIR
    printf '%s\n' '#!/bin/bash' 'case "$*" in *show-environment*) exit 1 ;; esac' >"$FAKE_BIN/systemctl"

    run_update --profile remote

    assert_eq "1" "$UPDATE_STATUS" "remote with no user manager must not report success"
    assert_contains "no systemd user manager reachable" "$OUTPUT" "the cause should be printed"
}

test_remote_without_rex_is_only_a_hint() {
    new_case remote-no-rex
    fake_rex_host
    rm -f "$REX_USER_UNIT"

    run_update --profile full

    assert_eq "0" "$UPDATE_STATUS" "a full host where setup skipped Rex should still update cleanly"
    assert_contains "Run ./setup.sh --profile remote to install it" "$OUTPUT" "the fix should be printed"
    [ ! -e "$REX_DROPIN" ] || fail "no drop-in without Rex"

    new_case remote-armhf
    fake_rex_host
    rm -f "$REX_USER_UNIT"
    printf '%s\n' '#!/bin/bash' 'echo armhf' >"$FAKE_BIN/dpkg"

    run_update --profile full

    assert_eq "0" "$UPDATE_STATUS" "armhf should update cleanly"
    assert_contains "Rex has no package for armhf" "$OUTPUT" "armhf should not be told to run setup"
}

test_full_update_includes_remote() {
    new_case remote-full
    fake_rex_host
    write_dots_dropin "--tailscale-hostname host-rex"

    run_update --profile full

    assert_contains "--max-sessions 9 --tailscale --tailscale-hostname host-rex" "$REX_DROPIN" \
        "full should re-sync the drop-in"
}

test_minimal_update_skips_rex() {
    new_case remote-minimal
    fake_rex_host
    write_dots_dropin "--tailscale-hostname host-rex"
    cp "$REX_DROPIN" "$CASE_ROOT/before"

    run_update --profile minimal

    assert_eq "0" "$UPDATE_STATUS" "the minimal update should succeed"
    cmp -s "$CASE_ROOT/before" "$REX_DROPIN" || fail "minimal must not touch the drop-in"
    assert_not_contains "systemctl" "$TOOL_LOG" "minimal must not touch systemd"
}

test_mac_update_is_quiet_about_rex_setup() {
    new_case remote-mac
    fake_rex_host
    printf '%s\n' '#!/bin/bash' 'case "${1:-}" in -n) echo host2.local ;; *) echo Darwin ;; esac' \
        >"$FAKE_BIN/uname"

    run_update --profile remote

    assert_eq "0" "$UPDATE_STATUS" "the macOS update should succeed"
    assert_not_contains "Settings > Server > Tailscale" "$OUTPUT" "update should not repeat the setup steps"
}

test_regular_file_is_left_alone() {
    new_case regular-file
    printf 'my zshrc\n' >"$HOME/.zshrc"

    run_update --profile minimal

    assert_eq "0" "$UPDATE_STATUS" "an existing regular file is not a failure"
    [ ! -L "$HOME/.zshrc" ] || fail "update must not replace a regular file with a link"
    assert_eq "my zshrc" "$(cat "$HOME/.zshrc")" "update must not change the file"
    assert_contains "Leaving existing non-symlink in place: $HOME/.zshrc" "$OUTPUT" \
        "the skipped file should be reported"
}

# Every path under $HOME with its mode, size, time, and link target, then a
# checksum of every file.
snapshot_home() {
    ls -lAR "$HOME"
    (cd "$HOME" && find . -type f -exec cksum {} + | sort)
}

test_update_dry_run_leaves_home_identical() {
    new_case dry-run-home
    local old_root="$CASE_ROOT/old-dots"
    make_old_checkout "$old_root"
    mkdir -p "$HOME/.claude" "$HOME/.local/share/zinit/completions"
    ln -s "$old_root/zsh/zshrc" "$HOME/.zshrc"
    ln -s "$CASE_ROOT/gone" "$HOME/.local/share/zinit/completions/_gone"
    printf 'my gitconfig\n' >"$HOME/.gitconfig"
    printf '{"model": "opus"}\n' >"$HOME/.claude/settings.json"
    snapshot_home >"$CASE_ROOT/before"

    run_update --dry-run --profile full

    assert_eq "0" "$UPDATE_STATUS" "the dry run should succeed"
    snapshot_home >"$CASE_ROOT/after"
    cmp -s "$CASE_ROOT/before" "$CASE_ROOT/after" || fail "a dry run must leave HOME unchanged"
}

# A clone of this tree with a local bare remote that is one commit ahead (it
# changes README.md). Uses the real git, with no user or system config.
make_clone_behind_remote() {
    rm "$FAKE_BIN/git"
    export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
    export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.com
    export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.com
    CLONE="$CASE_ROOT/clone"
    local seed="$CASE_ROOT/seed"
    mkdir "$seed"
    cp -R "$REPO_ROOT/." "$seed"
    rm -rf "$seed/.git"
    git -C "$seed" init -q -b main
    git -C "$seed" add -A
    git -C "$seed" commit -q -m one
    git clone -q --bare "$seed" "$CASE_ROOT/remote.git"
    git clone -q "$CASE_ROOT/remote.git" "$CLONE"
    printf 'from the remote\n' >>"$seed/README.md"
    git -C "$seed" commit -q -a -m two
    git -C "$seed" push -q "$CASE_ROOT/remote.git" main
    REMOTE_HEAD=$(git -C "$seed" rev-parse HEAD)
}

run_clone_update() {
    set +e
    "$BASH" "$CLONE/update.sh" "$@" >"$OUTPUT" 2>&1
    UPDATE_STATUS=$?
    set -e
}

test_pull_keeps_a_dirty_tree() {
    new_case dirty-tree
    make_clone_behind_remote
    printf 'my edit\n' >>"$CLONE/Brewfile"
    printf 'my file\n' >"$CLONE/untracked"

    run_clone_update --profile minimal

    assert_eq "0" "$UPDATE_STATUS" "edits the pull does not touch should not stop it"
    assert_eq "$REMOTE_HEAD" "$(git -C "$CLONE" rev-parse HEAD)" "the clone should fast-forward"
    assert_contains "my edit" "$CLONE/Brewfile" "an uncommitted edit should survive"
    assert_eq "my file" "$(cat "$CLONE/untracked")" "an untracked file should survive"

    new_case dirty-tree-conflict
    make_clone_behind_remote
    local before
    before=$(git -C "$CLONE" rev-parse HEAD)
    printf 'my edit\n' >>"$CLONE/README.md"

    run_clone_update --profile minimal

    assert_eq "1" "$UPDATE_STATUS" "a pull blocked by local edits should be reported"
    assert_contains "Update finished with failures: git pull" "$OUTPUT" "the summary should name the pull"
    assert_eq "$before" "$(git -C "$CLONE" rev-parse HEAD)" "HEAD should not move"
    assert_contains "my edit" "$CLONE/README.md" "the edit that blocked the pull should survive"
    [ -L "$HOME/.zshrc" ] || fail "relinking should still run after a failed pull"
}

test_pull_keeps_a_diverged_branch() {
    new_case diverged
    make_clone_behind_remote
    local before
    printf 'my commit\n' >>"$CLONE/Brewfile"
    git -C "$CLONE" commit -q -a -m local
    before=$(git -C "$CLONE" rev-parse HEAD)

    run_clone_update --profile minimal

    assert_eq "1" "$UPDATE_STATUS" "a diverged branch should be reported"
    assert_contains "Update finished with failures: git pull" "$OUTPUT" "the summary should name the pull"
    assert_eq "$before" "$(git -C "$CLONE" rev-parse HEAD)" \
        "a local commit must not be merged, rebased, or dropped"
    assert_eq "" "$(git -C "$CLONE" status --porcelain)" "the tree should stay clean"
}

test_dots_root_follows_links_to_the_clone() {
    new_case dots-root
    local clone="$CASE_ROOT/some/clone"
    make_old_checkout "$clone"
    # shellcheck source=lib/dots-root.sh
    source "$REPO_ROOT/lib/dots-root.sh"
    unset DOTS_DIR

    ln -s "$clone/zsh/zshrc" "$HOME/.zshrc"
    assert_eq "$clone" "$(dots_root)" "the zshrc link should lead to the clone"

    rm "$HOME/.zshrc"
    mkdir -p "$HOME/.config/zsh"
    ln -s "$clone/zsh/aliases" "$HOME/.config/zsh/aliases"
    assert_eq "$clone" "$(dots_root)" "the aliases link should lead to the clone"

    rm "$HOME/.config/zsh/aliases"
    assert_eq "$HOME/Developer/src/dots" "$(dots_root)" "with no links the default applies"
}

test_only_dangling_completions_are_removed() {
    new_case completions
    local zinit="$HOME/.local/share/zinit"
    mkdir -p "$zinit/zinit.git" "$zinit/completions"
    : >"$zinit/zinit.git/zinit.zsh"
    : >"$zinit/zinit.git/_good"
    : >"$zinit/completions/_plain"
    ln -s "$zinit/zinit.git/_good" "$zinit/completions/_good"
    ln -s "$zinit/zinit.git/_gone" "$zinit/completions/_gone"

    run_update --profile minimal

    assert_eq "0" "$UPDATE_STATUS" "the refresh should succeed"
    [ ! -L "$zinit/completions/_gone" ] || fail "a dangling completion link should be removed"
    [ -L "$zinit/completions/_good" ] || fail "a working completion link must stay"
    [ -f "$zinit/completions/_plain" ] || fail "a regular completion file must stay"
}

tests=(
    test_unrelated_symlink_is_preserved
    test_old_checkout_is_detected_and_relinked
    test_unrelated_dangling_suffix_is_rejected
    test_dangling_claude_parent_is_controlled_failure
    test_resolving_claude_parent_is_used
    test_btop_old_checkout_is_detected_and_relinked
    test_relink_failures_are_aggregated
    test_regular_file_is_left_alone
    test_update_dry_run_leaves_home_identical
    test_pull_keeps_a_dirty_tree
    test_pull_keeps_a_diverged_branch
    test_dots_root_follows_links_to_the_clone
    test_only_dangling_completions_are_removed
    test_stale_managed_child_is_pruned
    test_links_to_removed_zsh_profiles_are_pruned
    test_neovim_refresh_failure_is_aggregated
    test_legacy_checkout_without_lib_is_relinked
    test_resolving_managed_link_is_not_pruned
    test_dry_run_reports_relink_failures
    test_managed_skills_symlink_becomes_real_dir
    test_unrelated_skills_symlink_is_not_written_into
    test_tpm_refresh_skips_without_tmux
    test_setup_through_symlinked_clone_needs_no_relink
    test_ai_profile_updates_claude_and_cursor_config
    test_claude_profile_is_rejected
    test_ai_profile_is_detected_from_claude_links
    test_update_cursor_merge_preserves_live_state
    test_update_cursor_failure_is_aggregated
    test_update_cursor_invalid_and_empty_json_fail_in_dry_run
    test_update_cursor_merge_is_idempotent
    test_update_dry_run_is_noninteractive_on_linux_and_darwin
    test_ai_relink_registers_hooks
    test_update_removes_only_the_retired_hook
    test_ai_update_installs_agent_skills
    test_ai_update_creates_cursor_dir_before_agent_skills
    test_invalid_settings_json_is_a_relink_failure
    test_pull_that_changes_updater_reexecs_once
    test_unchanged_pull_does_not_reexec
    test_remote_resyncs_dots_dropin_keeping_its_choices
    test_remote_keeps_setup_opt_out
    test_remote_leaves_foreign_dropin_alone
    test_remote_probe_skips_stopped_server
    test_remote_dry_run_changes_nothing
    test_remote_without_user_manager_is_a_failure
    test_remote_without_rex_is_only_a_hint
    test_full_update_includes_remote
    test_minimal_update_skips_rex
    test_mac_update_is_quiet_about_rex_setup
)

for test_name in "${tests[@]}"; do
    if ( "$test_name" ); then
        pass_count=$((pass_count + 1))
        printf 'ok %d - %s\n' "$pass_count" "$test_name"
    else
        failure_count=$((failure_count + 1))
        printf 'not ok - %s\n' "$test_name"
    fi
done

printf '1..%d\n' "${#tests[@]}"
[ "$failure_count" -eq 0 ]
