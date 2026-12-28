#!/usr/bin/env bash
set -euo pipefail

# PreToolUse hook: deny git force-pushes wherever the flag sits in the command.
# Permission deny rules match on command prefix only, so `Bash(git push --force:*)`
# misses `git push origin main --force`. This inspects the whole command string.
# Receives JSON on stdin with tool_name and tool_input fields.
#
# This is a convenience that catches honest mistakes early, not a security
# control: aliases, scripts, `$(echo -f)` and other indirection get past it.
# What actually protects a branch is the ruleset on the server.

# Set to 1 to permit --force-with-lease / --force-if-includes (the safer variants).
ALLOW_LEASE=0

input=$(cat)

# Fail closed: without jq (or with unparseable input) fall back to a coarse
# scan of the raw payload, blocking anything that looks like a forced push.
fallback() {
    [[ "$input" == *push* ]] || exit 0
    if [[ "$input" =~ git.*push ]] &&
        [[ "$input" =~ (^|[^[:alnum:]])(-[[:alnum:]]*f|--force|--mirror|\+[^[:space:]]) ]]; then
        printf '%s\n' "Force push blocked by block-force-push.sh ($1; raw input looks like a forced git push). Use a normal push, or edit the hook if this is intentional." >&2
        exit 2
    fi
    exit 0
}

command -v jq >/dev/null 2>&1 || fallback "jq not found"
tool_name=$(printf '%s' "$input" | jq -r '.tool_name // empty' 2>/dev/null) || fallback "invalid hook input"
[[ -z "$tool_name" || "$tool_name" == "Bash" ]] || exit 0

cmd=$(printf '%s' "$input" | jq -r '.tool_input.command // empty' 2>/dev/null) || fallback "invalid hook input"
[[ -n "$cmd" ]] || exit 0
[[ "$cmd" == *push* ]] || exit 0

deny() {
    # Truncate the snippet so a huge heredoc body cannot blow ARG_MAX on jq.
    local snippet=$2
    if [[ ${#snippet} -gt 200 ]]; then
        snippet="${snippet:0:200}..."
    fi
    jq -n --arg reason "Force push blocked by block-force-push.sh ($1 in: $snippet). Use a normal push, or edit the hook if this is intentional." '{
        hookSpecificOutput: {
            hookEventName: "PreToolUse",
            permissionDecision: "deny",
            permissionDecisionReason: $reason
        }
    }'
    exit 0
}

# The command is split into words the way a shell would, as far as finding
# `git push` needs. Quoted text stays inside its word, so a commit message that
# mentions a force push is not a command. Text that does run is scanned too:
# $(...), backticks, `sh -c` and `eval` arguments, and a heredoc fed to a shell.
#
# scan_text, parse, and the helpers below share variables through bash's
# dynamic scope: SRC, POS, and REST belong to scan_text; words, word, in_word,
# skip_word, heredocs, and shell_seen to the innermost parse.

# Bytes, not characters: indexing a long string is much faster this way.
LC_ALL=C

# SRC is a short window on the text and REST is what follows it. Bash measures
# the whole string each time it indexes one, so with a long command all in SRC
# the hook would time out. Tops up the window so that at least 32 characters
# follow POS, or all that are left.
fill() {
    # Length first: testing REST copies it, too slow to do for every character.
    if [[ $((${#SRC} - POS)) -lt 32 ]] && [[ -n "$REST" ]]; then
        SRC=${SRC:$POS}${REST:0:512}
        REST=${REST:512}
        POS=0
    fi
}

# $1 is a wrapper's name. Moves i past its options, their values, and for
# timeout the duration, to the command it runs.
skip_wrapper_options() {
    local short="" long="" opt flags
    case "$1" in
        env) short=uCPS long="unset chdir split-string" ;;
        sudo) short=ughpCTUrtDR long="user group host prompt close-from command-timeout other-user role type chdir chroot" ;;
        nice) short=n long="adjustment" ;;
        timeout) short=ks long="kill-after signal" ;;
        time) short=fo long="format output" ;;
        exec) short=a ;;
        xargs) short=nPILsEadJRS long="max-args max-procs max-lines max-chars arg-file delimiter" ;;
    esac
    while [[ $i -lt $n ]]; do
        opt=${words[$i]}
        case "$opt" in
            --)
                i=$((i + 1))
                break
                ;;
            --*=*) ;;
            --*)
                if [[ " $long " == *" ${opt#--} "* ]]; then
                    i=$((i + 1))
                fi
                ;;
            -?*)
                # The first flag that takes a value ends the cluster. Its value
                # is the rest of this word, or the next word if nothing is left.
                flags=${opt#-}
                while [[ -n "$flags" ]] && [[ "$short" != *"${flags:0:1}"* ]]; do
                    flags=${flags:1}
                done
                if [[ ${#flags} -eq 1 ]]; then
                    i=$((i + 1))
                fi
                ;;
            *) break ;;
        esac
        # env -S takes a whole command line as its value.
        if [[ "$1" == env ]]; then
            case "$opt" in
                -S | --split-string) scan_text "${words[*]:$i}" ;;
                -S*) scan_text "${opt#-S} ${words[*]:$((i + 1))}" ;;
                --split-string=*) scan_text "${opt#*=} ${words[*]:$((i + 1))}" ;;
            esac
        fi
        i=$((i + 1))
    done
    if [[ "$1" == timeout ]]; then
        i=$((i + 1))
    fi
}

# Checks the simple command in words.
check_command() {
    local i=0 n=${#words[@]} name word

    while [[ $i -lt $n ]]; do
        word=${words[$i]}
        name=${word##*/}
        i=$((i + 1))
        case "$name" in
            git) break ;;
            if | then | elif | else | while | until | do | coproc | '{' | '!') ;;
            function) i=$((i + 1)) ;;
            env | command | exec | nohup | sudo | time | nice | timeout | xargs)
                skip_wrapper_options "$name"
                ;;
            eval)
                scan_text "${words[*]:$i}"
                return 0
                ;;
            sh | bash | zsh | dash | ksh)
                shell_seen=1
                while [[ $i -lt $n ]] && [[ ! "${words[$i]}" =~ ^-[a-zA-Z]*c ]]; do
                    i=$((i + 1))
                done
                for ((i = i + 1; i < n; i++)); do
                    scan_text "${words[$i]}"
                done
                return 0
                ;;
            *) [[ "$word" =~ ^[A-Za-z_][A-Za-z0-9_]*\+?= ]] || return 0 ;;
        esac
    done

    # Skip git's global options to reach the subcommand.
    while [[ $i -lt $n ]] && [[ "${words[$i]}" == -* ]]; do
        case "${words[$i]}" in
            -C | -c | --git-dir | --work-tree | --namespace | --config-env) i=$((i + 2)) ;;
            *) i=$((i + 1)) ;;
        esac
    done
    [[ $i -lt $n ]] && [[ "${words[$i]}" == push ]] || return 0

    for ((i = i + 1; i < n; i++)); do
        word=${words[$i]}
        case "$word" in
            --force-with-lease* | --force-if-includes*)
                [[ "$ALLOW_LEASE" -eq 1 ]] || deny "$word" "${words[*]}"
                ;;
            --force | --force=*) deny "--force" "${words[*]}" ;;
            --mirror) deny "--mirror" "${words[*]}" ;;
            --*) ;;
            -*f*) deny "-f" "${words[*]}" ;;
            +?*) deny "+refspec" "${words[*]}" ;;
        esac
    done
}

end_word() {
    if [[ $in_word -eq 1 ]] && [[ $skip_word -eq 1 ]]; then
        skip_word=0
    elif [[ $in_word -eq 1 ]]; then
        words+=("$word")
    fi
    word=""
    in_word=0
}

end_command() {
    end_word
    skip_word=0
    if [[ ${#words[@]} -gt 0 ]]; then
        check_command
    fi
    words=()
}

# POS is just past `<<`. Queues the delimiter; the body starts on the next line.
read_heredoc_start() {
    local strip="" delim="" c
    if [[ "${SRC:$POS:1}" == - ]]; then
        strip=-
        POS=$((POS + 1))
    fi
    while fill && [[ "${SRC:$POS:1}" == [\ $'\t'] ]]; do
        POS=$((POS + 1))
    done
    while fill && [[ $POS -lt ${#SRC} ]]; do
        c=${SRC:$POS:1}
        case "$c" in
            [\"\'\\]) ;;
            [[:space:]\;\|\&\(\)\<\>]) break ;;
            *) delim+=$c ;;
        esac
        POS=$((POS + 1))
    done
    heredocs+=("$strip$delim")
}

# POS is at the first line after a command with heredocs. Moves past the
# bodies, scanning them only if that line ran a shell.
read_heredoc_bodies() {
    local entry delim line rest body
    for entry in ${heredocs[@]+"${heredocs[@]}"}; do
        delim=${entry#-}
        body=""
        while fill && [[ $POS -lt ${#SRC} ]]; do
            line=""
            while fill && [[ $POS -lt ${#SRC} ]]; do
                rest=${SRC:$POS}
                rest=${rest%%$'\n'*}
                line+=$rest
                POS=$((POS + ${#rest}))
                if [[ "${SRC:$POS:1}" == $'\n' ]]; then
                    POS=$((POS + 1))
                    break
                fi
            done
            if [[ "$entry" == -* ]]; then
                while [[ "$line" == $'\t'* ]]; do
                    line=${line#?}
                done
            fi
            [[ "$line" != "$delim" ]] || break
            body+=$line$'\n'
        done
        if [[ $shell_seen -eq 1 ]]; then
            scan_text "$body"
        fi
    done
    heredocs=()
    shell_seen=0
}

# Reads commands from SRC at POS, up to the unquoted $1 (")", "`", or nothing
# for the end of SRC), and checks each one.
parse() {
    local close=$1 c next word="" in_word=0 skip_word=0 quoted=0 shell_seen=0
    local words=() heredocs=()

    while fill && [[ $POS -lt ${#SRC} ]]; do
        c=${SRC:$POS:1}
        next=${SRC:$((POS + 1)):1}
        POS=$((POS + 1))

        # The same inside and outside double quotes.
        case "$c$next" in
            "\\"$'\n')
                POS=$((POS + 1))
                continue
                ;;
            "\\"*)
                word+=$next
                in_word=1
                POS=$((POS + 1))
                continue
                ;;
            '$(')
                in_word=1
                POS=$((POS + 1))
                parse ")"
                continue
                ;;
        esac
        if [[ "$c" == '`' ]]; then
            [[ "$close" != '`' ]] || break
            in_word=1
            parse '`'
            continue
        fi
        if [[ "$c" == '"' ]]; then
            quoted=$((1 - quoted))
            in_word=1
            continue
        fi
        if [[ $quoted -eq 1 ]]; then
            word+=$c
            read_plain '["$`\\]'
            continue
        fi

        case "$c" in
            "'")
                read_single_quoted
                in_word=1
                ;;
            '$')
                # In $'...' a backslash can escape the closing quote.
                if [[ "$next" == "'" ]]; then
                    POS=$((POS + 1))
                    read_single_quoted escapes
                elif [[ "$next" != '"' ]]; then
                    word+=$c
                fi
                in_word=1
                ;;
            ' ' | $'\t') end_word ;;
            $'\n')
                end_command
                read_heredoc_bodies
                ;;
            '#')
                if [[ $in_word -eq 1 ]]; then
                    word+=$c
                else
                    while fill && [[ $POS -lt ${#SRC} ]] && [[ "${SRC:$POS:1}" != $'\n' ]]; do
                        next=${SRC:$POS}
                        next=${next%%$'\n'*}
                        POS=$((POS + ${#next}))
                    done
                fi
                ;;
            '<' | '>')
                read_redirection
                ;;
            '&')
                if [[ "$next" == ">" ]]; then
                    end_word
                    skip_word=1
                    POS=$((POS + 1))
                    [[ "${SRC:$POS:1}" != ">" ]] || POS=$((POS + 1))
                else
                    end_command
                fi
                ;;
            ';' | '|') end_command ;;
            '(')
                end_command
                parse ")"
                ;;
            ')')
                # Without an open "(", this ends a case pattern.
                end_command
                [[ "$close" != ")" ]] || break
                ;;
            *)
                word+=$c
                in_word=1
                read_plain '[!a-zA-Z0-9_./:=,@%+-]'
                ;;
        esac
    done
    end_command
}

# Appends everything up to a character matching $1, or to the end of the
# window, to word in one step. That is much faster than going one character at
# a time.
read_plain() {
    local rest=${SRC:$POS} plain
    # shellcheck disable=SC2295  # $1 is a pattern
    plain=${rest%%$1*}
    word+=$plain
    POS=$((POS + ${#plain}))
}

# POS is just past the opening quote. Appends up to the closing one to word.
# With $1, a backslash escapes the next character.
read_single_quoted() {
    local c
    while fill && [[ $POS -lt ${#SRC} ]]; do
        read_plain "[\\\\']"
        fill
        c=${SRC:$POS:1}
        POS=$((POS + 1))
        [[ "$c" != "'" ]] || break
        if [[ -n "${1:-}" ]] && [[ "$c" == "\\" ]]; then
            c=${SRC:$POS:1}
            POS=$((POS + 1))
        fi
        word+=$c
    done
}

# c is `<` or `>` and POS is just past it. The target is not an argument, and
# neither is a file descriptor number in front.
read_redirection() {
    if [[ "$next" == "(" ]]; then
        # Process substitution: the parenthesis opens a command list.
        POS=$((POS + 1))
        in_word=1
        parse ")"
        return 0
    fi
    if [[ "$word" =~ ^[0-9]+$ ]]; then
        word=""
        in_word=0
    fi
    end_word
    if [[ "$c$next" == "<<" ]] && [[ "${SRC:$((POS + 1)):1}" != "<" ]]; then
        POS=$((POS + 1))
        read_heredoc_start
        return 0
    fi
    while [[ "${SRC:$POS:1}" == [\<\>\&\|] ]]; do
        POS=$((POS + 1))
    done
    skip_word=1
}

scan_text() {
    local SRC="" POS=0 REST=$1
    [[ "$REST" == *push* ]] || return 0
    parse ""
}

# Fail closed for the heredoc-to-shell bypass (cat <<EOF | sh, { bash; } <<EOF,
# and friends). Whole-text grep stays linear on bash 3.2; false denies such as
# `cat <<EOF | grep sh` with a force-looking body are accepted.
deny_heredoc_force_to_shell() {
    local tmp force_re
    [[ "$cmd" == *git* && "$cmd" == *push* ]] || return 0
    # Real heredoc (<<, <<-), not a here-string (<<<).
    [[ "$cmd" == *'<<'* ]] || return 0

    tmp=$(mktemp) || return 0
    # Temp file + grep -E: no pipes under pipefail, no per-character body walks.
    printf '%s' "$cmd" >"$tmp" || {
        rm -f "$tmp"
        return 0
    }
    # (^|[^<]) blocks matching the trailing << inside a here-string <<<.
    if ! grep -a -Eq '(^|[^<])<<(-|[^<]|$)' "$tmp"; then
        rm -f "$tmp"
        return 0
    fi

    # Shell interpreter word anywhere (path prefixes ok: /bin/sh, env bash, …).
    if ! grep -a -Eq \
        '(^|[^[:alnum:]_])(sh|bash|zsh|dash|ksh|fish|eval|source)([^[:alnum:]_]|$)|(^|[[:space:];|&({])\.[[:space:]]' \
        "$tmp"
    then
        rm -f "$tmp"
        return 0
    fi

    # Force-looking git push on one line (quoted flags / +refspecs included).
    # [^\n]* keeps the match linear; --force-with-lease only when lease is denied.
    if [[ "$ALLOW_LEASE" -eq 1 ]]; then
        force_re='git[[:space:]]+push[^\n]*([^[:alnum:]](-[[:alnum:]]*f|--force(=|[^\n]|$)|--force-if-includes)([^[:alnum:]]|$)|[[:space:]"'\'']\+[A-Za-z0-9_./:{}^~@-]+)'
    else
        force_re='git[[:space:]]+push[^\n]*([^[:alnum:]](-[[:alnum:]]*f|--force|--force-with-lease|--force-if-includes)([^[:alnum:]]|$)|[[:space:]"'\'']\+[A-Za-z0-9_./:{}^~@-]+)'
    fi
    if ! grep -a -Eq -- "$force_re" "$tmp"; then
        rm -f "$tmp"
        return 0
    fi

    rm -f "$tmp"
    deny "heredoc-to-shell" "$cmd"
}

# Fail-closed heredoc→shell check first so large bodies skip the O(n) walk.
deny_heredoc_force_to_shell
scan_text "$cmd"

exit 0
