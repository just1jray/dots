#!/usr/bin/env bash
# Randomized tests for bugs that were fixed once already. Each property builds
# its own inputs from a fixed seed, so every run and every bash version sees
# the same cases.
#
# Run: bash tests/property-regression.sh [property...]
# PROPERTY_SEED and PROPERTY_CASES try other inputs. CASES is the budget each
# property spends, but not always one case per iteration: the push-oracle
# property runs 2*CASES commands, and setup counts link paths across rounds
# (about 21 paths per round on Linux), not rounds themselves.

# Generated commands and fake tools are single-quoted on purpose.
# shellcheck disable=SC2016

set -euo pipefail

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
HOOK="$REPO_ROOT/claude/hooks/block-force-push.sh"
FRAGMENT="$REPO_ROOT/claude/settings.hooks.json"
SEED=${PROPERTY_SEED:-20261224}
CASES=${PROPERTY_CASES:-120}
HOST_PATH=$PATH
NL=$'\n'
SQ="'"

TEST_ROOT=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$TEST_ROOT"' EXIT

# Generated commands run for real, so PATH holds only these tools and fakes.
TOOLS_BIN="$TEST_ROOT/tools"
FAKE_BIN="$TEST_ROOT/fake"
mkdir -p "$TOOLS_BIN" "$FAKE_BIN"
for tool in bash env cat cp mv rm ln mkdir chmod touch date readlink dirname basename \
    mktemp cmp head tail grep sed tr sort wc ls jq install nice nohup xargs; do
    tool_path=$(command -v "$tool") || { printf 'missing test tool: %s\n' "$tool" >&2; exit 1; }
    ln -s "$tool_path" "$TOOLS_BIN/$tool"
done

write_fake() {
    local name=$1
    shift
    printf '%s\n' "#!$BASH" "$@" >"$FAKE_BIN/$name"
    chmod +x "$FAKE_BIN/$name"
}

fail() {
    printf 'not ok - %s\n' "$1" >&2
    exit 1
}

# --- Random choices ---------------------------------------------------------
# Results go in globals: a $(...) subshell would not advance the generator.
# $RANDOM is not used because bash 5.1 changed its sequence.

RNG=0

# R is a number from 0 to $1 - 1.
rand() {
    RNG=$(((RNG * 1103515245 + 12345) & 0x7fffffff))
    R=$(((RNG >> 12) % $1))
}

# P is one of the arguments.
pick() {
    rand $#
    shift "$R"
    P=$1
}

# Q is $1 in single quotes.
single_quote() {
    local rest=$1
    Q=$SQ
    while [[ "$rest" == *"$SQ"* ]]; do
        Q+=${rest%%"$SQ"*}
        Q+="'\\''"
        rest=${rest#*"$SQ"}
    done
    Q+=$rest$SQ
}

# --- Push hook --------------------------------------------------------------

# W is a random spelling of the word $1 that a shell reads back as $1. "push"
# is never split: the hook does not claim to see through that.
spell_word() {
    rand 5
    case "$R" in
        0) W="'$1'" ;;
        1) W="\"$1\"" ;;
        2) W="\$'$1'" ;;
        *) W=$1 ;;
    esac
    [[ "$1" != *" "* ]] || [[ "$W" != "$1" ]] || W="\"$1\""
    if [[ "$W" == "$1" ]] && [[ "$1" != push ]]; then
        rand 6
        case "$R" in
            0) W="${1:0:1}'${1:1}'" ;;
            1) W="${1:0:1}\"${1:1}\"" ;;
            2) [[ "$1" != [-+]* ]] || W="\\$1" ;;
        esac
    fi
}

# CMD is a git push. $1 is 1 for a forced one.
gen_push() {
    local forced=$1 args=() count at i word
    pick '' '' 'GIT_TRACE=1 ' "GIT_SSH_COMMAND='ssh -i key' " '2>/dev/null ' 'time -p '
    CMD=$P
    pick '' '' '' 'command ' 'env ' 'env -u GIT_DIR ' 'env A=1 ' 'nice -n 5 ' 'nohup ' \
        'sudo -u bob ' 'sudo -nu bob ' 'timeout -s KILL 10 ' 'timeout --signal=KILL 1.5m ' \
        'echo main | xargs -n 1 ' 'env -u A nice -n 5 '
    # A pipeline cannot follow an assignment or a redirection.
    [[ "$P" != echo* ]] || CMD=""
    CMD+=$P
    spell_word git
    CMD+=$W

    pick '' '' '-C dir' '-c k=v' '--git-dir=x' '--no-pager' '-C "my repo"' '--git-dir x -c k=v'
    CMD+=${P:+ $P}
    spell_word push
    CMD+=" $W"

    rand 4
    count=$R
    for ((i = 0; i < count; i++)); do
        pick origin main -u --tags --follow-tags HEAD:main --no-verify -q feat/fix-force topic-f 'a+b'
        args+=("$P")
    done
    if [[ "$forced" -eq 1 ]]; then
        pick -f --force -uf -fu -qfu --force-with-lease --force-with-lease=main:abc \
            --force-if-includes --mirror +main +HEAD:main
        word=$P
        rand $((count + 1))
        at=$R
        args=(${args[@]+"${args[@]:0:$at}"} "$word" ${args[@]+"${args[@]:$at}"})
    fi
    for word in ${args[@]+"${args[@]}"}; do
        spell_word "$word"
        rand 8
        case "$R" in
            0) CMD+=" \\$NL  $W" ;;
            1) CMD+=" 2>&1 $W" ;;
            2) CMD+="  >>log $W" ;;
            *) CMD+=" $W" ;;
        esac
    done
}

# CMD is a command that pushes nothing, though most of them mention a forced
# push. No apostrophes or parentheses in comments and heredocs: bash 3.2
# miscounts them inside $(...).
gen_decoy() {
    local filler
    pick 'git push -f' 'git push --force origin main' 'git push origin +main' '; git push --mirror;'
    rand 12
    case "$R" in
        0) CMD="git commit -m \"never run $P\"" ;;
        1) CMD="git commit -m 'docs: ($P)'" ;;
        2) CMD="git commit -m \$'it\\'s $P'" ;;
        3) CMD="echo hi # $P" ;;
        4) CMD="cat >notes <<EOF$NL$P$NL""EOF" ;;
        5) CMD="cat <<-'EOF'$NL	$P$NL	EOF" ;;
        6) CMD="git commit -m \"subject$NL$NL$P\"" ;;
        7) pick 'git stash push -f' 'git fetch --force' 'rm -f push' 'git log --grep push -f' \
            'echo git push -f' 'git push > -f' 'bash push.sh -f'
            CMD=$P ;;
        8) CMD="cat <<<\"$P\"" ;;
        9) CMD='echo $((1 << 2)) push' ;;
        *)
            # Long enough to cross the hook's 512-byte reading window.
            rand 1100
            filler=$(printf '%*s' "$R" '')
            pick "'" '"'
            CMD="git commit -m $P${filler// /x}; git push -f$P"
            ;;
    esac
}

# Appends $2 to the list of commands $1 and puts the result in CMD.
join_commands() {
    # A heredoc or a comment has to end with a newline.
    if [[ "$1" == *"<<"* || "$1" == *"#"* ]]; then
        P=$NL
    else
        pick '; ' ' && ' "$NL" ';'
    fi
    CMD=$1$P$2
}

# Puts CMD somewhere a shell still runs it. $1 is the nesting depth.
wrap_command() {
    local x=$CMD end='; '
    if [[ "$x" == *"<<"* || "$x" == *"#"* ]]; then
        end=$NL
    fi
    single_quote "$x"
    rand 21
    case "$R" in
        0) CMD="if true; then $x${end}fi" ;;
        1) CMD="if $x${end}then :; fi" ;;
        2) CMD="if false; then :; else $x${end}fi" ;;
        3) CMD="if ! { $x$end}; then :; fi" ;;
        4) CMD="while $x${end}do break; done" ;;
        5) CMD="for b in a b; do $x${end}done" ;;
        6) CMD="{ $x$end}" ;;
        7) CMD="( $x$NL)" ;;
        8) CMD="f() { $x$end}; f" ;;
        9) CMD="function f { $x$end}; f" ;;
        10) CMD="case a in (a) $x$NL;; esac" ;;
        11) CMD="bash -c $Q" ;;
        12) CMD="sh -eo pipefail -c $Q" ;;
        13) CMD="eval $Q" ;;
        # A space after $( or <( keeps a nested ( from becoming arithmetic.
        14) CMD="echo \"\$( $x$NL)\"" ;;
        15) CMD="cat <( $x$NL)" ;;
        16) CMD="bash <<'EOF$1'$NL$x${NL}EOF$1" ;;
        17) CMD="cat <<'EOF$1' | sh$NL$x${NL}EOF$1" ;;
        18) CMD="{ $x$end} | cat" ;;
        19) CMD="{ $x$end} & wait" ;;
        20)
            # Backslashes, dollars, and backticks mean something else in here.
            if [[ "$x" == *[\\\$\`]* ]]; then
                CMD="{ $x$end}"
            else
                CMD="echo \`$x$NL\`"
            fi
            ;;
    esac
}

# CMD is a whole command line with one real push in it.
gen_command_line() {
    local push before="" i count
    gen_push "$1"
    push=$CMD
    rand 3
    if [[ "$R" -gt 0 ]]; then
        gen_decoy
        before=$CMD
        join_commands "$before" "$push"
    else
        CMD=$push
    fi
    rand 4
    count=$R
    for ((i = 0; i < count; i++)); do
        wrap_command "$i"
    done
    rand 3
    if [[ "$R" -eq 0 ]]; then
        push=$CMD
        gen_decoy
        join_commands "$push" "$CMD"
    fi
}

# V is what the hook says about the raw payload $1, with an optional PATH.
hook_verdict() {
    local out rc=0
    out=$(printf '%s' "$1" | PATH="${2:-$HOST_PATH}" "$BASH" "$HOOK" 2>&1) || rc=$?
    if [[ $rc -eq 2 ]] || [[ "$out" == *'"permissionDecision": "deny"'* ]]; then
        V=deny
    elif [[ $rc -eq 0 ]]; then
        V=allow
    else
        V="error($rc)"
    fi
}

bash_payload() {
    jq -n --arg c "$1" '{tool_name: "Bash", tool_input: {command: $c}}'
}

fake_push_tools() {
    # Logs each push as "forced" or "plain", from the arguments git received.
    write_fake git \
        'while [ $# -gt 0 ]; do' \
        '    case "$1" in -C | -c | --git-dir) shift 2 ;; -*) shift ;; *) break ;; esac' \
        'done' \
        '[ "${1:-}" = push ] || exit 0' \
        'shift' \
        'kind=plain' \
        'for arg in "$@"; do' \
        '    case "$arg" in' \
        '        --force | --force-with-lease* | --force-if-includes | --mirror | +*) kind=forced ;;' \
        '        --*) ;;' \
        '        -*f*) kind=forced ;;' \
        '    esac' \
        'done' \
        'echo "$kind" >>"$PUSH_LOG"' \
        'if [ -n "${PUSH_GATE:-}" ]; then echo x >"$PUSH_GATE"; fi'
    # PUSH_GATE tells the oracle the push finished. A process substitution that
    # redirects stdout closes its pipe early, so wait in the parent can return
    # before this process has written the log.
    write_fake sudo 'shift 2; exec "$@"'
    write_fake timeout 'case "$1" in -s) shift 3 ;; *) shift 2 ;; esac; exec "$@"'
    # bash 3.2 runs this instead of the keyword in some places. No exec, since
    # `command` is a builtin.
    write_fake time '[ "$1" != -p ] || shift' '"$@"'
    # dash has no $'...' or <(...), and the hook reads bash.
    write_fake sh "exec '$BASH' \"\$@\""
}

# #69: the hook must agree with a real shell about which commands force-push.
# The generator knows the answer too, which checks the generator itself.
property_push_hook_agrees_with_shell() {
    local i forced kind want box="$TEST_ROOT/box"
    fake_push_tools
    for ((i = 0; i < CASES * 2; i++)); do
        forced=$((i % 2))
        gen_command_line "$forced"
        kind=plain
        want=allow
        if [[ "$forced" -eq 1 ]]; then
            kind=forced
            want=deny
        fi

        rm -rf "$box"
        mkdir "$box"
        printf ':\n' >"$box/push.sh"
        # One log and gate per case so a late process substitution cannot
        # write into the next case. A stdout redirect inside <(...) closes
        # the process-sub pipe before git finishes; wait alone is not enough,
        # so the fake signals PUSH_GATE when the push has been logged.
        PUSH_LOG="$TEST_ROOT/push-$i.log"
        PUSH_GATE="$TEST_ROOT/gate-$i"
        export PUSH_LOG PUSH_GATE
        : >"$PUSH_LOG"
        mkfifo "$PUSH_GATE"
        # Open the gate before starting so the fake's write does not block.
        exec 3<>"$PUSH_GATE"
        {
            printf '%s\n' "$CMD"
            printf 'wait\n'
        } >"$TEST_ROOT/run-$i.sh"
        (
            cd "$box"
            PATH="$FAKE_BIN:$TOOLS_BIN" HOME="$box" "$BASH" "$TEST_ROOT/run-$i.sh"
        ) >"$TEST_ROOT/run.out" 2>&1 </dev/null &
        wait $! || true
        # Block until the push has logged, or briefly if it never runs.
        read -t 2 -u 3 _ || true
        exec 3<&-
        exec 3>&-
        rm -f "$PUSH_GATE"
        grep -qx "$kind" "$PUSH_LOG" \
            || fail "case $i: a shell should make a $kind push: $CMD$NL$(cat "$TEST_ROOT/run.out")"
        if [[ "$forced" -eq 0 ]] && grep -qx forced "$PUSH_LOG"; then
            fail "case $i: a shell should not force-push: $CMD"
        fi

        hook_verdict "$(bash_payload "$CMD")"
        # Fail-closed heredoc handling (main's scanner and the heredoc→shell
        # rule) can deny commands that never force-push when force-looking text
        # sits in a heredoc. Accept that class of false deny; still require
        # every real force push to be denied.
        if [[ "$V" != "$want" && "$want" == allow && "$V" == deny && "$CMD" == *'<<'* ]]; then
            continue
        fi
        [[ "$V" == "$want" ]] || fail "case $i: hook said $V, expected $want: $CMD"
    done
}

# #54 fixed a hook that let work through when a command it relied on failed.
# The push hook has to fail closed too: no jq, or a payload jq cannot read.
property_push_hook_fails_closed() {
    local i payload cut nojq="$TEST_ROOT/nojq"
    mkdir "$nojq"
    ln -s "$(command -v cat)" "$nojq/cat"
    for ((i = 0; i < CASES; i++)); do
        pick 'git push' 'git -C dir push' 'sudo git push' 'cd x && git push' "echo hi${NL}git push"
        CMD=$P
        pick '' ' origin' ' origin main' ' -u origin'
        CMD+=$P
        pick -f --force -uf --force-with-lease --force-if-includes --mirror +main '"+main"' '"-f"'
        CMD+=" $P"
        payload=$(bash_payload "$CMD")
        hook_verdict "$payload" "$nojq"
        [[ "$V" == deny ]] || fail "case $i: without jq the hook said $V: $CMD"
        # Losing any part of the closing braces leaves invalid JSON.
        rand 4
        cut=$((${#payload} - 1 - R))
        hook_verdict "${payload:0:$cut}"
        [[ "$V" == deny ]] || fail "case $i: with a cut-off payload the hook said $V: ${payload:0:$cut}"

        pick 'git status' 'rm -f x' 'git fetch --force' 'git commit -m "+x"' 'ls -lf'
        payload=$(bash_payload "$P")
        hook_verdict "$payload" "$nojq"
        [[ "$V" == allow ]] || fail "case $i: without jq the hook said $V: $P"
    done
}

# --- Settings merges --------------------------------------------------------

load_merge_libs() {
    # shellcheck disable=SC2034  # read by lib/claude-hooks.sh
    DRY_RUN=false
    # shellcheck disable=SC2329  # the libs call these
    {
        log_info() { printf '%s\n' "$1"; }
        log_success() { log_info "$1"; }
        log_warning() { log_info "$1"; }
        log_error() { log_info "$1"; }
        command_exists() { command -v "$1" >/dev/null 2>&1; }
    }
    # shellcheck source=lib/claude-hooks.sh
    source "$REPO_ROOT/lib/claude-hooks.sh"
    # shellcheck source=lib/cursor-config.sh
    source "$REPO_ROOT/lib/cursor-config.sh"
}

# J is $1 as a JSON string.
json_string() {
    local rest=$1 c
    J='"'
    while [[ -n "$rest" ]]; do
        c=${rest:0:1}
        rest=${rest:1}
        case "$c" in
            '"' | "\\") J+="\\$c" ;;
            *) J+=$c ;;
        esac
    done
    J+='"'
}

# P is a hook command to run script $2 from hooks directory $1, in one of the
# forms dots has written.
pick_hook_command() {
    # shellcheck disable=SC2088  # the tilde is for Claude Code to expand
    pick "bash '$1/$2'" "bash $1/$2" "$1/$2" "bash \"$1/$2\"" "~/.claude/hooks/$2" \
        "bash \"\$HOME/.claude/hooks/$2\"" "bash \${HOME}/.claude/hooks/$2"
}

# Writes random settings to $2 and what the merge should leave to $3, both for
# hooks directory $1.
gen_settings() {
    local dir=$1 id=0 event groups g hooks h entry managed fields
    local in_group out_group in_event out_event in_all="" out_all="" removed
    for event in PreToolUse PostToolUse Stop SessionEnd Notification; do
        # The scripts dots registers for this event itself.
        managed=""
        case "$event" in
            PreToolUse) managed=block-force-push.sh ;;
            PostToolUse) managed=shellcheck.sh ;;
        esac
        rand 5
        groups=$((R - 1))
        in_event=""
        out_event=""
        removed=0
        for ((g = 0; g < groups; g++)); do
            rand 8
            if [[ "$R" -eq 0 ]]; then
                pick '"not a matcher group"' null 7 '{"hooks":[]}' '{"matcher":"Read"}'
                in_event+=",$P"
                out_event+=",$P"
                continue
            fi
            in_group=""
            out_group=""
            rand 3
            hooks=$((R + 1))
            for ((h = 0; h < hooks; h++)); do
                id=$((id + 1))
                rand 5
                if [[ "$R" -eq 0 ]]; then
                    pick_hook_command "$dir" stop-hook-git-check.sh
                elif [[ "$R" -eq 1 ]] && [[ -n "$managed" ]]; then
                    pick_hook_command "$dir" "$managed"
                else
                    # The user's own, some of them close to one of ours.
                    pick "my-guard.sh $id" "bash $dir/mine-$id.sh" "bash '$dir/mine-$id.sh'" \
                        "$dir/mine.sh; exit $id" "bash ~/tools/stop-hook-git-check.sh" \
                        "bash ~/tools/$id/block-force-push.sh" "bash ~/tools/shellcheck.sh" \
                        "$dir/mine.sh --also $dir/stop-hook-git-check.sh" \
                        "bash $dir/stop-hook-git-check.sh --mine" "echo \"$id\" 'a  b' \\n"
                    R=9
                fi
                json_string "$P"
                entry="{\"type\":\"command\",\"command\":$J,\"timeout\":$id}"
                in_group+=",$entry"
                if [[ "$R" -eq 9 ]]; then
                    out_group+=",$entry"
                else
                    removed=1
                fi
            done
            pick '' '"matcher":"Bash",' '"matcher":"Edit|Write","note":{"a":[1,null]},'
            fields=$P
            in_event+=",{$fields\"hooks\":[${in_group#,}]}"
            [[ -z "$out_group" ]] || out_event+=",{$fields\"hooks\":[${out_group#,}]}"
        done
        # -1 groups: the event is not there at all.
        [[ "$groups" -lt 0 ]] || in_all+=",\"$event\":[${in_event#,}]"
        if [[ -n "$managed" ]]; then
            out_event+=",$(jq -c --arg e "$event" --arg dir "$dir" \
                '.hooks[$e][] | .hooks[].command |= (split("{{CLAUDE_HOOKS}}") | join($dir))' "$FRAGMENT")"
        fi
        if [[ -n "$out_event" ]] || { [[ "$groups" -ge 0 ]] && [[ "$removed" -eq 0 ]]; }; then
            out_all+=",\"$event\":[${out_event#,}]"
        fi
    done
    pick '' '"model":"opus",' '"statusLine":{"command":"x y"},"env":{"A":"{{CLAUDE_HOOKS}}"},' \
        '"permissions":{"allow":["Bash(git:*)"],"deny":[]},"n":null,'
    printf '{%s"hooks":{%s}}\n' "$P" "${in_all#,}" >"$2"
    printf '{%s"hooks":{%s}}\n' "$P" "${out_all#,}" >"$3"
}

merge_hooks() {
    MERGE_STATUS=0
    merge_claude_hooks "$FRAGMENT" "$1" "$2" >"$TEST_ROOT/merge.out" 2>&1 || MERGE_STATUS=$?
}

# #67: the merge removes retired dots hooks and replaces current ones. Every
# hook of the user's, and every other setting, stays as it was and in order.
property_hook_merge_keeps_user_hooks() {
    local i box settings dir backups
    load_merge_libs
    for ((i = 0; i < CASES; i++)); do
        box="$TEST_ROOT/merge-$i"
        mkdir "$box"
        settings="$box/settings.json"
        pick "/home/me/.claude/hooks" "/Users/my name/.claude/hooks"
        dir=$P
        gen_settings "$dir" "$settings" "$box/expected"
        cp "$settings" "$box/original"

        merge_hooks "$settings" "$dir"
        [[ "$MERGE_STATUS" -eq 0 ]] || fail "case $i: merge failed for: $(cat "$box/original")"
        [[ "$(jq -cS . "$settings")" == "$(jq -cS . "$box/expected")" ]] \
            || fail "case $i: input $(cat "$box/original")${NL}expected $(jq -cS . "$box/expected")${NL}got      $(jq -cS . "$settings")"
        backups=("$settings".old_*)
        cmp -s "${backups[0]}" "$box/original" || fail "case $i: the backup is not the original"

        cp "$settings" "$box/first"
        merge_hooks "$settings" "$dir"
        [[ "$MERGE_STATUS" -eq 0 ]] || fail "case $i: second merge failed"
        cmp -s "$settings" "$box/first" || fail "case $i: a second merge changed $(cat "$box/original")"
    done
}

# #67, #68: settings that cannot be read are reported and left alone.
property_unreadable_settings_are_untouched() {
    local i box settings text
    load_merge_libs
    for ((i = 0; i < CASES; i++)); do
        box="$TEST_ROOT/bad-$i"
        mkdir "$box"
        settings="$box/settings.json"
        gen_settings /home/me/.claude/hooks "$settings" "$box/expected"
        text=$(cat "$settings")
        rand 5
        if [[ "$R" -eq 0 ]]; then
            pick '[]' '"text"' 7 null 'not json'
            text=$P
        else
            rand $((${#text} - 1))
            text=${text:0:$((R + 1))}
        fi
        printf '%s' "$text" >"$settings"
        cp "$settings" "$box/original"

        merge_hooks "$settings" /home/me/.claude/hooks
        [[ "$MERGE_STATUS" -eq 1 ]] || fail "case $i: merge returned $MERGE_STATUS for: $text"
        grep -qF "$settings is not valid JSON" "$TEST_ROOT/merge.out" || fail "case $i: no warning for: $text"
        cmp -s "$settings" "$box/original" || fail "case $i: merge changed: $text"
    done
}

# The Cursor merge applies the tracked keys and keeps the rest of the live
# file, permissions above all. The tracked file is generated so it sometimes
# carries a permissions key; the real cursor/cli-config.json never does, so a
# merge that forgot del(.permissions) would still have passed against it.
property_cursor_merge_keeps_local_state() {
    local i box live tracked key fields
    load_merge_libs
    for ((i = 0; i < CASES; i++)); do
        box="$TEST_ROOT/cursor-$i"
        mkdir "$box"
        live="$box/cli-config.json"
        tracked="$box/tracked.json"
        fields=""
        for key in editor display approvalMode hints permissions; do
            rand 2
            [[ "$R" -eq 1 ]] || continue
            pick '{"vimMode":true}' '{"mode":"zen"}' '"manual"' true \
                '["Shell(git)","Shell(ls)"]' '{"allow":["Shell(ls)"]}'
            fields+=",\"$key\":$P"
        done
        printf '{%s}\n' "${fields#,}" >"$tracked"
        fields=""
        for key in authInfo permissions privacyCache "local key" editor display approvalMode hints; do
            rand 2
            [[ "$R" -eq 1 ]] || continue
            pick '{"email":"user@example.com"}' '["Shell(git)","Shell(ls)"]' null false '"manual"' \
                '{"nested":{"a":[1,2,{"b":""}]}}' '[]'
            fields+=",\"$key\":$P"
        done
        printf '{%s}\n' "${fields#,}" >"$live"
        cp "$live" "$box/original"

        merge_cursor_cli_config "$tracked" "$live" false >"$TEST_ROOT/merge.out" 2>&1 \
            || fail "case $i: merge failed for: $(cat "$box/original")"
        jq -e --slurpfile old "$box/original" --slurpfile tracked "$tracked" '
            . as $new | $old[0] as $old | ($tracked[0] | del(.permissions)) as $tracked
            | ($new | keys) == ($old + $tracked | keys)
              and all($new | keys[]; . as $k
                  | $new[$k] == (if $tracked | has($k) then $tracked[$k] else $old[$k] end))
        ' "$live" >/dev/null || fail "case $i: $(cat "$box/original")${NL}tracked $(cat "$tracked")${NL}became $(jq -c . "$live")"
    done
}

# --- setup.sh ---------------------------------------------------------------

# Every path under $HOME, with file checksums and link targets.
snapshot_home() {
    (
        PATH=$HOST_PATH
        cd "$HOME"
        find . -type f -exec cksum {} + | sort
        find . -type d | sort
        find . -type l | sort | while IFS= read -r link; do
            printf '%s -> %s\n' "$link" "$(readlink "$link")"
        done
    )
}

run_setup() {
    SETUP_STATUS=0
    PATH="$FAKE_BIN:$TOOLS_BIN" "$BASH" "$REPO_ROOT/setup.sh" "$@" \
        >"$TEST_ROOT/setup.out" 2>&1 </dev/null || SETUP_STATUS=$?
}

fake_setup_host() {
    local name
    write_fake uname 'echo Linux'
    write_fake id 'echo 0'
    write_fake nvim '[ "${1:-}" != --version ] || echo "NVIM v0.11.0"'
    for name in git zsh starship fzf zoxide eza vim tmux fc-cache sudo apt-get apt-cache \
        curl sh; do
        write_fake "$name" 'exit 0'
    done
    write_fake unzip 'while [ "$1" != -d ]; do shift; done' 'touch "$2/JetBrainsMonoNerdFontMono-Regular.ttf"'
    export DOTS_SKIP_REX=1 AGENT_SKILLS_DIR="$TEST_ROOT/agent-skills"
    mkdir -p "$AGENT_SKILLS_DIR/.git" "$AGENT_SKILLS_DIR/scripts"
    printf 'exit 0\n' >"$AGENT_SKILLS_DIR/scripts/install.sh"
}

# Puts something random at $1, where setup wants a link to $2 in the clone.
# KEEP says whether it is the user's, so that setup must back it up.
gen_existing() {
    local path=$1 rel=$2 i
    KEEP=1
    mkdir -p "$(dirname "$path")"
    rand 8
    case "$R" in
        0) KEEP=0 ;;
        1)
            KEEP=0
            ln -s "$REPO_ROOT/$rel" "$path"
            ;;
        2)
            KEEP=0
            ln -s "$TEST_ROOT/old-dots/$rel" "$path"
            ;;
        3) ln -s "$TEST_ROOT/user/dangling-$RNG" "$path" ;;
        4)
            # Same ending as a managed link, but not in a dots clone.
            ln -s "$TEST_ROOT/user/$rel" "$path"
            ;;
        5 | 6)
            mkdir "$path"
            rand 4
            for ((i = R; i > 0; i--)); do
                pick "$path" "$path/sub dir" "$path/.hidden"
                mkdir -p "$P"
                printf 'user data %s\n' "$RNG" >"$P/file $i.sh"
            done
            ;;
        *) printf 'user data %s\n\nno newline' "$RNG" >"$path" ;;
    esac
}

# Fills an existing hooks directory $1 with more files. Copies of what dots
# ships are safe to replace, edited ones are the user's.
gen_hook_files() {
    local name
    for name in block-force-push.sh shellcheck.sh; do
        rand 3
        case "$R" in
            0) cp "$REPO_ROOT/claude/hooks/$name" "$1/$name" ;;
            1) printf 'edited %s\n' "$RNG" >"$1/$name" ;;
        esac
    done
}

# NAMES is what the user loses when dots links over hooks directory $1.
user_hook_names() {
    local path name
    NAMES=""
    [[ -d "$1" ]] && [[ ! -L "$1" ]] || return 0
    for path in "$1"/*; do
        [[ -e "$path" ]] || continue
        name=${path##*/}
        ! cmp -s "$path" "$REPO_ROOT/claude/hooks/$name" || continue
        NAMES+=" $name"
    done
}

# $1 and $2 are the same file, tree, or link.
same_content() {
    if [[ -L "$1" ]] || [[ -L "$2" ]]; then
        [[ "$(readlink "$1")" == "$(readlink "$2")" ]]
    else
        PATH=$HOST_PATH diff -r "$1" "$2" >/dev/null
    fi
}

# #68: whatever is where a link should go, setup either knows it as its own or
# keeps it in a backup, and names the hooks that stop running. A dry run and a
# second run change nothing.
property_setup_keeps_user_files() {
    local round=0 checked=0 n rel kind path keep old found backup warning
    local forced_hooks_dir=0
    fake_setup_host
    # shellcheck source=lib/links.sh
    source "$REPO_ROOT/lib/links.sh"
    mkdir -p "$TEST_ROOT/old-dots/zsh"
    : >"$TEST_ROOT/old-dots/setup.sh"
    : >"$TEST_ROOT/old-dots/zsh/zshrc"

    while [[ "$checked" -lt "$CASES" ]]; do
        round=$((round + 1))
        pick home 'home with space'
        export HOME="$TEST_ROOT/setup-$round/$P"
        old="$TEST_ROOT/setup-$round/original"
        mkdir -p "$HOME" "$old"
        PATH="$FAKE_BIN:$TOOLS_BIN" dots_link_table >"$TEST_ROOT/links"
        : >"$TEST_ROOT/expected"
        n=0
        while IFS='|' read -r _ kind rel path; do
            n=$((n + 1))
            if [[ "$rel" == claude/hooks ]] && [[ "$forced_hooks_dir" -eq 0 ]]; then
                # A real ~/.claude/hooks directory is only about 1 in 4 random
                # rounds; force it once so hook-backup warnings are covered.
                # Always leave one user-owned hook so the warning is non-empty.
                mkdir -p "$(dirname "$path")"
                mkdir "$path"
                gen_hook_files "$path"
                printf 'edited %s\n' "$RNG" >"$path/block-force-push.sh"
                KEEP=1
                forced_hooks_dir=1
            else
                gen_existing "$path" "$rel"
                if [[ "$rel" == claude/hooks ]] && [[ -d "$path" ]] && [[ ! -L "$path" ]]; then
                    gen_hook_files "$path"
                fi
            fi
            if [[ "$rel" == claude/hooks ]]; then
                user_hook_names "$path"
            fi
            [[ "$KEEP" -eq 0 ]] || cp -RP "$path" "$old/$n"
            printf '%s|%s|%s|%s\n' "$n" "$KEEP" "$rel" "$path" >>"$TEST_ROOT/expected"
        done <"$TEST_ROOT/links"

        snapshot_home >"$TEST_ROOT/before"
        run_setup --dry-run --profile full --skip-plugins
        [[ "$SETUP_STATUS" -eq 0 ]] || fail "round $round: dry run failed: $(tail -n 15 "$TEST_ROOT/setup.out")"
        snapshot_home >"$TEST_ROOT/after"
        cmp -s "$TEST_ROOT/before" "$TEST_ROOT/after" || fail "round $round: a dry run changed HOME"
        warning=$(sed -n 's/.*Your hooks would stop running://p' "$TEST_ROOT/setup.out")
        [[ "$warning" == "$NAMES" ]] || fail "round $round: a dry run named hooks '$warning', expected '$NAMES'"

        run_setup --profile full --skip-plugins
        [[ "$SETUP_STATUS" -eq 0 ]] || fail "round $round: setup failed: $(tail -n 15 "$TEST_ROOT/setup.out")"
        warning=$(sed -n 's/.*Your hooks no longer run://p' "$TEST_ROOT/setup.out")
        [[ "$warning" == "$NAMES" ]] || fail "round $round: setup named hooks '$warning', expected '$NAMES'"
        while IFS='|' read -r n keep rel path; do
            checked=$((checked + 1))
            if [[ ! -e "$REPO_ROOT/$rel" ]]; then
                # An optional source this clone lacks: nothing to link.
                [[ "$keep" -eq 0 ]] || same_content "$path" "$old/$n" \
                    || fail "round $round: $path changed with no $rel to link"
                continue
            fi
            [[ "$(readlink "$path")" == "$REPO_ROOT/$rel" ]] || fail "round $round: $path is not linked"
            found=0
            for backup in "$path".old_* "$path".backup_*; do
                [[ -e "$backup" || -L "$backup" ]] || continue
                found=$((found + 1))
                [[ "$keep" -eq 1 ]] || fail "round $round: a dots link was backed up: $backup"
                same_content "$backup" "$old/$n" || fail "round $round: $backup is not the user's original"
            done
            [[ "$found" -eq "$keep" ]] || fail "round $round: $path has $found backups, expected $keep"
        done <"$TEST_ROOT/expected"

        snapshot_home >"$TEST_ROOT/before"
        run_setup --profile full --skip-plugins
        [[ "$SETUP_STATUS" -eq 0 ]] || fail "round $round: rerun failed: $(tail -n 15 "$TEST_ROOT/setup.out")"
        snapshot_home >"$TEST_ROOT/after"
        cmp -s "$TEST_ROOT/before" "$TEST_ROOT/after" || fail "round $round: a rerun changed HOME"
    done
}

# #68: a font or jq that could not be installed is in the final report and the
# exit status, a failed fc-cache is not, and the links are made regardless.
property_setup_reports_what_failed() {
    local i font jq cache want status got nojq="$TEST_ROOT/tools-nojq"
    fake_setup_host
    cp -RP "$TOOLS_BIN" "$nojq"
    rm "$nojq/jq"
    for ((i = 0; i < CASES; i++)); do
        export HOME="$TEST_ROOT/report-$i"
        mkdir "$HOME"
        want=""
        pick yes yes no
        jq=$P
        [[ "$jq" == yes ]] || want="jq is missing, so Claude hooks and Cursor CLI config were not set up"
        pick 0 1
        cache=$P
        write_fake fc-cache "exit $cache"
        write_fake curl 'exit 0'
        write_fake unzip 'while [ "$1" != -d ]; do shift; done' \
            'touch "$2/JetBrainsMonoNerdFontMono-Regular.ttf"'
        pick ok ok installed no-unzip no-curl bad-download bad-archive empty-archive
        font=$P
        case "$font" in
            installed)
                mkdir -p "$HOME/.local/share/fonts"
                : >"$HOME/.local/share/fonts/JetBrainsMonoNerdFontMono-Regular.ttf"
                write_fake curl 'exit 1'
                ;;
            no-unzip) rm "$FAKE_BIN/unzip" ;;
            no-curl) rm "$FAKE_BIN/curl" ;;
            bad-download) write_fake curl 'exit 22' ;;
            bad-archive) write_fake unzip 'exit 9' ;;
            empty-archive) write_fake unzip 'exit 0' ;;
        esac
        case "$font" in
            ok | installed) ;;
            *) want+="${want:+, }JetBrains Mono Nerd Font" ;;
        esac
        status=0
        [[ -z "$want" ]] || status=1

        if [[ "$jq" == yes ]]; then
            run_setup --profile full --skip-plugins
        else
            TOOLS_BIN=$nojq run_setup --profile full --skip-plugins
        fi
        got=$(sed -n 's/.*Setup finished with failures: //p' "$TEST_ROOT/setup.out")
        [[ "$got" == "$want" ]] \
            || fail "case $i: jq $jq, font $font, fc-cache $cache: reported '$got', expected '$want': $(tail -n 15 "$TEST_ROOT/setup.out")"
        [[ "$SETUP_STATUS" -eq "$status" ]] \
            || fail "case $i: jq $jq, font $font, fc-cache $cache: exit $SETUP_STATUS, expected $status"
        [[ "$(readlink "$HOME/.zshrc")" == "$REPO_ROOT/zsh/zshrc" ]] \
            || fail "case $i: jq $jq, font $font, fc-cache $cache: zshrc is not linked"
    done
}

# 30ce72e: one package apt lacks or cannot install must not stop the others,
# and the result names exactly the required ones that are missing.
property_apt_reports_what_failed() {
    local i pkg state requested missing bad status got lib="$TEST_ROOT/setup-lib"
    fake_setup_host
    # setup.sh without the call to main, so one function can be run.
    mkdir "$lib"
    ln -s "$REPO_ROOT/lib" "$lib/lib"
    sed '/^main$/,$d' "$REPO_ROOT/setup.sh" >"$lib/setup.sh"
    write_fake apt-cache '[ ! -e "$APT_STATE/$2.missing" ]'
    write_fake apt-get \
        '[ "$1" != update ] || exit "$(cat "$APT_STATE/update")"' \
        'echo "$3" >>"$APT_STATE/asked"' \
        '[ ! -e "$APT_STATE/$3.broken" ]'
    write_fake curl 'cp "$APT_STATE/installer" "$2"'
    write_fake sh "exec '$BASH' \"\$@\""
    export HOME="$TEST_ROOT/apt-home"
    mkdir "$HOME"

    for ((i = 0; i < CASES; i++)); do
        export APT_STATE="$TEST_ROOT/apt-$i"
        mkdir "$APT_STATE"
        : >"$APT_STATE/asked"
        pick 0 0 100
        echo "$P" >"$APT_STATE/update"
        rand 2
        echo "exit $R" >"$APT_STATE/installer"
        bad=$R
        requested=()
        missing=""
        : >"$APT_STATE/want"
        for pkg in zsh git starship fzf zoxide eza jq neovim tmux; do
            pick skip ok ok missing broken
            state=$P
            [[ "$state" != skip ]] || continue
            requested+=("$pkg")
            case "$state" in
                missing)
                    : >"$APT_STATE/$pkg.missing"
                    # eza is optional, and starship has its own installer.
                    [[ "$pkg" == eza ]] || { [[ "$pkg" == starship ]] && [[ "$bad" -eq 0 ]]; } \
                        || missing+="$pkg$NL"
                    continue
                    ;;
                broken)
                    : >"$APT_STATE/$pkg.broken"
                    missing+="$pkg$NL"
                    ;;
            esac
            echo "$pkg" >>"$APT_STATE/want"
        done

        status=0
        (
            PATH="$FAKE_BIN:$TOOLS_BIN"
            set --
            # shellcheck source=setup.sh
            source "$lib/setup.sh"
            install_with_apt ${requested[@]+"${requested[@]}"}
        ) >"$APT_STATE/out" 2>&1 || status=$?

        cmp -s "$APT_STATE/want" "$APT_STATE/asked" \
            || fail "case $i: apt was asked for: $(tr '\n' ' ' <"$APT_STATE/asked")expected: $(tr '\n' ' ' <"$APT_STATE/want")"
        got=$(sed -n 's/.*Required packages not installed: //p' "$APT_STATE/out" | tr ' ' '\n' | sort)
        [[ "$got" == "$(printf '%s' "$missing" | sort)" ]] \
            || fail "case $i: reported '$got', expected '$missing': $(cat "$APT_STATE/out")"
        [[ "$status" -eq $((${#missing} > 0)) ]] || fail "case $i: status $status with missing '$missing'"
    done
}

properties=(
    property_push_hook_agrees_with_shell
    property_push_hook_fails_closed
    property_hook_merge_keeps_user_hooks
    property_unreadable_settings_are_untouched
    property_cursor_merge_keeps_local_state
    property_setup_keeps_user_files
    property_setup_reports_what_failed
    property_apt_reports_what_failed
)
[[ $# -eq 0 ]] || properties=("$@")

failures=0
for property in "${properties[@]}"; do
    # `if ( ... )` would turn errexit off inside the property.
    set +e
    (
        set -e
        RNG=$SEED
        "$property"
    )
    status=$?
    set -e
    if [[ "$status" -eq 0 ]]; then
        printf 'ok - %s\n' "$property"
    else
        failures=$((failures + 1))
        printf 'not ok - %s (PROPERTY_SEED=%s PROPERTY_CASES=%s)\n' "$property" "$SEED" "$CASES"
    fi
done

printf '1..%d\n' "${#properties[@]}"
[[ "$failures" -eq 0 ]]
