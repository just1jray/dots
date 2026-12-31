#!/usr/bin/env bash
# Fake tools are written as single-quoted bash lines on purpose.
# shellcheck disable=SC2016

set -euo pipefail

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
HOST_PATH=$PATH
JQ_BIN=$(command -v jq)
# Optional: the zshrc cases skip where zsh is absent (macOS CI always has it).
ZSH_BIN=$(command -v zsh || true)
TEST_ROOT=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$TEST_ROOT"' EXIT

# setup.sh skips packages whose command is already on PATH, so the host's own
# zsh, git, or starship must not leak in. Each case gets its fake bin plus
# only these general-purpose tools.
TOOLS_BIN="$TEST_ROOT/tools"
mkdir -p "$TOOLS_BIN"
for tool in bash sh env cat cp mv rm ln mkdir chmod touch date readlink dirname \
    basename mktemp cmp head tail grep sed tr sort wc ls jq install; do
    tool_path=$(command -v "$tool") || { printf 'missing test tool: %s\n' "$tool" >&2; exit 1; }
    ln -s "$tool_path" "$TOOLS_BIN/$tool"
done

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
    grep -F -- "$needle" "$file" >/dev/null || fail "$message (missing '$needle')"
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

write_fake() {
    local name=$1
    shift
    printf '%s\n' '#!/usr/bin/env bash' "$@" >"$FAKE_BIN/$name"
    chmod +x "$FAKE_BIN/$name"
}

new_case() {
    local name=$1
    CASE_ROOT="$TEST_ROOT/$name"
    HOME="$CASE_ROOT/home"
    FAKE_BIN="$CASE_ROOT/bin"
    OUTPUT="$CASE_ROOT/output"
    TOOL_LOG="$CASE_ROOT/tools.log"
    mkdir -p "$HOME" "$FAKE_BIN"
    : >"$TOOL_LOG"
    export HOME TOOL_LOG
    PATH="$FAKE_BIN:$TOOLS_BIN"
    export PATH
    unset AGENT_SKILLS_DIR AGENT_SKILLS_REPO

    write_fake uname 'printf "%s\n" Linux'
    write_fake id 'printf "%s\n" 0'
    write_fake sudo 'printf "sudo %s\n" "$*" >>"$TOOL_LOG"' 'exit 99'
    write_fake apt-cache 'printf "apt-cache %s\n" "$*" >>"$TOOL_LOG"' 'exit 0'
    write_fake apt-get \
        'printf "apt-get %s\n" "$*" >>"$TOOL_LOG"' \
        'exit 0'
    write_fake curl ': >"$2"'
    write_fake unzip \
        'while [ "$1" != "-d" ]; do shift; done' \
        'shift' \
        'touch "$1/JetBrainsMonoNerdFontMono-Regular.ttf"' \
        'touch "$1/JetBrainsMonoNerdFontMono-Bold.ttf"'

    local command_name
    for command_name in vim tmux fc-cache brew; do
        write_fake "$command_name" 'exit 0'
    done
    write_fake nvim \
        'if [ "${1:-}" = "--version" ]; then printf "%s\n" "NVIM v0.test"; fi' \
        'exit 0'
}

# Commands a minimal profile would otherwise install.
fake_minimal_commands() {
    local command_name
    for command_name in git zsh starship fzf zoxide eza; do
        write_fake "$command_name" 'exit 0'
    done
}

# A stand-in agent-skills clone whose installer records that it ran.
fake_agent_skills() {
    AGENT_SKILLS_DIR="$CASE_ROOT/agent-skills"
    export AGENT_SKILLS_DIR
    mkdir -p "$AGENT_SKILLS_DIR/.git" "$AGENT_SKILLS_DIR/scripts"
    printf '%s\n' '#!/usr/bin/env bash' \
        'printf "agent-skills install %s\n" "$*" >>"$TOOL_LOG"' \
        >"$AGENT_SKILLS_DIR/scripts/install.sh"
}

# A Debian host named host for the Rex step: arm64, sudo that works, apt that
# installs rex from Rex's repository, and a systemd user manager. $1 is the
# stable suite's state: "missing" (404, as today) or "present".
fake_rex_linux() {
    local stable=${1:-missing}
    REX_APT_ETC="$CASE_ROOT/etc/apt"
    REX_USER_UNIT="$CASE_ROOT/rex.service"
    REX_DROPIN="$HOME/.config/systemd/user/rex.service.d/tailscale.conf"
    export REX_APT_ETC REX_USER_UNIT
    REX_RUN_USER_BASE="$CASE_ROOT/run"
    export REX_RUN_USER_BASE
    unset XDG_CONFIG_HOME
    # Not REX_DEFAULT_EXEC_START, so the tests show the unit is really parsed.
    printf '%s\n' '[Service]' 'Type=notify' '#   ExecStart=/usr/bin/rex server run --block-dir x' \
        'ExecStart=/usr/bin/rex server run --log-format text --max-sessions 9' \
        >"$REX_USER_UNIT"
    write_fake uname 'case "${1:-}" in -n) echo host.lan ;; *) echo Linux ;; esac'
    write_fake id \
        'case "${1:-}" in -u) echo 1000 ;; -un) echo jray ;; *) echo 1000 ;; esac'
    write_fake sudo 'printf "sudo %s\n" "$*" >>"$TOOL_LOG"' '[ "$1" = -n ] && shift' '"$@"'
    write_fake dpkg 'printf "%s\n" arm64'
    write_fake dpkg-query 'exit 1'
    write_fake curl \
        'printf "curl %s\n" "$*" >>"$TOOL_LOG"' \
        'case "$*" in' \
        "  *dists/stable/InRelease*) [ $stable = present ] || exit 22; echo '-----BEGIN PGP SIGNED MESSAGE-----' ;;" \
        "  *dists/preview/InRelease*) echo '-----BEGIN PGP SIGNED MESSAGE-----' ;;" \
        '  *rex-archive-keyring.gpg*) printf "key\n" >"$2" ;;' \
        '  *) exit 22 ;;' \
        'esac'
    write_fake gpg 'echo "fpr:::::::::E28636AC71905C6DDE40C1EDFAA6B80F641307A7:"'
    write_fake apt-cache \
        'case "$1" in' \
        '  policy) echo "  Candidate: 0.1.0~preview.25" ;;' \
        '  madison) echo " rex | 0.1.0~preview.25 | https://pkgs.superlogical.com/rex/apt preview/main arm64 Packages" ;;' \
        'esac'
    write_fake systemctl \
        'printf "systemctl %s\n" "$*" >>"$TOOL_LOG"' \
        'case "$*" in *is-enabled*) exit 1 ;; *is-active*) exit 3 ;; esac' \
        'exit 0'
    write_fake loginctl \
        'printf "loginctl %s\n" "$*" >>"$TOOL_LOG"' \
        'case "$1" in show-user) echo no ;; esac' \
        'exit 0'
}

# Every path under $HOME with its mode, size, time, and link target, then a
# checksum of every file.
snapshot_home() {
    ls -lAR "$HOME"
    (PATH="$HOST_PATH" && cd "$HOME" && find . -type f -exec cksum {} + | sort)
}

run_setup() {
    set +e
    (
        cd "$REPO_ROOT"
        "$BASH" ./setup.sh "$@"
    ) >"$OUTPUT" 2>&1
    SETUP_STATUS=$?
    set -e
}

test_font_counter_survives_set_e() {
    new_case font-counter

    run_setup --profile full --skip-plugins

    assert_eq "0" "$SETUP_STATUS" "copying the first font must not abort setup"
    assert_contains "Installed 2 JetBrains Mono Nerd Font files" "$OUTPUT" \
        "all extracted fonts should be counted"
}

test_root_apt_does_not_use_sudo() {
    new_case root-apt

    run_setup --profile minimal --skip-plugins

    assert_eq "0" "$SETUP_STATUS" "successful root apt install should complete setup"
    assert_not_contains "sudo " "$TOOL_LOG" "root apt path must bypass sudo"
    assert_contains "apt-get install -y zsh" "$TOOL_LOG" "zsh should be installed"
    assert_contains "apt-get install -y git" "$TOOL_LOG" "git should be installed"
    assert_contains "apt-get install -y starship" "$TOOL_LOG" "starship should be installed"
    assert_contains "apt-get install -y fzf" "$TOOL_LOG" "fzf should be installed"
    assert_contains "apt-get install -y zoxide" "$TOOL_LOG" "zoxide should be installed"
    assert_contains "apt-get install -y eza" "$TOOL_LOG" "eza should be installed"
}

test_partial_apt_failure_returns_nonzero() {
    new_case partial-apt
    write_fake apt-get \
        'printf "apt-get %s\n" "$*" >>"$TOOL_LOG"' \
        'case " $* " in' \
        '  *" install -y starship "*) exit 1 ;;' \
        'esac' \
        'exit 0'

    run_setup --profile minimal --skip-plugins

    assert_eq "1" "$SETUP_STATUS" "required package failure should produce final nonzero status"
    assert_contains "apt-get install -y zsh" "$TOOL_LOG" \
        "packages before the failure should still install"
    assert_contains "apt-get install -y git" "$TOOL_LOG" \
        "independent packages should still install"
    assert_contains "apt-get install -y starship" "$TOOL_LOG" \
        "the failed package should be attempted"
    assert_contains "Required packages not installed: starship" "$OUTPUT" \
        "install_with_apt should name the failed package"
    assert_contains "Required package installation failed" "$OUTPUT" \
        "final failure summary should be explicit"
    assert_not_contains "Setup completed successfully!" "$OUTPUT" \
        "setup must not print unconditional success"
}

test_starship_missing_from_apt_uses_official_installer() {
    new_case starship-fallback
    write_fake apt-cache \
        'printf "apt-cache %s\n" "$*" >>"$TOOL_LOG"' \
        'case " $* " in *" starship "*) exit 100 ;; esac' \
        'exit 0'
    write_fake curl 'printf "curl %s\n" "$*" >>"$TOOL_LOG"' ': >"$2"'

    run_setup --profile minimal --skip-plugins

    assert_eq "0" "$SETUP_STATUS" "a package apt lacks must not fail setup when its installer succeeds"
    assert_not_contains "apt-get install -y starship" "$TOOL_LOG" \
        "apt must not be asked for a package it lacks"
    assert_contains "curl -fsSLo" "$TOOL_LOG" "the official installer should be downloaded"
    assert_contains "Installed starship into $HOME/.local/bin" "$OUTPUT" \
        "fallback success should be reported"
    assert_contains "Setup completed successfully!" "$OUTPUT" "setup should end in success"
}

test_starship_installer_failure_is_reported() {
    new_case starship-fallback-fails
    write_fake apt-cache 'case " $* " in *" starship "*) exit 100 ;; esac' 'exit 0'
    write_fake curl 'printf "exit 1\n" >"$2"'

    run_setup --profile minimal --skip-plugins

    assert_eq "1" "$SETUP_STATUS" "a failed fallback installer is a required-package failure"
    assert_contains "The starship installer failed." "$OUTPUT" "installer failure should be reported"
    assert_contains "Required package installation failed" "$OUTPUT" \
        "final summary should be explicit"
}

test_missing_apt_eza_is_only_a_warning() {
    new_case eza-not-in-apt
    write_fake apt-cache 'case " $* " in *" eza "*) exit 100 ;; esac' 'exit 0'

    run_setup --profile minimal --skip-plugins

    assert_eq "0" "$SETUP_STATUS" "eza is optional; apt lacking it must not fail setup"
    assert_contains "eza is optional; skipping it." "$OUTPUT" \
        "the skipped package should be reported"
    assert_not_contains "apt-get install -y eza" "$TOOL_LOG" "an unavailable package is not installed"
    assert_contains "Setup completed successfully!" "$OUTPUT" "setup should end in success"
}

test_darwin_brew_install_failure_returns_nonzero() {
    new_case darwin-brew-fails
    write_fake uname 'printf "%s\n" Darwin'
    write_fake brew 'printf "brew %s\n" "$*" >>"$TOOL_LOG"' 'exit 1'

    run_setup --profile minimal --skip-plugins

    assert_eq "1" "$SETUP_STATUS" "a failed brew install is a required-package failure, like apt"
    assert_contains "brew install zsh git starship" "$TOOL_LOG" \
        "brew should be asked for the profile packages"
    assert_contains "Required package installation failed" "$OUTPUT" \
        "final summary should be explicit"
    assert_not_contains "Setup completed successfully!" "$OUTPUT" "setup must not print success"
}

test_tpm_installs_after_tmux_conf_is_linked() {
    new_case tpm-order
    cat >"$CASE_ROOT/fake-install-plugins" <<'EOF'
#!/usr/bin/env bash
if [ ! -L "$HOME/.tmux.conf" ]; then
    echo "FATAL: Tmux Plugin Manager not configured in tmux.conf"
    exit 1
fi
printf 'tpm install_plugins\n' >>"$TOOL_LOG"
EOF
    write_fake git \
        'if [ "$1" = clone ]; then' \
        '    mkdir -p "${@: -1}/bin"' \
        "    cp \"$CASE_ROOT/fake-install-plugins\" \"\${@: -1}/bin/install_plugins\"" \
        '    chmod +x "${@: -1}/bin/install_plugins"' \
        'fi' \
        'exit 0'

    run_setup --profile full

    assert_eq "0" "$SETUP_STATUS" "full setup should succeed"
    assert_contains "Tmux plugins installed successfully" "$OUTPUT" \
        "TPM must run after ~/.tmux.conf is linked"
    assert_contains "tpm install_plugins" "$TOOL_LOG" "the TPM installer should have run"
    assert_not_contains "FATAL: Tmux Plugin Manager not configured" "$OUTPUT" \
        "TPM must not see a missing tmux.conf"
}

test_ai_profile_installs_claude_and_cursor_config() {
    new_case ai-profile

    run_setup --profile ai --skip-plugins --yes

    assert_eq "0" "$SETUP_STATUS" "AI profile should install non-interactively"
    assert_contains "Active profiles: ai" "$OUTPUT" "AI should be the canonical profile name"
    [ -L "$HOME/.claude/CLAUDE.md" ] || fail "AI profile should install Claude config"
    [ -f "$HOME/.cursor/cli-config.json" ] || fail "AI profile should install Cursor preferences"
}

test_claude_profile_is_rejected() {
    new_case rejected-claude-profile

    run_setup --profile claude --skip-plugins --yes

    assert_eq "1" "$SETUP_STATUS" "legacy claude profile should be rejected"
    assert_contains "Unknown profile: claude (valid: minimal, ai, full, remote)" "$OUTPUT" \
        "rejection should identify canonical profiles"
}

test_full_profile_includes_ai() {
    new_case full-includes-ai

    run_setup --profile full --skip-plugins --yes

    assert_eq "0" "$SETUP_STATUS" "full profile should install successfully"
    [ -L "$HOME/.zshrc" ] || fail "full profile should include minimal config"
    [ -L "$HOME/.claude/CLAUDE.md" ] || fail "full profile should include Claude config"
    [ -f "$HOME/.cursor/cli-config.json" ] || fail "full profile should include Cursor preferences"
}

test_cursor_merge_preserves_live_machine_state() {
    new_case cursor-merge
    mkdir -p "$HOME/.cursor"
    cat >"$HOME/.cursor/cli-config.json" <<'JSON'
{
  "authInfo": {"email": "user@example.com"},
  "serverConfigCache": {"region": "local"},
  "privacyCache": {"enabled": true},
  "localOnly": {"keep": "me"},
  "permissions": ["Shell(git)", "Shell(ls)"],
  "approvalMode": "manual"
}
JSON

    run_setup --profile ai --skip-plugins --yes

    assert_eq "0" "$SETUP_STATUS" "Cursor preferences should merge successfully"
    "$JQ_BIN" -e '
      .authInfo.email == "user@example.com" and
      .serverConfigCache.region == "local" and
      .privacyCache.enabled == true and
      .localOnly.keep == "me" and
      .permissions == ["Shell(git)", "Shell(ls)"] and
      .approvalMode == "auto-review"
    ' "$HOME/.cursor/cli-config.json" >/dev/null || fail "merge should preserve live machine state"
}

test_cursor_invalid_json_is_controlled() {
    new_case invalid-cursor-json
    mkdir -p "$HOME/.cursor"
    printf '{invalid\n' >"$HOME/.cursor/cli-config.json"

    run_setup --profile ai --skip-plugins --yes

    assert_eq "1" "$SETUP_STATUS" "invalid live JSON should be a reported failure"
    assert_contains "Setup finished with failures: Cursor CLI config merge" "$OUTPUT" \
        "setup should reach the final summary instead of aborting"
    assert_contains "Failed to merge Cursor CLI config with jq" "$OUTPUT" \
        "invalid JSON should report the merge failure"
    assert_eq "{invalid" "$(tr -d '\n' <"$HOME/.cursor/cli-config.json")" \
        "invalid live config should remain untouched"
}

test_cursor_jq_failure_is_controlled() {
    new_case cursor-jq-failure
    mkdir -p "$HOME/.cursor"
    printf '{"authInfo":{"email":"safe@example.com"}}\n' >"$HOME/.cursor/cli-config.json"
    write_fake jq \
        'case "$*" in *cli-config.json*) exit 7 ;; esac' \
        "exec \"$JQ_BIN\" \"\$@\""

    run_setup --profile ai --skip-plugins --yes

    assert_eq "1" "$SETUP_STATUS" "jq failure should be a reported failure"
    assert_contains "Cursor CLI config merge" "$OUTPUT" \
        "setup should reach the final summary instead of aborting"
    assert_contains "Failed to merge Cursor CLI config with jq" "$OUTPUT" \
        "jq failure should be reported"
    assert_eq "safe@example.com" \
        "$("$JQ_BIN" -r '.authInfo.email' "$HOME/.cursor/cli-config.json")" \
        "failed merge should leave live config untouched"
}

test_cursor_symlink_target_is_refused() {
    new_case cursor-symlink
    mkdir -p "$HOME/.cursor" "$CASE_ROOT/external"
    printf '{"authInfo":{"email":"safe@example.com"}}\n' >"$CASE_ROOT/external/config.json"
    ln -s "$CASE_ROOT/external/config.json" "$HOME/.cursor/cli-config.json"

    run_setup --profile ai --skip-plugins --yes

    assert_eq "1" "$SETUP_STATUS" "symlink refusal should be a reported failure"
    assert_contains "Setup finished with failures: Cursor CLI config merge" "$OUTPUT" \
        "the final summary should name the Cursor merge"
    assert_contains "Refusing to merge Cursor CLI config into a symlink" "$OUTPUT" \
        "symlink refusal should be explicit"
    assert_eq "$CASE_ROOT/external/config.json" "$(readlink "$HOME/.cursor/cli-config.json")" \
        "Cursor config symlink should remain unchanged"
    assert_eq "safe@example.com" \
        "$("$JQ_BIN" -r '.authInfo.email' "$CASE_ROOT/external/config.json")" \
        "symlink target should not be modified"
}

test_cursor_empty_and_non_object_json_are_rejected() {
    new_case cursor-empty-json
    mkdir -p "$HOME/.cursor"
    : >"$HOME/.cursor/cli-config.json"

    run_setup --dry-run --profile ai --skip-plugins --yes
    assert_eq "1" "$SETUP_STATUS" "empty Cursor config should fail in dry run too"
    assert_contains "Failed to merge Cursor CLI config with jq" "$OUTPUT" \
        "dry run should report invalid target JSON"

    run_setup --profile ai --skip-plugins --yes
    assert_eq "1" "$SETUP_STATUS" "empty Cursor config should be a reported failure"
    assert_eq "" "$(cat "$HOME/.cursor/cli-config.json")" \
        "empty Cursor config must remain untouched"

    new_case cursor-null-json
    mkdir -p "$HOME/.cursor"
    printf 'null\n' >"$HOME/.cursor/cli-config.json"

    run_setup --profile ai --skip-plugins --yes
    assert_eq "1" "$SETUP_STATUS" "non-object Cursor config (null) should be rejected"
    assert_eq "null" "$(cat "$HOME/.cursor/cli-config.json")" \
        "non-object Cursor config must remain untouched"
}

test_cursor_merge_is_idempotent() {
    new_case cursor-idempotent
    fake_agent_skills

    run_setup --profile ai --skip-plugins --yes
    assert_eq "0" "$SETUP_STATUS" "first Cursor merge should succeed"
    cp "$HOME/.cursor/cli-config.json" "$CASE_ROOT/first.json"

    run_setup --profile ai --skip-plugins --yes
    assert_eq "0" "$SETUP_STATUS" "second Cursor merge should succeed"
    cmp -s "$CASE_ROOT/first.json" "$HOME/.cursor/cli-config.json" || \
        fail "second Cursor merge must leave cli-config.json byte-identical"
    assert_contains "Cursor CLI preferences already up to date" "$OUTPUT" \
        "unchanged Cursor config should be reported as up to date"
    assert_not_contains "Merged Cursor CLI preferences" "$OUTPUT" \
        "unchanged Cursor config should not be rewritten"
}

test_tracked_cursor_config_has_no_permissions() {
    "$JQ_BIN" -e 'has("permissions") | not' "$REPO_ROOT/cursor/cli-config.json" >/dev/null \
        || fail "tracked Cursor preferences must never contain permissions"
}

test_setup_dry_run_is_noninteractive_on_linux_and_darwin() {
    local os
    for os in Linux Darwin; do
        new_case "dry-run-${os}"
        write_fake uname "printf '%s\\n' '$os'"

        run_setup --dry-run --profile full --skip-plugins --yes

        assert_eq "0" "$SETUP_STATUS" "$os non-TTY dry run should succeed"
        assert_contains "Running in dry-run mode" "$OUTPUT" "$os dry run should be reported"
        [ ! -e "$HOME/.cursor/cli-config.json" ] || fail "$os dry run must not write Cursor config"
    done
}

test_setup_from_another_cwd_links_this_clone() {
    new_case other-cwd
    fake_minimal_commands

    set +e
    (cd "$CASE_ROOT" && "$BASH" "$REPO_ROOT/setup.sh" --profile minimal --skip-plugins) \
        >"$OUTPUT" 2>&1
    SETUP_STATUS=$?
    set -e

    assert_eq "0" "$SETUP_STATUS" "setup run from another directory should succeed"
    assert_eq "$REPO_ROOT/zsh/zshrc" "$(readlink "$HOME/.zshrc")" \
        "links must point into the clone containing setup.sh, not the cwd"
    assert_eq "$REPO_ROOT/git/gitconfig" "$(readlink "$HOME/.gitconfig")" \
        "gitconfig should be linked from the clone"
}

test_missing_source_is_a_failure() {
    new_case missing-source
    fake_minimal_commands
    local clone="$CASE_ROOT/clone"
    mkdir -p "$clone"
    cp -R "$REPO_ROOT/." "$clone"
    rm -f "$clone/starship/starship.toml"

    set +e
    "$BASH" "$clone/setup.sh" --profile minimal --skip-plugins >"$OUTPUT" 2>&1
    SETUP_STATUS=$?
    set -e

    assert_eq "1" "$SETUP_STATUS" "a missing required source must fail setup"
    assert_contains "Source file does not exist: $clone/starship/starship.toml" "$OUTPUT" \
        "the missing source should be named"
    assert_contains "Setup finished with failures: 1 config link(s)" "$OUTPUT" \
        "the final summary should count the failed link"
    assert_not_contains "Setup completed successfully!" "$OUTPUT" "setup must not print success"
    [ -L "$HOME/.zshrc" ] || fail "other links should still be created"
}

test_rerun_leaves_correct_links_alone() {
    new_case rerun
    fake_minimal_commands

    run_setup --profile minimal --skip-plugins
    assert_eq "0" "$SETUP_STATUS" "first run should succeed"
    run_setup --profile minimal --skip-plugins

    assert_eq "0" "$SETUP_STATUS" "second run should succeed"
    assert_not_contains "Removed existing symlink" "$OUTPUT" \
        "correct links must not be removed and recreated"
    assert_not_contains "Linked: " "$OUTPUT" "correct links must not be relinked"
}

test_setup_leaves_local_zsh_alone() {
    new_case local-zsh
    fake_minimal_commands
    mkdir -p "$HOME/.config/zsh"
    printf '%s\n' 'export DOTS_LOCAL_MARKER=1' >"$HOME/.config/zsh/local.zsh"

    run_setup --profile minimal --skip-plugins
    assert_eq "0" "$SETUP_STATUS" "setup should succeed"
    run_setup --profile minimal --skip-plugins
    assert_eq "0" "$SETUP_STATUS" "setup rerun should succeed"

    [ ! -L "$HOME/.config/zsh/local.zsh" ] || fail "local.zsh must not become a managed link"
    assert_eq "export DOTS_LOCAL_MARKER=1" "$(cat "$HOME/.config/zsh/local.zsh")" \
        "setup must not rewrite the machine-local zsh file"
    local backup
    for backup in "$HOME"/.config/zsh/local.zsh.*; do
        [ ! -e "$backup" ] || fail "setup must not back up local.zsh: $backup"
    done
}

# Runs the zshrc block that loads local.zsh, from its comment to its closing fi.
run_zshrc_local_block() {
    local block
    block=$(sed -n '/^# Machine-local additions/,/^fi$/p' "$REPO_ROOT/zsh/zshrc")
    [ -n "$block" ] || fail "zshrc should have a machine-local block"
    set +e
    HOME="$CASE_ROOT/home" "$ZSH_BIN" -f -c "$block" >"$OUTPUT" 2>&1
    ZSH_STATUS=$?
    set -e
}

test_zshrc_sources_local_zsh() {
    if [ -z "$ZSH_BIN" ]; then
        printf '# skip test_zshrc_sources_local_zsh: zsh not installed\n' >&2
        return 0
    fi
    new_case zshrc-local

    run_zshrc_local_block
    assert_eq "0" "$ZSH_STATUS" \
        "a missing local.zsh must leave status 0, or the first prompt shows an error"
    assert_eq "" "$(cat "$OUTPUT")" "a missing local.zsh must be silent"

    mkdir -p "$HOME/.config/zsh"
    printf '%s\n' 'print -r -- "local loaded"' >"$HOME/.config/zsh/local.zsh"
    run_zshrc_local_block
    assert_eq "0" "$ZSH_STATUS" "sourcing local.zsh should succeed"
    assert_eq "local loaded" "$(cat "$OUTPUT")" "local.zsh should be sourced"
}

test_zshrc_sources_local_zsh_after_prompt_and_plugins() {
    local zshrc="$REPO_ROOT/zsh/zshrc" local_line other other_line
    local_line=$(grep -n -F 'source "$HOME/.config/zsh/local.zsh"' "$zshrc" | tail -1)
    local_line=${local_line%%:*}
    [ -n "$local_line" ] || fail "zshrc should source local.zsh"
    for other in 'starship init zsh' 'zinit light' 'zicompinit' '.config/op/plugins.sh'; do
        other_line=$(grep -n -F "$other" "$zshrc" | tail -1)
        other_line=${other_line%%:*}
        [ -n "$other_line" ] || fail "zshrc should contain '$other'"
        [ "$local_line" -gt "$other_line" ] \
            || fail "local.zsh must be sourced after '$other' so its settings win"
    done
}

test_zshrc_rex_path_is_last() {
    local zshrc="$REPO_ROOT/zsh/zshrc" rex_line local_line last_path
    rex_line=$(grep -n -F 'export PATH="$REX_BIN_DIR:$PATH"' "$zshrc")
    rex_line=${rex_line%%:*}
    local_line=$(grep -n -F 'source "$HOME/.config/zsh/local.zsh"' "$zshrc" | tail -1)
    local_line=${local_line%%:*}
    last_path=$(grep -n -E 'PATH=|path\+?=|add_to_path ' "$zshrc" | tail -1)
    last_path=${last_path%%:*}
    [ -n "$rex_line" ] || fail "zshrc should put REX_BIN_DIR first in PATH"
    [ "$rex_line" -gt "$local_line" ] || fail "the Rex PATH snippet must come after local.zsh"
    assert_eq "$rex_line" "$last_path" "the Rex PATH snippet must be the last PATH change"
}

test_foreign_symlink_is_backed_up() {
    new_case foreign-link
    fake_minimal_commands
    mkdir -p "$CASE_ROOT/user"
    : >"$CASE_ROOT/user/zshrc"
    ln -s "$CASE_ROOT/user/zshrc" "$HOME/.zshrc"

    run_setup --profile minimal --skip-plugins

    assert_eq "0" "$SETUP_STATUS" "a foreign symlink should be backed up, not fail setup"
    assert_eq "$REPO_ROOT/zsh/zshrc" "$(readlink "$HOME/.zshrc")" "zshrc should be linked"
    local backup
    for backup in "$HOME"/.zshrc.old_*; do
        [ -L "$backup" ] || fail "the foreign symlink should be kept as a backup"
        assert_eq "$CASE_ROOT/user/zshrc" "$(readlink "$backup")" \
            "the backup should still point at the user's file"
    done
}

# With ~/.claude linked to the clone's claude/, each destination there is the
# source itself. Runs on a copy: the bug moved files out of the clone.
test_destination_inside_the_clone_is_left_alone() {
    new_case self-link
    fake_minimal_commands
    fake_agent_skills
    local clone="$CASE_ROOT/clone"
    local mode item
    mkdir -p "$clone"
    cp -R "$REPO_ROOT/." "$clone"
    ln -s "$clone/claude" "$HOME/.claude"

    for mode in --dry-run --yes --yes --force; do
        set +e
        "$BASH" "$clone/setup.sh" --profile ai --skip-plugins "$mode" >"$OUTPUT" 2>&1
        SETUP_STATUS=$?
        set -e

        assert_eq "0" "$SETUP_STATUS" "setup $mode should succeed when ~/.claude is the clone's claude/"
        for item in hooks scripts CLAUDE.md; do
            assert_contains "Already in place: $HOME/.claude/$item" "$OUTPUT" \
                "setup $mode should report $item as in place"
            [ ! -L "$clone/claude/$item" ] || fail "setup $mode must not link claude/$item to itself"
            (PATH="$HOST_PATH" && diff -r "$REPO_ROOT/claude/$item" "$clone/claude/$item") >/dev/null \
                || fail "setup $mode must leave the clone's claude/$item unchanged"
        done
        if ls -d "$clone"/claude/*.backup_* "$clone"/claude/CLAUDE.md.old_* >/dev/null 2>&1; then
            fail "setup $mode must not back up the clone's own files"
        fi
    done
}

# A hard link shares the source's inode but is a separate file, which git
# replaces on the next pull. It still gets a backup and a symlink.
test_hard_link_to_source_is_replaced() {
    new_case hard-link
    fake_minimal_commands
    local clone="$CASE_ROOT/clone"
    mkdir -p "$clone"
    cp -R "$REPO_ROOT/." "$clone"
    ln "$clone/zsh/zshrc" "$HOME/.zshrc"

    set +e
    "$BASH" "$clone/setup.sh" --profile minimal --skip-plugins >"$OUTPUT" 2>&1
    SETUP_STATUS=$?
    set -e

    assert_eq "0" "$SETUP_STATUS" "a hard link should not fail setup"
    [ -L "$HOME/.zshrc" ] || fail "a hard link should be replaced by a symlink"
    ls "$HOME"/.zshrc.old_* >/dev/null 2>&1 || fail "the hard link should be backed up"
}

test_managed_symlink_from_old_checkout_is_replaced() {
    new_case old-checkout-link
    fake_minimal_commands
    local old_root="$CASE_ROOT/old-dots"
    mkdir -p "$old_root/zsh"
    : >"$old_root/setup.sh"
    : >"$old_root/zsh/zshrc"
    ln -s "$old_root/zsh/zshrc" "$HOME/.zshrc"

    run_setup --profile minimal --skip-plugins

    assert_eq "0" "$SETUP_STATUS" "relinking an old checkout should succeed"
    assert_eq "$REPO_ROOT/zsh/zshrc" "$(readlink "$HOME/.zshrc")" "zshrc should be relinked"
    if ls "$HOME"/.zshrc.old_* >/dev/null 2>&1; then
        fail "a link into another dots checkout needs no backup"
    fi
}

test_present_packages_skip_apt() {
    new_case packages-present
    fake_minimal_commands

    run_setup --profile minimal --skip-plugins

    assert_eq "0" "$SETUP_STATUS" "setup with every package present should succeed"
    assert_not_contains "apt-get" "$TOOL_LOG" "apt must not run when nothing is missing"
    assert_contains "Profile packages already installed: zsh git starship fzf zoxide eza" "$OUTPUT" \
        "skipped packages should be reported"
}

test_old_nvim_is_flagged() {
    new_case old-nvim
    write_fake nvim \
        'if [ "${1:-}" = "--version" ]; then printf "%s\n" "NVIM v0.9.5"; fi' \
        'exit 0'

    run_setup --profile full --skip-plugins

    assert_contains "NVIM v0.9.5 is older than 0.10" "$OUTPUT" "an old Neovim should be flagged"
}

test_claude_hook_merge_is_idempotent() {
    new_case hook-idempotent
    mkdir -p "$HOME/.claude"
    cat >"$HOME/.claude/settings.json" <<'EOF'
{
  "model": "opus",
  "hooks": {
    "Notification": [
      {"hooks": [{"type": "command", "command": "notify-send claude"}]}
    ]
  }
}
EOF

    run_setup --profile ai
    assert_eq "0" "$SETUP_STATUS" "ai setup should succeed"
    cp "$HOME/.claude/settings.json" "$CASE_ROOT/first.json"
    run_setup --profile ai

    assert_eq "0" "$SETUP_STATUS" "second ai setup should succeed"
    cmp -s "$CASE_ROOT/first.json" "$HOME/.claude/settings.json" || \
        fail "a second merge must leave settings.json byte-identical"
    assert_eq "opus" "$(jq -r .model "$HOME/.claude/settings.json")" \
        "unrelated settings must be preserved"
    assert_eq "notify-send claude" \
        "$(jq -r '.hooks.Notification[0].hooks[0].command' "$HOME/.claude/settings.json")" \
        "unrelated hook entries must be preserved"
    assert_eq "1" "$(count_matches "block-force-push.sh" "$HOME/.claude/settings.json")" \
        "each managed hook should appear once"
}

test_claude_hook_merge_replaces_managed_entries() {
    new_case hook-replace
    local installed_hooks="$HOME/.claude/hooks"
    mkdir -p "$HOME/.claude"
    cat >"$CASE_ROOT/fragment.json" <<'EOF'
{
  "hooks": {
    "PreToolUse": [
      {"matcher": "Bash", "hooks": [
        {"type": "command", "command": "bash '{{CLAUDE_HOOKS}}/block-force-push.sh'", "timeout": 10}
      ]}
    ],
    "Stop": [
      {"hooks": [{"type": "command", "command": "bash '{{CLAUDE_HOOKS}}/session-end.sh'"}]}
    ]
  }
}
EOF
    cat >"$HOME/.claude/settings.json" <<EOF
{
  "hooks": {
    "PreToolUse": [
      {"matcher": "Bash", "hooks": [
        {"type": "command", "command": "bash $installed_hooks/block-force-push.sh", "timeout": 5},
        {"type": "command", "command": "my-guard.sh"}
      ]},
      {"matcher": "Read", "hooks": [
        {"type": "command", "command": "bash ~/tools/block-force-push.sh"}
      ]}
    ]
  }
}
EOF

    (
        # shellcheck disable=SC2034  # read by lib/claude-hooks.sh
        DRY_RUN=false
        log_info() { :; }
        log_success() { :; }
        log_warning() { printf '%s\n' "$1"; }
        command_exists() { command -v "$1" >/dev/null 2>&1; }
        # shellcheck source=lib/claude-hooks.sh
        source "$REPO_ROOT/lib/claude-hooks.sh"
        merge_claude_hooks "$CASE_ROOT/fragment.json" "$HOME/.claude/settings.json" "$installed_hooks"
    ) >"$OUTPUT" 2>&1 || fail "merge should succeed"

    local settings="$HOME/.claude/settings.json"
    assert_eq "10" \
        "$(jq '[.hooks.PreToolUse[].hooks[] | select(.command | test("hooks/block-force-push")) | .timeout | tostring] | join(",")' -r "$settings")" \
        "the managed entry should be replaced with the new timeout"
    assert_eq "bash '$installed_hooks/block-force-push.sh'" \
        "$(jq -r '[.hooks.PreToolUse[].hooks[] | select(.timeout == 10)][0].command' "$settings")" \
        "the managed entry should use the fragment's quoted command"
    assert_eq "my-guard.sh" \
        "$(jq -r '[.hooks.PreToolUse[].hooks[] | select(.command == "my-guard.sh")][0].command' "$settings")" \
        "an unrelated hook in the same group must be preserved"
    assert_eq "bash ~/tools/block-force-push.sh" \
        "$(jq -r '[.hooks.PreToolUse[] | select(.matcher == "Read")][0].hooks[0].command' "$settings")" \
        "a same-named script outside the hooks directory is not managed"
    assert_eq "bash '$installed_hooks/session-end.sh'" \
        "$(jq -r '.hooks.Stop[0].hooks[0].command' "$settings")" \
        "any event type should merge"
    ls "$settings".old_* >/dev/null 2>&1 || fail "settings.json should be backed up before writing"
}

# Every form dots has written the retired Stop hook in, mixed with user hooks
# that look stale or managed but are not on the retired list.
test_retired_hook_is_removed_and_user_hooks_survive() {
    new_case hook-retired
    fake_agent_skills
    local hooks="$HOME/.claude/hooks" settings="$HOME/.claude/settings.json" kept
    mkdir -p "$hooks"
    printf 'exit 2\n' >"$hooks/guard.sh"
    cat >"$settings" <<EOF
{
  "model": "opus",
  "hooks": {
    "Stop": [
      {"hooks": [{"type": "command", "command": "bash '$hooks/stop-hook-git-check.sh'", "timeout": 10}]}
    ],
    "SubagentStop": [
      {"hooks": [
        {"type": "command", "command": "~/.claude/hooks/stop-hook-git-check.sh"},
        {"type": "command", "command": "bash $hooks/herdr-agent-state.sh"}
      ]}
    ],
    "SessionEnd": [
      {"hooks": [{"type": "command", "command": "bash \\"\$HOME/.claude/hooks/stop-hook-git-check.sh\\""}]},
      {"hooks": [{"type": "command", "command": "bash ~/tools/stop-hook-git-check.sh"}]},
      {"hooks": [{"type": "command", "command": "$hooks/guard.sh --also $hooks/stop-hook-git-check.sh"}]}
    ],
    "PreToolUse": [
      {"matcher": "Bash", "hooks": [
        {"type": "command", "command": "bash $hooks/guard.sh --log $hooks/guard.log"},
        {"type": "command", "command": "$hooks/guard.sh; exit 0"},
        {"type": "command", "command": "$hooks/guard.sh"}
      ]}
    ],
    "Notification": [],
    "PreCompact": ["not a matcher group", null]
  }
}
EOF

    run_setup --dry-run --profile ai
    assert_eq "3" "$(count_matches "Would remove retired hook" "$OUTPUT")" \
        "a dry run should name each entry it would remove"
    assert_contains "stop-hook-git-check.sh" "$settings" "a dry run must not remove anything"

    # Setup moves the user's hooks directory aside, so guard.sh is now missing.
    run_setup --profile ai

    [ ! -e "$hooks/guard.sh" ] || fail "this case needs guard.sh to have moved to the backup"
    assert_eq "3" "$(count_matches "Removed retired hook" "$OUTPUT")" "each removal should be logged"
    assert_contains "Removed retired hook from Stop: bash '$hooks/stop-hook-git-check.sh'" "$OUTPUT" \
        "the log should name the event and the command"
    assert_eq "false" "$("$JQ_BIN" '.hooks | has("Stop")' "$settings")" \
        "an event the removal emptied should go too"
    kept=$("$JQ_BIN" -r '.hooks | del(.PostToolUse, .PreCompact) | .[][].hooks[].command' "$settings")
    assert_eq "bash $hooks/herdr-agent-state.sh
bash ~/tools/stop-hook-git-check.sh
$hooks/guard.sh --also $hooks/stop-hook-git-check.sh
bash $hooks/guard.sh --log $hooks/guard.log
$hooks/guard.sh; exit 0
$hooks/guard.sh
bash '$hooks/block-force-push.sh'" "$kept" "every hook that is not a retired dots script must survive"
    assert_eq "[]" "$("$JQ_BIN" -c '.hooks.Notification' "$settings")" \
        "an event that was already empty is left alone"
    assert_eq '["not a matcher group",null]' "$("$JQ_BIN" -c '.hooks.PreCompact' "$settings")" \
        "an entry that is not a matcher group must not stop the merge"
    assert_eq "opus" "$("$JQ_BIN" -r .model "$settings")" "unrelated settings must be preserved"
}

test_invalid_settings_json_does_not_abort() {
    new_case hook-invalid-json
    mkdir -p "$HOME/.claude"
    printf '{ not json\n' >"$HOME/.claude/settings.json"
    fake_agent_skills

    run_setup --profile ai

    assert_eq "1" "$SETUP_STATUS" "a failed hook merge should be reported in the exit status"
    assert_contains "is not valid JSON; skipping hook merge" "$OUTPUT" "the bad file should be named"
    assert_contains "Setup finished with failures: Claude hook merge" "$OUTPUT" \
        "the final summary should name the failed step"
    assert_eq "{ not json" "$(cat "$HOME/.claude/settings.json")" \
        "invalid settings.json must be left untouched"
    assert_contains "agent-skills install" "$TOOL_LOG" \
        "setup should still install agent skills after the failed merge"
}

test_ai_setup_installs_agent_skills() {
    new_case agent-skills
    fake_agent_skills

    run_setup --profile ai

    assert_eq "0" "$SETUP_STATUS" "ai setup should succeed"
    assert_eq "1" "$(count_matches "agent-skills install" "$TOOL_LOG")" \
        "the agent-skills installer should run once"
}

test_ai_setup_creates_cursor_dir_before_agent_skills() {
    new_case agent-skills-cursor-order
    AGENT_SKILLS_DIR="$CASE_ROOT/agent-skills"
    export AGENT_SKILLS_DIR
    mkdir -p "$AGENT_SKILLS_DIR/.git" "$AGENT_SKILLS_DIR/scripts"
    cat >"$AGENT_SKILLS_DIR/scripts/install.sh" <<'EOF'
#!/usr/bin/env bash
if [ -d "$HOME/.cursor" ]; then
    printf 'cursor-dir-present\n' >>"$TOOL_LOG"
else
    printf 'cursor-dir-missing\n' >>"$TOOL_LOG"
fi
EOF

    run_setup --profile ai --skip-plugins --yes

    assert_eq "0" "$SETUP_STATUS" "ai setup should succeed"
    assert_contains "cursor-dir-present" "$TOOL_LOG" \
        "Cursor config directory should exist before agent-skills/scripts/install.sh runs"
}

test_setup_configures_noninteractive_git_without_tty() {
    new_case noninteractive-git
    AGENT_SKILLS_DIR="$CASE_ROOT/no-such-clone"
    export AGENT_SKILLS_DIR
    write_fake git \
        'printf "git-env prompt=%s ssh=%s\n" "${GIT_TERMINAL_PROMPT:-unset}" "${GIT_SSH_COMMAND:-unset}" >>"$TOOL_LOG"' \
        'exit 1'

    run_setup --profile ai --skip-plugins --yes </dev/null

    assert_eq "0" "$SETUP_STATUS" "failed private skills clone should still warn and succeed"
    assert_contains "git-env prompt=0 ssh=ssh -o BatchMode=yes" "$TOOL_LOG" \
        "non-TTY setup should prevent git and ssh from prompting"
}

test_missing_agent_skills_is_only_a_warning() {
    new_case agent-skills-missing
    AGENT_SKILLS_DIR="$CASE_ROOT/no-such-clone"
    export AGENT_SKILLS_DIR

    run_setup --profile ai

    assert_eq "0" "$SETUP_STATUS" "a host without the skills repo should still set up"
    assert_contains "skipping agent skills" "$OUTPUT" "the skip should be reported"
}

test_devices_env_template_is_copied_once() {
    new_case devices-env
    local target="$HOME/.config/homelab/devices.env"

    run_setup --profile ai
    assert_eq "0" "$SETUP_STATUS" "ai setup should succeed"
    cmp -s "$REPO_ROOT/llm/devices.env.template" "$target" || \
        fail "the devices template should be copied"
    printf 'ROUTER_HOST=10.0.0.1\n' >"$target"
    run_setup --profile ai

    assert_eq "ROUTER_HOST=10.0.0.1" "$(cat "$target")" "an existing devices.env must not be overwritten"
}

test_tpm_clone_failure_does_not_abort() {
    new_case tpm-offline
    write_fake git \
        'if [ "$1" = clone ]; then exit 128; fi' \
        'exit 0'

    run_setup --profile full

    assert_eq "1" "$SETUP_STATUS" "a failed TPM clone should be reported in the exit status"
    assert_contains "Setup finished with failures: Tmux Plugin Manager install" "$OUTPUT" \
        "the final summary should name the failed step"
    assert_contains "Could not clone Catppuccin vim theme" "$OUTPUT" \
        "the vim theme clone failure should only warn"
    assert_contains "Checking NVChad installation" "$OUTPUT" "later steps should still run"
}

test_vim_catppuccin_is_cloned_once() {
    new_case vim-theme
    write_fake git \
        'printf "git %s\n" "$*" >>"$TOOL_LOG"' \
        'if [ "$1" = clone ]; then mkdir -p "${@: -1}"; fi' \
        'exit 0'

    run_setup --profile full
    run_setup --profile full

    assert_eq "1" "$(count_matches "clone --depth=1 https://github.com/catppuccin/vim $HOME/.vim/pack/themes/start/catppuccin" "$TOOL_LOG")" \
        "the Catppuccin vim theme should be cloned shallowly, once"
}

test_rex_linux_falls_back_to_preview_and_persists() {
    new_case rex-linux
    fake_minimal_commands
    fake_rex_linux missing

    run_setup --profile minimal --profile remote --skip-plugins

    assert_eq "0" "$SETUP_STATUS" "Rex should install on arm64 Debian"
    local sources="$REX_APT_ETC/sources.list.d/rex.sources"
    assert_contains "Suites: preview" "$sources" "no stable release means the preview channel"
    assert_contains "Architectures: arm64" "$sources" "the source should name dpkg's architecture"
    assert_contains "Signed-By: $REX_APT_ETC/keyrings/rex-archive-keyring.gpg" "$sources" \
        "the source should trust only the Rex keyring"
    [ -f "$REX_APT_ETC/keyrings/rex-archive-keyring.gpg" ] || fail "the keyring should be saved"
    assert_contains "Pin-Priority: -1" "$REX_APT_ETC/preferences.d/rex" \
        "the pin should block the unrelated Perl rex"
    assert_contains "apt-get install -y --allow-downgrades" "$TOOL_LOG" "rex should be installed"
    assert_contains "systemctl --user enable --now rex.socket" "$TOOL_LOG" \
        "the user socket should be enabled"
    assert_contains "loginctl enable-linger jray" "$TOOL_LOG" "linger should be turned on"
    assert_contains "ExecStart=/usr/bin/rex server run --log-format text --max-sessions 9 --tailscale --tailscale-hostname host-rex" \
        "$REX_DROPIN" "the drop-in should add built-in Tailscale named after the short hostname"
    assert_contains "ExecStart=" "$REX_DROPIN" "the drop-in should clear the packaged ExecStart"
    assert_not_contains "allow-tailnet-members" "$REX_DROPIN" "only the owner may connect by default"
    assert_contains "systemctl --user daemon-reload" "$TOOL_LOG" "the user manager should reload"
    assert_not_contains "restart" "$TOOL_LOG" "a running server must not be restarted"
    assert_contains "rex server tailscale login" "$OUTPUT" "the first sign-in step should be printed"
}

test_rex_rerun_changes_nothing() {
    new_case rex-rerun
    fake_minimal_commands
    fake_rex_linux missing
    run_setup --profile minimal --profile remote --skip-plugins
    assert_eq "0" "$SETUP_STATUS" "first Rex run should succeed"

    write_fake dpkg-query 'printf "%s" "Superlogical <hello@superlogical.com>"'
    write_fake systemctl 'printf "systemctl %s\n" "$*" >>"$TOOL_LOG"' 'exit 0'
    write_fake loginctl 'printf "loginctl %s\n" "$*" >>"$TOOL_LOG"' \
        'case "$1" in show-user) echo yes ;; esac'
    : >"$TOOL_LOG"
    run_setup --profile minimal --profile remote --skip-plugins

    assert_eq "0" "$SETUP_STATUS" "second Rex run should succeed"
    assert_not_contains "apt-get" "$TOOL_LOG" "an installed Rex with unchanged repo files needs no apt"
    assert_not_contains "enable --now" "$TOOL_LOG" "an enabled socket is left alone"
    assert_not_contains "enable-linger" "$TOOL_LOG" "linger already on is left alone"
    assert_not_contains "Wrote " "$OUTPUT" "unchanged repo files are not rewritten"
    assert_not_contains "daemon-reload" "$TOOL_LOG" "an unchanged drop-in needs no reload"
    assert_contains "Tailscale drop-in already up to date (host-rex)" "$OUTPUT" \
        "the rerun should report the drop-in as current"
    local old
    for old in "$REX_DROPIN".old_*; do
        [ ! -e "$old" ] || fail "an unchanged drop-in must not be backed up"
    done
}

test_rex_prefers_stable_once_it_exists() {
    new_case rex-stable
    fake_minimal_commands
    fake_rex_linux present

    run_setup --profile minimal --profile remote --skip-plugins

    assert_eq "0" "$SETUP_STATUS" "Rex should install from stable"
    assert_contains "Suites: stable" "$REX_APT_ETC/sources.list.d/rex.sources" \
        "stable should win when it exists"
}

test_rex_skips_unsupported_arch() {
    new_case rex-armhf
    fake_minimal_commands
    fake_rex_linux missing
    write_fake dpkg 'printf "%s\n" armhf'

    run_setup --profile minimal --profile remote --skip-plugins

    assert_eq "0" "$SETUP_STATUS" "an unsupported architecture is a clean skip"
    assert_contains "no package for architecture 'armhf'" "$OUTPUT" "the skip should be reported"
    assert_not_contains "curl" "$TOOL_LOG" "nothing should be downloaded"
}

test_rex_rejects_wrong_signing_key() {
    new_case rex-bad-key
    fake_minimal_commands
    fake_rex_linux missing
    write_fake gpg 'echo "fpr:::::::::0000000000000000000000000000000000000000:"'

    run_setup --profile minimal --profile remote --skip-plugins

    assert_eq "1" "$SETUP_STATUS" "a wrong key is a reported failure"
    assert_contains "Setup finished with failures: Rex install" "$OUTPUT" "the summary should name Rex"
    [ ! -e "$REX_APT_ETC/keyrings/rex-archive-keyring.gpg" ] || fail "an untrusted key must not be saved"
    assert_not_contains "apt-get" "$TOOL_LOG" "apt must not run with an untrusted key"
}

test_rex_mac_without_app_is_a_manual_step() {
    new_case rex-mac
    fake_minimal_commands
    write_fake uname 'case "${1:-}" in -n) echo host2.local ;; *) echo Darwin ;; esac'

    run_setup --profile minimal --profile remote --skip-plugins

    assert_eq "0" "$SETUP_STATUS" "a missing Rex.app must not fail setup"
    if [ ! -d /Applications/Rex.app ]; then
        assert_contains "Rex for Mac is not installed" "$OUTPUT" "the manual step should be printed"
    fi
    assert_contains "Settings > Server > Tailscale" "$OUTPUT" "the Mac Tailscale step should be printed"
    assert_contains "Preferred Hostname to host2-rex" "$OUTPUT" "the Mac device name should match host2-rex"
    [ ! -e "$HOME/.config/systemd" ] || fail "macOS must not get a systemd drop-in"
}

test_rex_opt_out() {
    new_case rex-opt-out
    fake_minimal_commands
    fake_rex_linux missing

    DOTS_SKIP_REX=1 run_setup --profile minimal --profile remote --skip-plugins

    assert_eq "0" "$SETUP_STATUS" "opting out should succeed"
    assert_not_contains "curl" "$TOOL_LOG" "opting out should skip Rex entirely"
}

test_rex_is_not_in_minimal() {
    new_case rex-not-minimal
    fake_minimal_commands
    fake_rex_linux missing

    run_setup --profile minimal --skip-plugins

    assert_eq "0" "$SETUP_STATUS" "minimal should succeed"
    assert_not_contains "superlogical" "$TOOL_LOG" "minimal must not touch Rex"
    [ ! -e "$REX_DROPIN" ] || fail "no Tailscale drop-in without the remote profile"
}

test_full_profile_includes_remote() {
    new_case rex-full
    fake_minimal_commands
    fake_rex_linux missing

    run_setup --profile full --skip-plugins

    assert_contains "pkgs.superlogical.com/rex" "$TOOL_LOG" "full should install Rex"
    assert_contains "--tailscale-hostname host-rex" "$REX_DROPIN" "full should write the Tailscale drop-in"
}

test_remote_profile_on_its_own() {
    new_case rex-remote-only
    fake_rex_linux missing

    run_setup --profile remote --skip-plugins

    assert_eq "0" "$SETUP_STATUS" "remote alone links nothing and should still succeed"
    assert_contains "--tailscale-hostname host-rex" "$REX_DROPIN" "remote alone should write the drop-in"
    [ ! -e "$HOME/.zshrc" ] || fail "remote alone must not link minimal's config"
}

test_rex_tailscale_replaces_a_hand_written_dropin() {
    new_case rex-hand-dropin
    fake_minimal_commands
    fake_rex_linux missing
    mkdir -p "$(dirname "$REX_DROPIN")"
    printf '%s\n' '[Service]' 'ExecStart=' 'ExecStart=/usr/bin/rex server run --tailscale' >"$REX_DROPIN"

    run_setup --profile minimal --profile remote --skip-plugins

    assert_eq "0" "$SETUP_STATUS" "replacing a hand-written drop-in should succeed"
    assert_contains "--tailscale-hostname host-rex" "$REX_DROPIN" "the drop-in should be the managed one"
    ls "$(dirname "$REX_DROPIN")"/tailscale.conf.old_* >/dev/null 2>&1 \
        || fail "the hand-written drop-in should be backed up"
}

test_rex_tailscale_options() {
    new_case rex-ts-members
    fake_minimal_commands
    fake_rex_linux missing
    DOTS_REX_TAILSCALE_ALLOW_TAILNET_MEMBERS=1 DOTS_REX_TAILSCALE_HOSTNAME=Host2-Rex \
        run_setup --profile minimal --profile remote --skip-plugins
    assert_eq "0" "$SETUP_STATUS" "the opt-in flags should succeed"
    assert_contains "--tailscale --tailscale-hostname host2-rex --tailscale-allow-tailnet-members" \
        "$REX_DROPIN" "the override and tailnet-members opt-in should be applied"

    new_case rex-ts-off
    fake_minimal_commands
    fake_rex_linux missing
    DOTS_REX_TAILSCALE=0 run_setup --profile minimal --profile remote --skip-plugins
    assert_eq "0" "$SETUP_STATUS" "skipping Tailscale should succeed"
    assert_contains "systemctl --user enable --now rex.socket" "$TOOL_LOG" "Rex itself is still set up"
    [ ! -e "$REX_DROPIN" ] || fail "DOTS_REX_TAILSCALE=0 must not write the drop-in"

    new_case rex-ts-badname
    fake_minimal_commands
    fake_rex_linux missing
    DOTS_REX_TAILSCALE_HOSTNAME=bad_name run_setup --profile minimal --profile remote --skip-plugins
    assert_eq "1" "$SETUP_STATUS" "an invalid device name is a reported failure"
    assert_contains "Setup finished with failures: Rex Tailscale" "$OUTPUT" "the summary should name it"
    [ ! -e "$REX_DROPIN" ] || fail "an invalid name must not be written"
}

test_rex_no_user_manager_is_a_failure() {
    new_case rex-no-manager
    fake_minimal_commands
    fake_rex_linux missing
    unset XDG_RUNTIME_DIR
    write_fake systemctl \
        'printf "systemctl %s\n" "$*" >>"$TOOL_LOG"' \
        'case "$*" in *show-environment*) exit 1 ;; esac' \
        'exit 0'

    run_setup --profile minimal --profile remote --skip-plugins

    assert_eq "1" "$SETUP_STATUS" "remote with no user manager must not report success"
    assert_contains "no systemd user manager reachable" "$OUTPUT" "the cause should be a warning"
    assert_contains "Setup finished with failures: Rex server" "$OUTPUT" "the summary should name it"
    [ ! -e "$REX_DROPIN" ] || fail "no drop-in without a user manager"
}

test_rex_finds_user_manager_through_run_user() {
    new_case rex-run-user
    fake_minimal_commands
    fake_rex_linux missing
    unset XDG_RUNTIME_DIR
    mkdir -p "$REX_RUN_USER_BASE/1000"
    : >"$REX_RUN_USER_BASE/1000/bus"
    write_fake systemctl \
        'printf "systemctl %s\n" "$*" >>"$TOOL_LOG"' \
        'case "$*" in *show-environment*) [ "${XDG_RUNTIME_DIR:-}" = "$REX_RUN_USER_BASE/1000" ] || exit 1 ;; esac' \
        'case "$*" in *is-enabled*) exit 1 ;; esac' \
        'exit 0'

    run_setup --profile minimal --profile remote --skip-plugins

    assert_eq "0" "$SETUP_STATUS" "the manager should be found through /run/user/<uid>/bus"
    assert_contains "--tailscale-hostname host-rex" "$REX_DROPIN" "the drop-in should be written"
}

test_rex_service_run_directly_is_set_up() {
    new_case rex-service-direct
    fake_minimal_commands
    fake_rex_linux missing
    write_fake systemctl \
        'printf "systemctl %s\n" "$*" >>"$TOOL_LOG"' \
        'case "$*" in' \
        '  *"is-enabled rex.socket"*) exit 1 ;;' \
        '  *"is-enabled rex.service"*) exit 0 ;;' \
        '  *"enable --now rex.socket"*) exit 1 ;;' \
        'esac' \
        'exit 0'
    mkdir -p "$(dirname "$REX_DROPIN")"
    printf '%s\n' '[Service]' 'ExecStart=' 'ExecStart=/usr/bin/rex server run --block-dir x' \
        >"$(dirname "$REX_DROPIN")/override.conf"

    run_setup --profile minimal --profile remote --skip-plugins

    assert_eq "0" "$SETUP_STATUS" "a directly enabled rex.service is already set up"
    assert_not_contains "enable --now rex.socket" "$TOOL_LOG" "the socket must not be forced on"
    assert_contains "--tailscale-hostname host-rex" "$REX_DROPIN" "Tailscale should still be configured"
    assert_contains "override.conf also sets ExecStart" "$OUTPUT" "a competing ExecStart should be warned about"
}

test_rex_own_dropin_is_rewritten_in_place_and_keeps_choices() {
    new_case rex-own-dropin
    fake_minimal_commands
    fake_rex_linux missing

    DOTS_REX_TAILSCALE_HOSTNAME=pi-custom DOTS_REX_TAILSCALE_ALLOW_TAILNET_MEMBERS=1 \
        run_setup --profile minimal --profile remote --skip-plugins
    assert_eq "0" "$SETUP_STATUS" "first run should succeed"
    printf '%s\n' '[Service]' 'ExecStart=/usr/bin/rex server run --log-format json' >"$REX_USER_UNIT"

    run_setup --profile minimal --profile remote --skip-plugins

    assert_eq "0" "$SETUP_STATUS" "rerun should succeed"
    assert_contains "ExecStart=/usr/bin/rex server run --log-format json --tailscale --tailscale-hostname pi-custom --tailscale-allow-tailnet-members" \
        "$REX_DROPIN" "a new package ExecStart should be picked up with the earlier choices kept"

    DOTS_REX_TAILSCALE_ALLOW_TAILNET_MEMBERS=0 run_setup --profile minimal --profile remote --skip-plugins
    assert_not_contains "allow-tailnet-members" "$REX_DROPIN" "=0 should turn the allow flag off"
    assert_contains "--tailscale-hostname pi-custom" "$REX_DROPIN" "the custom name should stay"

    local old
    for old in "$REX_DROPIN".old_*; do
        [ ! -e "$old" ] || fail "dots' own drop-in must be overwritten in place, not backed up"
    done
}

test_rex_probe_does_not_start_a_stopped_server() {
    new_case rex-probe
    fake_minimal_commands
    fake_rex_linux missing
    write_fake rex 'printf "rex %s\n" "$*" >>"$TOOL_LOG"' \
        'echo "{\"login_url\": \"https://login.tailscale.com/a/abc123\"}"'
    write_fake systemctl \
        'printf "systemctl %s\n" "$*" >>"$TOOL_LOG"' \
        'case "$*" in *is-enabled*) exit 1 ;; *is-active*) exit 3 ;; esac' \
        'exit 0'

    run_setup --profile minimal --profile remote --skip-plugins
    run_setup --profile minimal --profile remote --skip-plugins

    assert_eq "0" "$SETUP_STATUS" "setup should succeed with the server stopped"
    assert_not_contains "rex --autostart=false" "$TOOL_LOG" "a stopped server must not be probed (that starts it)"

    write_fake systemctl \
        'printf "systemctl %s\n" "$*" >>"$TOOL_LOG"' \
        'case "$*" in *is-enabled*) exit 1 ;; esac' \
        'exit 0'
    run_setup --profile minimal --profile remote --skip-plugins

    assert_contains "rex --autostart=false server status --json" "$TOOL_LOG" "a running server should be asked"
    assert_contains "Open: https://login.tailscale.com/a/abc123" "$OUTPUT" "its sign-in link should be printed"
}

test_rex_dry_run_with_remote_changes_nothing() {
    new_case rex-dry-run
    fake_minimal_commands
    fake_rex_linux missing

    run_setup --dry-run --profile remote

    assert_eq "0" "$SETUP_STATUS" "the dry run should succeed"
    assert_contains "Would write $REX_DROPIN to add Rex's built-in Tailscale (host-rex)" "$OUTPUT" \
        "the dry run should name the drop-in and device"
    [ ! -e "$REX_DROPIN" ] || fail "a dry run must not write the drop-in"
    [ ! -e "$REX_APT_ETC" ] || fail "a dry run must not write apt files"
    assert_not_contains "systemctl" "$TOOL_LOG" "a dry run must not call systemctl"
    assert_not_contains "curl" "$TOOL_LOG" "a dry run must not download"
}

test_font_failures_are_reported_but_not_fatal() {
    new_case font-download-fails
    write_fake curl 'exit 22'
    run_setup --profile full --skip-plugins
    assert_eq "1" "$SETUP_STATUS" "a failed font download should be reported in the exit status"
    assert_contains "Setup finished with failures: JetBrains Mono Nerd Font" "$OUTPUT" \
        "the final summary should name the font"
    [ -L "$HOME/.zshrc" ] || fail "linking should still run after a failed font download"

    new_case font-no-unzip
    rm "$FAKE_BIN/unzip"
    run_setup --profile full --skip-plugins
    assert_eq "1" "$SETUP_STATUS" "a missing unzip should be reported in the exit status"
    assert_contains "Setup finished with failures: JetBrains Mono Nerd Font" "$OUTPUT" \
        "the final summary should name the font when unzip is missing"

    new_case font-cache-fails
    write_fake fc-cache 'exit 1'
    run_setup --profile full --skip-plugins
    assert_eq "0" "$SETUP_STATUS" "a failed fc-cache is only a warning"
    assert_contains "Could not refresh the font cache" "$OUTPUT" "the failed fc-cache should be reported"
    [ -L "$HOME/.zshrc" ] || fail "linking should still run after a failed fc-cache"

    new_case font-no-curl
    rm -f "$FAKE_BIN/curl"
    # wget is not on the fake PATH either, so download has no tool.
    run_setup --profile full --skip-plugins
    assert_eq "1" "$SETUP_STATUS" "missing curl and wget should be reported"
    assert_contains "Setup finished with failures: JetBrains Mono Nerd Font" "$OUTPUT" \
        "the final summary should name the font when no downloader exists"
    [ -L "$HOME/.zshrc" ] || fail "linking should still run after a missing downloader"

    new_case font-empty-archive
    write_fake unzip 'exit 0'
    run_setup --profile full --skip-plugins
    assert_eq "1" "$SETUP_STATUS" "an empty font archive should be reported"
    assert_contains "Setup finished with failures: JetBrains Mono Nerd Font" "$OUTPUT" \
        "the final summary should name the font when the archive has no files"
    [ -L "$HOME/.zshrc" ] || fail "linking should still run after an empty archive"
}

# $TOOLS_BIN without jq, for the cases where the host has none.
path_without_jq() {
    cp -R "$TOOLS_BIN" "$CASE_ROOT/tools"
    rm "$CASE_ROOT/tools/jq"
    PATH="$FAKE_BIN:$CASE_ROOT/tools"
}

test_missing_jq_is_a_failure_for_ai() {
    new_case no-jq
    fake_agent_skills
    path_without_jq

    run_setup --profile ai
    assert_eq "1" "$SETUP_STATUS" "ai without jq registers no hooks, so it must not report success"
    assert_contains "Setup finished with failures: jq is missing" "$OUTPUT" \
        "the final summary should name jq"

    run_setup --dry-run --profile ai
    assert_eq "0" "$SETUP_STATUS" "a dry run would have installed jq, so it is not a failure"
}

test_brew_outside_path_is_used_for_the_whole_run() {
    new_case brew-not-on-path
    fake_agent_skills
    path_without_jq
    rm "$FAKE_BIN/brew"
    local prefix="$HOME/.linuxbrew"
    mkdir -p "$prefix/bin"
    printf '%s\n' '#!/usr/bin/env bash' \
        "[ \"\$1\" != install ] || ln -sf '$JQ_BIN' '$prefix/bin/jq'" >"$prefix/bin/brew"
    chmod +x "$prefix/bin/brew"

    run_setup --profile ai --brew

    assert_eq "0" "$SETUP_STATUS" "a jq that brew just installed should be found"
    assert_contains "block-force-push.sh" "$HOME/.claude/settings.json" \
        "the hooks should be registered with the new jq"
}

test_user_hooks_moved_aside_are_named() {
    new_case user-hooks
    fake_agent_skills
    local hooks="$HOME/.claude/hooks" backup
    mkdir -p "$hooks"
    printf 'exit 2\n' >"$hooks/my-guard.sh"
    printf 'mine\n' >"$hooks/shellcheck.sh"
    cp "$REPO_ROOT/claude/hooks/block-force-push.sh" "$hooks/"

    run_setup --dry-run --profile ai
    assert_contains "Your hooks would stop running: my-guard.sh shellcheck.sh" "$OUTPUT" \
        "a dry run should name the hooks"

    run_setup --profile ai
    assert_eq "0" "$SETUP_STATUS" "moving the hooks directory aside is not a failure"
    assert_contains "Your hooks no longer run: my-guard.sh shellcheck.sh" "$OUTPUT" \
        "a missing hook and a replaced one should be named; an identical copy should not"
    backup=$(echo "$HOME"/.claude/hooks.backup_*)
    assert_contains "from $backup " "$OUTPUT" "the warning should say where the hooks are"
    assert_eq "exit 2" "$(cat "$backup/my-guard.sh")" "the user's hook should be intact in the backup"

    run_setup --profile ai
    assert_not_contains "Your hooks" "$OUTPUT" "a rerun has nothing to warn about"

    new_case user-hooks-link
    fake_agent_skills
    mkdir -p "$HOME/.claude" "$CASE_ROOT/mine"
    printf 'exit 2\n' >"$CASE_ROOT/mine/my-guard.sh"
    ln -s "$CASE_ROOT/mine" "$HOME/.claude/hooks"
    run_setup --profile ai
    assert_contains "Your hooks no longer run: my-guard.sh" "$OUTPUT" \
        "hooks behind the user's own symlink should be named too"

    new_case user-hooks-force
    fake_agent_skills
    mkdir -p "$HOME/.claude/hooks"
    printf 'exit 2\n' >"$HOME/.claude/hooks/my-guard.sh"
    run_setup --force --profile ai
    assert_contains "Your hooks no longer run: my-guard.sh" "$OUTPUT" \
        "hooks that --force deleted should be named"
    assert_not_contains "Copy them" "$OUTPUT" "there is no backup to copy from with --force"
}

test_real_files_and_directories_are_backed_up_intact() {
    new_case real-backups
    fake_minimal_commands
    mkdir -p "$HOME/.config/ghostty/themes"
    printf 'my zshrc\n' >"$HOME/.zshrc"
    printf 'my config\n' >"$HOME/.config/ghostty/config"
    printf 'my theme\n' >"$HOME/.config/ghostty/themes/mine"

    run_setup --profile minimal --skip-plugins

    assert_eq "0" "$SETUP_STATUS" "setup over existing config should succeed"
    assert_eq "$REPO_ROOT/zsh/zshrc" "$(readlink "$HOME/.zshrc")" "zshrc should be linked"
    assert_eq "$REPO_ROOT/ghostty" "$(readlink "$HOME/.config/ghostty")" "ghostty should be linked"
    assert_eq "my zshrc" "$(cat "$HOME"/.zshrc.old_*)" "the file's contents should be in the backup"
    assert_eq "my config" "$(cat "$HOME"/.config/ghostty.backup_*/config)" \
        "the directory's files should be in the backup"
    assert_eq "my theme" "$(cat "$HOME"/.config/ghostty.backup_*/themes/mine)" \
        "nested files should be in the backup"
}

test_backups_in_the_same_second_are_all_kept() {
    new_case same-second-backups
    fake_minimal_commands
    write_fake date 'printf "%s\n" 2026-01-02_03-04-05'
    local backup="$HOME/.zshrc.old_2026-01-02_03-04-05"
    local content

    # A dangling symlink still holds the name, though -e says it is not there.
    ln -s "$CASE_ROOT/gone" "$HOME/.zshrc"
    run_setup --profile minimal --skip-plugins
    assert_eq "0" "$SETUP_STATUS" "setup over a dangling symlink should succeed"
    for content in first second; do
        rm "$HOME/.zshrc"
        printf '%s\n' "$content" >"$HOME/.zshrc"
        run_setup --profile minimal --skip-plugins
        assert_eq "0" "$SETUP_STATUS" "setup over the $content file should succeed"
    done

    [ -L "$backup" ] || fail "a later backup must not replace the symlink's backup"
    assert_eq "first" "$(cat "$backup.1")" "the first file should keep its own backup"
    assert_eq "second" "$(cat "$backup.2")" "the second file should get its own backup"
}

# An app can save its config between the backup and the link. $1 is the tool
# setup runs in that window: mv saves just after the backup, ln just before
# the link itself.
check_late_save_is_kept() {
    local tool=$1 first_zshrc_backup
    new_case "late-save-$tool"
    fake_minimal_commands
    mkdir -p "$HOME/.config/ghostty"
    printf 'old zshrc\n' >"$HOME/.zshrc"
    printf 'old config\n' >"$HOME/.config/ghostty/config"
    # Advance one second per call so the rerun does not collide with the first
    # backup name. #85 covers same-second collisions; merge that first.
    : >"$CASE_ROOT/date.count"
    write_fake date \
        "n=\$(wc -l <\"$CASE_ROOT/date.count\")" \
        "printf 'x\\n' >>\"$CASE_ROOT/date.count\"" \
        'printf "2026-01-02_03-04-%02d\n" "$n"'
    export REAL_TOOL="$TOOLS_BIN/$tool"
    write_fake "$tool" \
        'save() {' \
        '    case " $* " in' \
        '        *" $HOME/.zshrc "*) printf "new zshrc\n" >"$HOME/.zshrc" ;;' \
        '        *" $HOME/.config/ghostty "*)' \
        '            mkdir -p "$HOME/.config/ghostty"' \
        '            printf "new config\n" >"$HOME/.config/ghostty/config" ;;' \
        '    esac' \
        '}' \
        '[ "${0##*/}" != ln ] || save "$@"' \
        '"$REAL_TOOL" "$@" || exit' \
        '[ "${0##*/}" != mv ] || save "$@"'

    run_setup --profile minimal --skip-plugins

    assert_eq "1" "$SETUP_STATUS" "$tool: a refused link must fail setup"
    [ ! -L "$HOME/.zshrc" ] || fail "$tool: the new file must not be replaced by a link"
    assert_eq "new zshrc" "$(cat "$HOME/.zshrc")" "$tool: the new file should be kept"
    assert_eq "old zshrc" "$(cat "$HOME"/.zshrc.old_*)" "$tool: the backup should be kept"
    first_zshrc_backup=$(printf '%s\n' "$HOME"/.zshrc.old_*)
    assert_eq "config" "$(ls -A "$HOME/.config/ghostty")" \
        "$tool: the new directory should hold only what the app wrote"
    assert_eq "new config" "$(cat "$HOME/.config/ghostty/config")" \
        "$tool: the new directory's file should be kept"
    assert_contains "Not linked, $HOME/.zshrc appeared after the backup" "$OUTPUT" \
        "$tool: the refused file should be named"
    assert_contains "Not linked, $HOME/.config/ghostty appeared after the backup" "$OUTPUT" \
        "$tool: the refused directory should be named"
    assert_contains "Setup finished with failures: 2 config link(s)" "$OUTPUT" \
        "$tool: the summary should count the refused links"
    [ -L "$HOME/.zshenv" ] || fail "$tool: other links should still be created"

    rm -f "$FAKE_BIN/$tool"
    run_setup --profile minimal --skip-plugins
    assert_eq "0" "$SETUP_STATUS" "$tool: a rerun should succeed"
    assert_eq "$REPO_ROOT/zsh/zshrc" "$(readlink "$HOME/.zshrc")" "$tool: a rerun should link"
    assert_eq "old zshrc" "$(cat "$first_zshrc_backup")" \
        "$tool: the first backup must still exist after a rerun"
}

test_file_saved_after_backup_is_kept() {
    check_late_save_is_kept mv
    check_late_save_is_kept ln
}

# After ln creates a symlink, a regular file can replace it before the
# broken-link cleanup. The [ -L ] guard must keep that file.
test_file_during_broken_link_cleanup_is_kept() {
    new_case broken-link-cleanup-file
    fake_minimal_commands
    export REAL_TOOL="$TOOLS_BIN/ln"
    write_fake ln \
        '"$REAL_TOOL" "$@" || exit' \
        'case " $* " in' \
        '    *" $HOME/.zshrc "*)' \
        '        rm -f "$HOME/.zshrc"' \
        '        printf "saved during cleanup\n" >"$HOME/.zshrc" ;;' \
        'esac'

    run_setup --profile minimal --skip-plugins

    assert_eq "1" "$SETUP_STATUS" "a file in the broken-link path must fail setup"
    [ ! -L "$HOME/.zshrc" ] || fail "the destination must stay a regular file"
    assert_eq "saved during cleanup" "$(cat "$HOME/.zshrc")" \
        "broken-link cleanup must not remove a regular file"
    assert_contains "Symlink created but target is broken: $HOME/.zshrc" "$OUTPUT" \
        "the broken-link path should be reported"
}

test_setup_dry_run_leaves_home_identical() {
    new_case dry-run-home
    mkdir -p "$HOME/.config/nvim" "$HOME/.claude/hooks"
    printf 'my zshrc\n' >"$HOME/.zshrc"
    printf 'my init\n' >"$HOME/.config/nvim/init.lua"
    printf 'exit 2\n' >"$HOME/.claude/hooks/my-guard.sh"
    printf '{"model": "opus"}\n' >"$HOME/.claude/settings.json"
    ln -s "$CASE_ROOT/elsewhere" "$HOME/.vimrc"
    snapshot_home >"$CASE_ROOT/before"

    run_setup --dry-run --profile full --brew

    assert_eq "0" "$SETUP_STATUS" "the dry run should succeed"
    snapshot_home >"$CASE_ROOT/after"
    cmp -s "$CASE_ROOT/before" "$CASE_ROOT/after" || fail "a dry run must leave HOME unchanged"
}

test_gitconfig_local_survives_a_rerun() {
    new_case gitconfig-local
    fake_minimal_commands
    run_setup --profile minimal --skip-plugins
    [ -f "$HOME/.gitconfig.local" ] || fail "setup should install the template"
    printf '[user]\n\tname = Me\n' >"$HOME/.gitconfig.local"
    cp "$HOME/.gitconfig.local" "$CASE_ROOT/mine"

    run_setup --profile minimal --skip-plugins

    assert_eq "0" "$SETUP_STATUS" "the rerun should succeed"
    cmp -s "$CASE_ROOT/mine" "$HOME/.gitconfig.local" || fail "a rerun must not change ~/.gitconfig.local"
}

test_gitconfig_local_copy_failure_is_reported() {
    new_case gitconfig-local-copy-failure
    fake_minimal_commands
    # The link's parent directory is missing, so cp fails on macOS and Linux.
    ln -s "$CASE_ROOT/absent/gitconfig.local" "$HOME/.gitconfig.local"

    run_setup --profile minimal --skip-plugins

    assert_eq "1" "$SETUP_STATUS" "a failed gitconfig.local copy must fail setup"
    assert_contains "Setup finished with failures: gitconfig.local template copy" "$OUTPUT" \
        "the final summary should name the failed copy"
    assert_not_contains "Setup completed successfully!" "$OUTPUT" "setup must not print success"
}

# Runs the status line on a cached usage response, so it needs no network or
# credentials. The five-hour limit resets at 3:00pm UTC, the weekly one on 1-5.
run_status_line() {
    mkdir -p "$CASE_ROOT/tmp"
    printf '%s\n' '{"_subscription_type":"max",
      "five_hour":{"utilization":10,"resets_at":"2026-01-02T15:00:00.123Z"},
      "seven_day":{"utilization":20,"resets_at":"2026-01-05T08:00:00Z"}}' \
        >"$CASE_ROOT/tmp/claude-statusline-usage.json"
    printf '{"cwd":"/"}' | TZ=UTC TMPDIR="$CASE_ROOT/tmp" \
        "$BASH" "$REPO_ROOT/claude/scripts/context-bar.sh" >"$OUTPUT" 2>/dev/null
}

test_status_line_reset_times() {
    new_case status-line-host-date
    run_status_line
    assert_contains "3:00pm" "$OUTPUT" "this host's date should give the five-hour reset time"
    assert_contains " 1-5" "$OUTPUT" "this host's date should give the weekly reset date"

    # GNU date has no -j. Formatting goes to the host's date, BSD or GNU.
    new_case status-line-gnu-date
    local host_date
    host_date=$(PATH="$HOST_PATH" command -v date)
    write_fake date \
        'case "$*" in' \
        '    *-j*) echo "date: invalid option -- j" >&2; exit 1 ;;' \
        '    "-d @"*)' \
        "        '$host_date' -r \"\${2#@}\" \"\$3\" 2>/dev/null || exec '$host_date' \"\$@\" ;;" \
        '    "-d 2026-01-02"*) echo 1767366000 ;;' \
        '    "-d 2026-01-05"*) echo 1767600000 ;;' \
        "    *) exec '$host_date' \"\$@\" ;;" \
        'esac'
    run_status_line
    assert_contains "3:00pm" "$OUTPUT" "GNU date should give the five-hour reset time"
    assert_contains " 1-5" "$OUTPUT" "GNU date should give the weekly reset date"

    # Explicit timezone offsets (+00:00 without fractional seconds, and -05:00 with them)
    # must parse under BSD date (-j -f) too, not only GNU date (-d).
    new_case status-line-bsd-offsets
    write_fake date \
        'case "$*" in' \
        '    -d*) echo "date: illegal option -- d" >&2; exit 1 ;;' \
        '    "-j -f %Y-%m-%dT%H:%M:%S%z 2026-01-02T10:00:00-0500 +%s") echo 1767366000 ;;' \
        '    "-j -f %Y-%m-%dT%H:%M:%S%z 2026-01-05T08:00:00+0000 +%s") echo 1767600000 ;;' \
        '    "-j -f "*) exit 1 ;;' \
        '    "-j -r 1767366000 +%l:%M%p") echo " 3:00PM" ;;' \
        '    "-j -r 1767600000 +%m-%e") echo "01- 5" ;;' \
        "    *) exec '$host_date' \"\$@\" ;;" \
        'esac'
    mkdir -p "$CASE_ROOT/tmp"
    printf '%s\n' '{"_subscription_type":"max",
      "five_hour":{"utilization":10,"resets_at":"2026-01-02T10:00:00.456-05:00"},
      "seven_day":{"utilization":20,"resets_at":"2026-01-05T08:00:00+00:00"}}' \
        >"$CASE_ROOT/tmp/claude-statusline-usage.json"
    printf '{"cwd":"/"}' | TZ=UTC TMPDIR="$CASE_ROOT/tmp" \
        "$BASH" "$REPO_ROOT/claude/scripts/context-bar.sh" >"$OUTPUT" 2>/dev/null
    assert_contains "3:00pm" "$OUTPUT" "BSD date should preserve -05:00 offset with fractional seconds"
    assert_contains " 1-5" "$OUTPUT" "BSD date should parse +00:00 offset without fractional seconds"
}

test_status_line_handles_zero_context_window() {
    new_case status-line-zero-ctx
    mkdir -p "$CASE_ROOT/tmp"
    local rc=0
    printf '{"cwd":"/","context_window":{"context_window_size":0,"total_input_tokens":1000}}' \
        | TMPDIR="$CASE_ROOT/tmp" "$BASH" "$REPO_ROOT/claude/scripts/context-bar.sh" --cursor \
        >"$OUTPUT" 2>&1 || rc=$?
    assert_eq "0" "$rc" "zero context_window_size must not crash with division by zero"
    assert_not_contains "division by 0" "$OUTPUT" "zero context_window_size must not emit arithmetic error"
    assert_contains "200k" "$OUTPUT" "zero context_window_size should fall back to 200k"
}

tests=(
    test_rex_linux_falls_back_to_preview_and_persists
    test_rex_rerun_changes_nothing
    test_rex_prefers_stable_once_it_exists
    test_rex_skips_unsupported_arch
    test_rex_rejects_wrong_signing_key
    test_rex_mac_without_app_is_a_manual_step
    test_rex_opt_out
    test_rex_is_not_in_minimal
    test_full_profile_includes_remote
    test_remote_profile_on_its_own
    test_rex_no_user_manager_is_a_failure
    test_rex_finds_user_manager_through_run_user
    test_rex_service_run_directly_is_set_up
    test_rex_own_dropin_is_rewritten_in_place_and_keeps_choices
    test_rex_probe_does_not_start_a_stopped_server
    test_rex_dry_run_with_remote_changes_nothing
    test_rex_tailscale_replaces_a_hand_written_dropin
    test_rex_tailscale_options
    test_font_counter_survives_set_e
    test_root_apt_does_not_use_sudo
    test_partial_apt_failure_returns_nonzero
    test_starship_missing_from_apt_uses_official_installer
    test_starship_installer_failure_is_reported
    test_missing_apt_eza_is_only_a_warning
    test_darwin_brew_install_failure_returns_nonzero
    test_tpm_installs_after_tmux_conf_is_linked
    test_ai_profile_installs_claude_and_cursor_config
    test_claude_profile_is_rejected
    test_full_profile_includes_ai
    test_cursor_merge_preserves_live_machine_state
    test_cursor_invalid_json_is_controlled
    test_cursor_jq_failure_is_controlled
    test_cursor_symlink_target_is_refused
    test_cursor_empty_and_non_object_json_are_rejected
    test_cursor_merge_is_idempotent
    test_tracked_cursor_config_has_no_permissions
    test_setup_dry_run_is_noninteractive_on_linux_and_darwin
    test_setup_from_another_cwd_links_this_clone
    test_missing_source_is_a_failure
    test_rerun_leaves_correct_links_alone
    test_setup_leaves_local_zsh_alone
    test_zshrc_sources_local_zsh
    test_zshrc_sources_local_zsh_after_prompt_and_plugins
    test_zshrc_rex_path_is_last
    test_foreign_symlink_is_backed_up
    test_managed_symlink_from_old_checkout_is_replaced
    test_destination_inside_the_clone_is_left_alone
    test_hard_link_to_source_is_replaced
    test_real_files_and_directories_are_backed_up_intact
    test_backups_in_the_same_second_are_all_kept
    test_file_saved_after_backup_is_kept
    test_file_during_broken_link_cleanup_is_kept
    test_setup_dry_run_leaves_home_identical
    test_gitconfig_local_survives_a_rerun
    test_gitconfig_local_copy_failure_is_reported
    test_user_hooks_moved_aside_are_named
    test_brew_outside_path_is_used_for_the_whole_run
    test_missing_jq_is_a_failure_for_ai
    test_font_failures_are_reported_but_not_fatal
    test_status_line_reset_times
    test_status_line_handles_zero_context_window
    test_present_packages_skip_apt
    test_old_nvim_is_flagged
    test_claude_hook_merge_is_idempotent
    test_claude_hook_merge_replaces_managed_entries
    test_retired_hook_is_removed_and_user_hooks_survive
    test_invalid_settings_json_does_not_abort
    test_ai_setup_installs_agent_skills
    test_ai_setup_creates_cursor_dir_before_agent_skills
    test_setup_configures_noninteractive_git_without_tty
    test_missing_agent_skills_is_only_a_warning
    test_devices_env_template_is_copied_once
    test_tpm_clone_failure_does_not_abort
    test_vim_catppuccin_is_cloned_once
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
