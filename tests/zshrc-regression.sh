#!/usr/bin/env bash
# Regression tests for zsh/zshrc offline Zinit fallback and startup error handling.
# Uses isolated temp HOME and controlled PATH directories; never modifies the real HOME.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ZSHRC_UNDER_TEST="${ZSHRC_UNDER_TEST:-$REPO_ROOT/zsh/zshrc}"

ZSH_BIN=$(command -v zsh 2>/dev/null || true)
if [ -z "$ZSH_BIN" ]; then
    printf '# skip tests/zshrc-regression.sh: zsh not installed\n' >&2
    exit 0
fi

WORK=$(mktemp -d "${TMPDIR:-/tmp}/dots-zshrc-test.XXXXXX")
trap 'rm -rf "$WORK"' EXIT

PASS=0
FAIL=0
CURRENT=""
CASE_ROOT=""
CASE_HOME=""
CASE_BIN=""
OUT_FILE=""
ERR_FILE=""
ZSH_STATUS=0

fail() {
    printf 'not ok - %s: %s\n' "$CURRENT" "$1" >&2
    FAIL=$((FAIL + 1))
}

assert_eq() {
    local expected="$1" actual="$2" msg="$3"
    if [ "$expected" != "$actual" ]; then
        fail "$msg (expected '$expected', got '$actual')"
    fi
}

assert_contains() {
    local needle="$1" file="$2" msg="$3"
    if ! grep -F -- "$needle" "$file" >/dev/null 2>&1; then
        fail "$msg (missing '$needle'; got: $(cat "$file"))"
    fi
}

assert_not_contains() {
    local needle="$1" file="$2" msg="$3"
    if grep -F -- "$needle" "$file" >/dev/null 2>&1; then
        fail "$msg (unexpected '$needle'; got: $(cat "$file"))"
    fi
}

new_case() {
    local name="$1" util target
    CASE_ROOT="$WORK/$name"
    CASE_HOME="$CASE_ROOT/home"
    CASE_BIN="$CASE_ROOT/bin"
    OUT_FILE="$CASE_ROOT/stdout.txt"
    ERR_FILE="$CASE_ROOT/stderr.txt"
    mkdir -p "$CASE_HOME/.config/zsh" "$CASE_BIN"
    : >"$CASE_HOME/.config/zsh/aliases"

    for util in dirname mkdir chmod cat ls rm mv touch grep; do
        target=$(command -v "$util" 2>/dev/null || true)
        if [ -n "$target" ]; then
            ln -sf "$target" "$CASE_BIN/$util"
        fi
    done
}

make_stub() {
    local name="$1" body="$2"
    cat >"$CASE_BIN/$name" <<EOF
#!/bin/sh
$body
EOF
    chmod +x "$CASE_BIN/$name"
}

make_working_zinit() {
    local zinit_dir="$1" log_file="$2"
    mkdir -p "$zinit_dir"
    cat >"$zinit_dir/zinit.zsh" <<EOF
zinit() {
    printf 'zinit %s\n' "\$*" >>"$log_file"
}
zicompinit() {
    printf 'zicompinit\n' >>"$log_file"
}
zicdreplay() {
    printf 'zicdreplay\n' >>"$log_file"
}
EOF
}

run_zshrc() {
    local probe="$1" extra_env="${2:-}"
    local cmd
    cmd="source \"$ZSHRC_UNDER_TEST\"
_rc=\$?
printf 'RC=%s\n' \"\$_rc\"
$probe"
    set +e
    if [ -n "$extra_env" ]; then
        env -i HOME="$CASE_HOME" PATH="$CASE_BIN" TERM="xterm-256color" "$extra_env" \
            "$ZSH_BIN" -f -c "$cmd" >"$OUT_FILE" 2>"$ERR_FILE"
    else
        env -i HOME="$CASE_HOME" PATH="$CASE_BIN" TERM="xterm-256color" \
            "$ZSH_BIN" -f -c "$cmd" >"$OUT_FILE" 2>"$ERR_FILE"
    fi
    ZSH_STATUS=$?
    set -e
}

run_test() {
    local fn="$1" before=$FAIL
    CURRENT="$fn"
    "$fn"
    if [ "$FAIL" -eq "$before" ]; then
        printf 'ok - %s\n' "$fn"
        PASS=$((PASS + 1))
    fi
}

test_offline_zinit_clone_failure_falls_back_cleanly() {
    new_case offline-clone-fail
    local git_log="$CASE_ROOT/git.log"
    make_stub git "printf 'GIT_TERMINAL_PROMPT=%s args=%s\n' \"\${GIT_TERMINAL_PROMPT:-}\" \"\$*\" >>\"$git_log\"; exit 1"

    run_zshrc '
printf "COMPDEF=%d\n" "$+functions[compdef]"
printf "MENU=%s\n" "$(zstyle -L ":completion:*" menu)"
printf "LEAK_HOME=%d\n" "$+_zinit_home"
printf "LEAK_LOADED=%d\n" "$+_dots_zinit_loaded"
printf "STARSHIP_CONFIG=%s\n" "${STARSHIP_CONFIG:-}"
'

    assert_eq "0" "$ZSH_STATUS" "zsh process should exit 0"
    assert_contains "RC=0" "$OUT_FILE" "sourcing zshrc should leave status 0"
    assert_contains "COMPDEF=1" "$OUT_FILE" "compinit fallback should define compdef"
    assert_contains "menu select" "$OUT_FILE" "completion menu should fall back to select"
    assert_contains "LEAK_HOME=0" "$OUT_FILE" "_zinit_home should be unset after sourcing"
    assert_contains "LEAK_LOADED=0" "$OUT_FILE" "_dots_zinit_loaded should be unset after sourcing"
    assert_contains "STARSHIP_CONFIG=$CASE_HOME/.config/starship.toml" "$OUT_FILE" \
        "rest of zshrc should finish running after Zinit failure"

    assert_contains "GIT_TERMINAL_PROMPT=0" "$git_log" "git clone should disable interactive credential prompts"
    assert_contains "The clone has failed." "$ERR_FILE" "failed clone should warn on stderr"
    assert_contains "Warning: Zinit unavailable; continuing without zsh plugins." "$ERR_FILE" \
        "offline fallback should print a single Zinit warning"
    assert_not_contains "command not found" "$ERR_FILE" "offline startup must not emit command not found errors"
    assert_not_contains "no such file or directory" "$ERR_FILE" "offline startup must not source missing zinit.zsh"
}

test_missing_git_falls_back_cleanly() {
    new_case missing-git

    run_zshrc '
printf "COMPDEF=%d\n" "$+functions[compdef]"
printf "MENU=%s\n" "$(zstyle -L ":completion:*" menu)"
'

    assert_eq "0" "$ZSH_STATUS" "zsh process should exit 0 without git"
    assert_contains "RC=0" "$OUT_FILE" "sourcing zshrc without git should leave status 0"
    assert_contains "COMPDEF=1" "$OUT_FILE" "compinit fallback should run when git is absent"
    assert_contains "menu select" "$OUT_FILE" "completion menu should fall back to select"
    assert_contains "Warning: git not found; skipping Zinit installation." "$ERR_FILE" \
        "missing git should print a clear warning"
    assert_contains "Warning: Zinit unavailable; continuing without zsh plugins." "$ERR_FILE" \
        "missing git should report Zinit unavailable"
    assert_not_contains "command not found" "$ERR_FILE" "missing git must not emit command not found errors"
    assert_not_contains "no such file or directory" "$ERR_FILE" "missing git must not source missing zinit.zsh"
}

test_corrupted_zinit_file_falls_back_cleanly() {
    new_case corrupted-zinit-exit1
    local zinit_dir="$CASE_HOME/.local/share/zinit/zinit.git"
    mkdir -p "$zinit_dir"
    printf 'return 1\n' >"$zinit_dir/zinit.zsh"

    run_zshrc '
printf "COMPDEF=%d\n" "$+functions[compdef]"
printf "MENU=%s\n" "$(zstyle -L ":completion:*" menu)"
'

    assert_eq "0" "$ZSH_STATUS" "zsh should survive zinit.zsh returning 1"
    assert_contains "RC=0" "$OUT_FILE" "sourcing zshrc should leave status 0"
    assert_contains "COMPDEF=1" "$OUT_FILE" "compinit fallback should run on failed zinit.zsh"
    assert_contains "menu select" "$OUT_FILE" "completion menu should fall back to select"
    assert_contains "Warning: Failed to load Zinit from " "$ERR_FILE" "corrupted zinit.zsh should warn"
    assert_not_contains "command not found" "$ERR_FILE" "corrupted zinit.zsh must not run zinit commands"

    new_case corrupted-zinit-empty
    zinit_dir="$CASE_HOME/.local/share/zinit/zinit.git"
    mkdir -p "$zinit_dir"
    : >"$zinit_dir/zinit.zsh"

    run_zshrc '
printf "COMPDEF=%d\n" "$+functions[compdef]"
'

    assert_eq "0" "$ZSH_STATUS" "zsh should survive an empty zinit.zsh"
    assert_contains "COMPDEF=1" "$OUT_FILE" "compinit fallback should run when zinit function is missing"
    assert_contains "Warning: Failed to load Zinit from " "$ERR_FILE" \
        "empty zinit.zsh that does not define zinit should warn"
    assert_not_contains "command not found" "$ERR_FILE" "empty zinit.zsh must not call zinit"
}

test_offline_with_fzf_keeps_fzf_and_menu_select() {
    new_case offline-with-fzf
    make_stub git 'exit 1'
    make_stub fzf 'printf "export _TEST_FZF_OK=1\n"'

    run_zshrc '
printf "FZF_OK=%s\n" "${_TEST_FZF_OK:-0}"
printf "FZF_OPTS=%s\n" "${FZF_DEFAULT_OPTS:-}"
printf "MENU=%s\n" "$(zstyle -L ":completion:*" menu)"
'

    assert_eq "0" "$ZSH_STATUS" "zsh should exit 0 when fzf exists and Zinit is offline"
    assert_contains "FZF_OK=1" "$OUT_FILE" "fzf should still initialize when Zinit is offline"
    assert_contains "bg:#1e1e2e" "$OUT_FILE" "FZF_DEFAULT_OPTS should keep Catppuccin Mocha colors"
    assert_contains "menu select" "$OUT_FILE" "without fzf-tab, completion menu must use select instead of no"
    assert_not_contains "menu no" "$OUT_FILE" "without fzf-tab, completion menu must not be disabled"
    assert_not_contains "command not found" "$ERR_FILE" "fzf block must not invoke missing zinit"
}

test_working_zinit_loads_plugins_and_uses_zicompinit() {
    new_case working-zinit
    local zinit_dir="$CASE_ROOT/custom-zinit"
    local zinit_log="$CASE_ROOT/zinit.log"
    make_working_zinit "$zinit_dir" "$zinit_log"
    make_stub fzf 'printf "export _TEST_FZF_OK=1\n"'
    make_stub zoxide 'printf "__zoxide_z() { :; }\n"'

    run_zshrc '
printf "MENU=%s\n" "$(zstyle -L ":completion:*" menu)"
printf "ZOXIDE_STYLE=%s\n" "$(zstyle -L ":fzf-tab:complete:__zoxide_z:*")"
printf "LEAK_HOME=%d\n" "$+_zinit_home"
printf "LEAK_LOADED=%d\n" "$+_dots_zinit_loaded"
' "ZINIT_HOME=$zinit_dir"

    assert_eq "0" "$ZSH_STATUS" "zsh should exit 0 with working Zinit"
    assert_eq "" "$(cat "$ERR_FILE")" "working Zinit startup should emit no warnings"
    assert_contains "zicompinit" "$zinit_log" "working Zinit should call zicompinit"
    assert_contains "zicdreplay" "$zinit_log" "working Zinit should call zicdreplay"
    assert_contains "zinit light Aloxaf/fzf-tab" "$zinit_log" "working Zinit should load fzf-tab"
    assert_contains "zinit light zdharma-continuum/fast-syntax-highlighting" "$zinit_log" \
        "working Zinit should load fast-syntax-highlighting"
    assert_contains "zinit snippet OMZP::sudo" "$zinit_log" "working Zinit should load sudo snippet"
    assert_contains "zinit snippet OMZP::command-not-found" "$zinit_log" \
        "working Zinit should load command-not-found snippet"
    assert_contains "menu no" "$OUT_FILE" "with fzf and Zinit, completion menu should be handed to fzf-tab"
    assert_contains "fzf-preview" "$OUT_FILE" "with Zinit, zoxide fzf-tab preview style should be configured"
    assert_contains "LEAK_HOME=0" "$OUT_FILE" "_zinit_home should be unset"
    assert_contains "LEAK_LOADED=0" "$OUT_FILE" "_dots_zinit_loaded should be unset"
}

test_init_command_failures_warn_even_with_empty_stdout() {
    new_case init-cmd-fail
    local zinit_dir="$CASE_HOME/.local/share/zinit/zinit.git"
    local zinit_log="$CASE_ROOT/zinit.log"
    make_working_zinit "$zinit_dir" "$zinit_log"
    make_stub fzf 'printf "export _SHOULD_NOT_RUN=1\n"; exit 1'
    make_stub zoxide 'exit 1'
    make_stub pyenv 'exit 1'
    make_stub starship 'exit 1'

    run_zshrc '
printf "FZF_PARTIAL=%s\n" "${_SHOULD_NOT_RUN:-unset}"
printf "ZOXIDE_STYLE=%s\n" "$(zstyle -L ":fzf-tab:complete:__zoxide_z:*")"
'

    assert_eq "0" "$ZSH_STATUS" "failing tool init commands must not abort zsh startup"
    assert_contains "RC=0" "$OUT_FILE" "zshrc should still finish with status 0"
    assert_contains "FZF_PARTIAL=unset" "$OUT_FILE" "failed fzf --zsh output must not be evaluated"
    assert_contains "ZOXIDE_STYLE=" "$OUT_FILE" "failed zoxide init must not register zoxide fzf-tab preview"
    assert_not_contains "fzf-preview" "$OUT_FILE" "failed zoxide init must skip preview style"
    assert_contains "Warning: Failed to initialize zoxide" "$ERR_FILE" \
        "zoxide init exiting 1 with empty stdout must print warning"
    assert_contains "Warning: Failed to initialize pyenv" "$ERR_FILE" \
        "pyenv init exiting 1 with empty stdout must print warning"
    assert_contains "Warning: Failed to initialize Starship prompt" "$ERR_FILE" \
        "starship init exiting 1 with empty stdout must print warning"
}

test_init_eval_failures_warn() {
    new_case init-eval-fail
    local zinit_dir="$CASE_HOME/.local/share/zinit/zinit.git"
    local zinit_log="$CASE_ROOT/zinit.log"
    make_working_zinit "$zinit_dir" "$zinit_log"
    make_stub fzf 'printf "false\n"'
    make_stub zoxide 'printf "false\n"'
    make_stub pyenv 'printf "false\n"'
    make_stub starship 'printf "false\n"'

    run_zshrc ':'

    assert_eq "0" "$ZSH_STATUS" "eval failures must not abort zsh startup"
    assert_contains "Warning: Failed to initialize fzf" "$ERR_FILE" "fzf eval failure must warn"
    assert_contains "Warning: Failed to initialize zoxide" "$ERR_FILE" "zoxide eval failure must warn"
    assert_contains "Warning: Failed to initialize pyenv" "$ERR_FILE" "pyenv eval failure must warn"
    assert_contains "Warning: Failed to initialize Starship prompt" "$ERR_FILE" "starship eval failure must warn"
}

test_working_init_commands_succeed_silently() {
    new_case init-cmd-ok
    local zinit_dir="$CASE_HOME/.local/share/zinit/zinit.git"
    local zinit_log="$CASE_ROOT/zinit.log"
    make_working_zinit "$zinit_dir" "$zinit_log"
    make_stub fzf 'printf "export _TEST_FZF_OK=1\n"'
    make_stub zoxide 'printf "__zoxide_z() { :; }\n"'
    make_stub pyenv 'printf "export _TEST_PYENV_OK=1\n"'
    make_stub starship 'printf "starship_zle-keymap-select() { :; }\n"'

    run_zshrc '
printf "FZF=%s\n" "${_TEST_FZF_OK:-0}"
printf "ZOXIDE=%d\n" "$+functions[__zoxide_z]"
printf "PYENV=%s\n" "${_TEST_PYENV_OK:-0}"
printf "STARSHIP=%d\n" "$+functions[starship_zle-keymap-select]"
printf "LEAKS=%d%d%d%d\n" "$+_fzf_init" "$+_zoxide_init" "$+_pyenv_init" "$+_starship_init"
'

    assert_eq "0" "$ZSH_STATUS" "healthy tool init should exit 0"
    assert_eq "" "$(cat "$ERR_FILE")" "healthy tool init should emit no warnings"
    assert_contains "FZF=1" "$OUT_FILE" "fzf init should run"
    assert_contains "ZOXIDE=1" "$OUT_FILE" "zoxide init should run"
    assert_contains "PYENV=1" "$OUT_FILE" "pyenv init should run"
    assert_contains "STARSHIP=1" "$OUT_FILE" "starship init should run"
    assert_contains "LEAKS=0000" "$OUT_FILE" "temporary init variables should all be unset"
}

run_test test_offline_zinit_clone_failure_falls_back_cleanly
run_test test_missing_git_falls_back_cleanly
run_test test_corrupted_zinit_file_falls_back_cleanly
run_test test_offline_with_fzf_keeps_fzf_and_menu_select
run_test test_working_zinit_loads_plugins_and_uses_zicompinit
run_test test_init_command_failures_warn_even_with_empty_stdout
run_test test_init_eval_failures_warn
run_test test_working_init_commands_succeed_silently

printf '1..%d (%d passed, %d failed)\n' "$((PASS + FAIL))" "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
