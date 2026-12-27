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
    jq -n --arg reason "Force push blocked by block-force-push.sh ($1 in: $2). Use a normal push, or edit the hook if this is intentional." '{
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
# skip_word, word_quoted, heredocs, pipe_chain, pipe_stack, and case_pattern to
# the innermost parse.
# Each heredoc entry records whether to scan its body: the declarer is a shell
# (bash <<EOF; true), or a later pipeline stage is a shell that receives the
# heredoc through a pipe (cat <<EOF | sh, or cat <<EOF | if …; then sh; fi).
# A later cat <<EOF does not inherit a prior bash -c on the same line.
# pipe_stack records if/while/until/for/case and { opened while pipe_chain is
# set, so separators and nested ( … ) inside the compound do not clear the pipe
# before it closes. Quoted words never count as compound keywords.
# backstop_heredoc_to_shell is a fail-closed backstop when parsing is unsure.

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

# True when words name a shell that would run a heredoc as its script
# (bash <<EOF, bash -s <<EOF, …), after skipping assignments and wrappers.
command_is_shell() {
    local i=0 n=${#words[@]} name word
    while [[ $i -lt $n ]]; do
        word=${words[$i]}
        name=${word##*/}
        i=$((i + 1))
        case "$name" in
            if | then | elif | else | while | until | do | coproc | '{' | '!') ;;
            function) i=$((i + 1)) ;;
            env | command | exec | nohup | sudo | time | nice | timeout | xargs)
                skip_wrapper_options "$name"
                ;;
            sh | bash | zsh | dash | ksh) return 0 ;;
            *) [[ "$word" =~ ^[A-Za-z_][A-Za-z0-9_]*\+?= ]] || return 1 ;;
        esac
    done
    return 1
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
        word_quoted+=("$quoted_word")
    fi
    word=""
    in_word=0
    quoted_word=0
}

# Counts open compounds for shell_seen reset (no case_pattern side effects).
# pipe_stack is only for pipe_chain; shell_depth covers { bash; } <<EOF.
track_shell_compounds() {
    local i=0 n=${#words[@]} kw
    while [[ $i -lt $n ]]; do
        kw=${words[$i]}
        if [[ ${word_quoted[$i]} -ne 0 ]]; then
            return 0
        fi
        case "$kw" in
            then | elif | else | do | '!' | time) ;;
            if | while | until | for | select | '{')
                shell_depth=$((shell_depth + 1))
                ;;
            case)
                shell_depth=$((shell_depth + 1))
                return 0
                ;;
            (fi | done | 'esac' | '}')
                if [[ $shell_depth -gt 0 ]]; then
                    shell_depth=$((shell_depth - 1))
                fi
                ;;
            *) return 0 ;;
        esac
        i=$((i + 1))
    done
    return 0
}

# Records compound commands at every position where a reserved word can start.
# pipe_stack holds one letter per open compound: c for case, b for the others.
# Only unquoted words in command position count as keywords.
track_pipe_compounds() {
    local i=0 n=${#words[@]} kw
    while [[ $i -lt $n ]]; do
        kw=${words[$i]}
        # Quoted text is data, even when it spells fi/done/esac. Keep scanning
        # after then/else/do so nested `then if` / `do while` still push.
        if [[ ${word_quoted[$i]} -ne 0 ]]; then
            i=$((i + 1))
            return 0
        fi
        if [[ $case_pattern -eq 1 ]]; then
            # Still reading a case pattern; only a real esac command closes it.
            [[ "$kw" == 'esac' ]] || return 0
        fi
        case "$kw" in
            then | elif | else | do | '!' | time) ;;
            if | while | until | '{')
                pipe_stack+=b
                ;;
            for | select)
                # select uses do/done like for; keep the pipe through the body.
                pipe_stack+=b
                return 0
                ;;
            case)
                pipe_stack+=c
                case_pattern=1
                return 0
                ;;
            (fi | done | 'esac' | '}')
                if [[ -n "$pipe_stack" ]]; then
                    pipe_stack=${pipe_stack%?}
                fi
                case_pattern=0
                ;;
            *) return 0 ;;
        esac
        i=$((i + 1))
    done
    return 0
}

end_command() {
    local i entry scan=0 tag
    end_word
    skip_word=0
    if [[ ${#words[@]} -gt 0 ]]; then
        # Keep pipe_chain through compounds that receive a pipe.
        if [[ $pipe_chain -eq 1 ]]; then
            track_pipe_compounds
        fi
        # Nesting depth for shell_seen: { bash; } <<EOF must not clear on the
        # inner ";", but bash; cat <<EOF must.
        track_shell_compounds
        if command_is_shell; then
            scan=1
            shell_seen=1
            # Shell on this line (before or after <<, any separator) reads or
            # may run the heredoc: { bash; } <<EOF, cat <<EOF && bash, | sh.
            if [[ ${#heredocs[@]} -gt 0 ]]; then
                for i in "${!heredocs[@]}"; do
                    entry=${heredocs[$i]}
                    case "$entry" in
                        '?'* | 0*) heredocs[$i]="1${entry:1}" ;;
                    esac
                done
            fi
        fi
        check_command
    fi
    # Tag heredocs declared by this command. shell_seen covers a shell earlier
    # on the same line ({ bash; } <<EOF); scan covers a shell declarer.
    if [[ ${#heredocs[@]} -gt 0 ]]; then
        for i in "${!heredocs[@]}"; do
            entry=${heredocs[$i]}
            [[ "$entry" == '?'* ]] || continue
            tag=$scan
            [[ $shell_seen -eq 1 ]] && tag=1
            heredocs[$i]="$tag${entry:1}"
        done
    fi
    words=()
    word_quoted=()
}

# POS is just past `<<`. Queues the delimiter; the body starts on the next line.
# Entries start with "?" until end_command records whether the declarer is a shell.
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
    heredocs+=("?$strip$delim")
}

# POS is at the first line after a command with heredocs. Moves past the
# bodies, scanning them only when their scan flag is 1.
read_heredoc_bodies() {
    local entry scan meta delim line rest body
    for entry in ${heredocs[@]+"${heredocs[@]}"}; do
        scan=${entry:0:1}
        meta=${entry:1}
        delim=${meta#-}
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
            if [[ "$meta" == -* ]]; then
                while [[ "$line" == $'\t'* ]]; do
                    line=${line#?}
                done
            fi
            [[ "$line" != "$delim" ]] || break
            body+=$line$'\n'
        done
        if [[ "$scan" == 1 ]]; then
            scan_text "$body"
        fi
    done
    heredocs=()
    shell_seen=0
}

# Reads commands from SRC at POS, up to the unquoted $1 (")", "`", or nothing
# for the end of SRC), and checks each one.
parse() {
    local close=$1 c next word="" in_word=0 skip_word=0 quoted=0 quoted_word=0
    local pipe_chain=0 pipe_stack="" case_pattern=0 saved_pipe shell_seen=0 shell_depth=0
    local words=() word_quoted=() heredocs=()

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
            quoted_word=1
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
                quoted_word=1
                read_single_quoted
                in_word=1
                ;;
            '$')
                # In $'...' a backslash can escape the closing quote.
                if [[ "$next" == "'" ]]; then
                    quoted_word=1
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
                pipe_chain=0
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
                    # && inside a compound must not drop the pipe or shell_seen;
                    # a background & after the compound still clears below.
                    if [[ -z "$pipe_stack" ]]; then
                        pipe_chain=0
                    fi
                    [[ $shell_depth -gt 0 ]] || shell_seen=0
                fi
                ;;
            ';')
                end_command
                if [[ "$next" == ";" ]]; then
                    POS=$((POS + 1))
                    if [[ -n "$pipe_stack" ]] && [[ "${pipe_stack:${#pipe_stack}-1}" == c ]]; then
                        case_pattern=1
                    fi
                fi
                [[ -n "$pipe_stack" ]] || pipe_chain=0
                [[ $shell_depth -gt 0 ]] || shell_seen=0
                ;;
            '|')
                end_word
                # esac closes the case while case_pattern is still set; a
                # following | is a real pipe. Do not treat fi|done|esac the
                # same way — those appear as case pattern text.
                if [[ $case_pattern -eq 1 && ${#words[@]} -eq 1 && "${words[0]}" == 'esac' ]]; then
                    end_command
                    if [[ "$next" == "|" ]]; then
                        POS=$((POS + 1))
                        [[ -n "$pipe_stack" ]] || pipe_chain=0
                    else
                        [[ "$next" != "&" ]] || POS=$((POS + 1))
                        pipe_chain=1
                    fi
                    continue
                fi
                if [[ $case_pattern -eq 1 ]]; then
                    # fi|done|esac inside a case pattern is pattern text, not a pipe.
                    word+='|'
                    in_word=1
                elif [[ "$next" == "|" ]]; then
                    end_command
                    POS=$((POS + 1))
                    [[ -n "$pipe_stack" ]] || pipe_chain=0
                else
                    # | and |& both feed stdout (and for |&, stderr) to the
                    # next command. Consume the & so a later bare-& handler
                    # does not clear pipe_chain.
                    end_command
                    [[ "$next" != "&" ]] || POS=$((POS + 1))
                    pipe_chain=1
                fi
                ;;
            '(')
                end_command
                if [[ $case_pattern -eq 1 ]]; then
                    # Optional ( before a case pattern stays in this parse.
                    :
                else
                    # Nested subshell: parse it without dropping the outer pipe.
                    # ( bash ) <<EOF feeds the subshell; propagate shell_seen up.
                    saved_pipe=$pipe_chain
                    parse ")"
                    pipe_chain=$saved_pipe
                    [[ ${LAST_SHELL_SEEN:-0} -eq 1 ]] && shell_seen=1
                fi
                ;;
            ')')
                # Without an open "(", this ends a case pattern.
                end_command
                case_pattern=0
                [[ -n "$pipe_stack" ]] || pipe_chain=0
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
    LAST_SHELL_SEEN=$shell_seen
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

# Drop quotes, $'…' (with escapes), <<< herestrings, and #-comments from $1
# so decoys do not trip the fail-closed backstop.
strip_decoy_text() {
    local s=$1 out="" c q
    local i=0 n=${#s}
    while [[ $i -lt $n ]]; do
        c=${s:i:1}
        if [[ "$c" == '#' ]]; then
            # Unquoted comment: rest of line is decoy.
            while [[ $i -lt $n && "${s:i:1}" != $'\n' ]]; do
                i=$((i + 1))
            done
            continue
        fi
        if [[ "${s:i:3}" == '<<<' ]]; then
            i=$((i + 3))
            while [[ $i -lt $n ]] && [[ "${s:i:1}" == [[:space:]] ]]; do
                i=$((i + 1))
            done
            c=${s:i:1}
            if [[ "$c" == \' || "$c" == \" ]]; then
                q=$c
                i=$((i + 1))
                while [[ $i -lt $n && "${s:i:1}" != "$q" ]]; do
                    i=$((i + 1))
                done
                [[ $i -lt $n ]] && i=$((i + 1))
            else
                while [[ $i -lt $n && "${s:i:1}" != [[:space:]\;\|\&] ]]; do
                    i=$((i + 1))
                done
            fi
            continue
        fi
        if [[ "$c" == \$ && "${s:i+1:1}" == \' ]]; then
            i=$((i + 2))
            while [[ $i -lt $n ]]; do
                c=${s:i:1}
                if [[ "$c" == \\ ]]; then
                    i=$((i + 2))
                    continue
                fi
                [[ "$c" == \' ]] && break
                i=$((i + 1))
            done
            [[ $i -lt $n ]] && i=$((i + 1))
            continue
        fi
        if [[ "$c" == \' ]]; then
            # Skip this single-quoted span and any '\'' concatenations that
            # embed a literal quote inside what is still string data.
            i=$((i + 1))
            while true; do
                while [[ $i -lt $n && "${s:i:1}" != \' ]]; do
                    i=$((i + 1))
                done
                [[ $i -lt $n ]] || break
                i=$((i + 1))
                # '\'' embeds a quote between concatenated single-quoted spans.
                # Match a real backslash with $'\\' — '\\\\' is two chars and fails.
                if [[ $i -lt $((n - 1)) && "${s:i:1}" == $'\\' && "${s:i+1:1}" == \' ]]; then
                    i=$((i + 2))
                    [[ $i -lt $n && "${s:i:1}" == \' ]] || break
                    i=$((i + 1))
                    continue
                fi
                break
            done
            continue
        fi
        if [[ "$c" == \" ]]; then
            i=$((i + 1))
            while [[ $i -lt $n ]]; do
                c=${s:i:1}
                if [[ "$c" == \\ ]]; then
                    i=$((i + 2))
                    continue
                fi
                [[ "$c" == \" ]] && break
                i=$((i + 1))
            done
            [[ $i -lt $n ]] && i=$((i + 1))
            continue
        fi
        out+=$c
        i=$((i + 1))
    done
    printf '%s' "$out"
}

# True when $1 is a redirect operator that takes a following word as its target.
# Dup forms with the fd already attached (2>&1) are not ops — see attached.
is_redirect_op() {
    case "$1" in
        '>' | '>>' | '<' | '<>' | '>&' | '<&' | '&>' | '&>>' | '>|' | \
        [0-9]'>' | [0-9]'>>' | [0-9]'<' | [0-9]'>&' | [0-9]'<&')
            return 0
            ;;
    esac
    return 1
}

# True when $1 is a complete redirect including its target (2>&1, >file, &>/dev/null).
is_redirect_attached() {
    is_redirect_op "$1" && return 1
    # Longer operators first so >>file / 2>&1 are not eaten by >* / 2>*.
    case "$1" in
        '&>>'* | '&>'* | [0-9]'>>&'* | [0-9]'>&'[0-9]* | '>&'[0-9]* | \
        [0-9]'<&'[0-9]* | '<&'[0-9]* | [0-9]'>>'* | '>>'* | [0-9]'>|'* | '>|'* | \
        '<>'* | [0-9]'>'* | '>'* | [0-9]'<'* | '<'*)
            return 0
            ;;
    esac
    return 1
}

# True when a rough word list looks like `git push` with a force flag.
# Skips wrappers, git global options, and redirect targets so
# `git stash push -f` and `git push > -f` do not match.
words_look_like_force_push() {
    local words=("$@") i=0 n=$# name word found=0
    while [[ $i -lt $n ]]; do
        word=${words[$i]}
        if is_redirect_op "$word"; then
            i=$((i + 2))
            continue
        fi
        if is_redirect_attached "$word"; then
            i=$((i + 1))
            continue
        fi
        name=${word##*/}
        i=$((i + 1))
        case "$name" in
            env | command | exec | nohup | sudo | time | nice | timeout | xargs) ;;
            git) found=1; break ;;
            *) [[ "$word" =~ ^[A-Za-z_][A-Za-z0-9_]*\+?= ]] || return 1 ;;
        esac
    done
    [[ $found -eq 1 ]] || return 1
    while [[ $i -lt $n ]]; do
        word=${words[$i]}
        if is_redirect_op "$word"; then
            i=$((i + 2))
            continue
        fi
        if is_redirect_attached "$word"; then
            i=$((i + 1))
            continue
        fi
        [[ "$word" == -* ]] || break
        case "$word" in
            -C | -c | --git-dir | --work-tree | --namespace | --config-env) i=$((i + 2)) ;;
            *) i=$((i + 1)) ;;
        esac
    done
    [[ $i -lt $n ]] && [[ "${words[$i]}" == push ]] || return 1
    for ((i = i + 1; i < n; i++)); do
        word=${words[$i]}
        if is_redirect_op "$word"; then
            i=$((i + 1))
            continue
        fi
        if is_redirect_attached "$word"; then
            continue
        fi
        case "$word" in
            --force-with-lease* | --force-if-includes*)
                [[ "$ALLOW_LEASE" -eq 1 ]] && continue
                return 0
                ;;
            --force | --force=* | --mirror) return 0 ;;
            --*) ;;
            -*f*) return 0 ;;
            +?*) return 0 ;;
        esac
    done
    return 1
}

# Remove nested heredoc bodies from $1 so `cat >f <<EOF` / `git push -f` / `EOF`
# inside an outer script is not treated as a command the outer shell runs.
strip_nested_heredocs() {
    local s=$1 out="" c delim line rest strip
    local pos=0 n=${#s}
    while [[ $pos -lt $n ]]; do
        if [[ "${s:pos:3}" == '<<<' ]]; then
            out+=${s:pos:3}
            pos=$((pos + 3))
            continue
        fi
        if [[ "${s:pos:2}" == '<<' ]]; then
            out+=${s:pos:2}
            pos=$((pos + 2))
            strip=
            if [[ "${s:pos:1}" == '-' ]]; then
                out+=-
                strip=-
                pos=$((pos + 1))
            fi
            while [[ $pos -lt $n ]] && [[ "${s:pos:1}" == [[:space:]] ]]; do
                out+=${s:pos:1}
                pos=$((pos + 1))
            done
            delim=
            while [[ $pos -lt $n ]]; do
                c=${s:pos:1}
                case "$c" in
                    [[:space:]\;\|\&\(\)\<\>]) break ;;
                    \' | \") pos=$((pos + 1)); continue ;;
                    *) delim+=$c; out+=$c; pos=$((pos + 1)) ;;
                esac
            done
            # Keep the rest of the declaration line; drop the body.
            while [[ $pos -lt $n ]] && [[ "${s:pos:1}" != $'\n' ]]; do
                out+=${s:pos:1}
                pos=$((pos + 1))
            done
            [[ $pos -lt $n ]] || break
            out+=$'\n'
            pos=$((pos + 1))
            while [[ $pos -lt $n ]]; do
                line=
                while [[ $pos -lt $n ]] && [[ "${s:pos:1}" != $'\n' ]]; do
                    line+=${s:pos:1}
                    pos=$((pos + 1))
                done
                [[ $pos -lt $n ]] && pos=$((pos + 1))
                rest=$line
                if [[ -n "$strip" ]]; then
                    while [[ "$rest" == $'\t'* ]]; do
                        rest=${rest#?}
                    done
                fi
                if [[ "$rest" == "$delim" ]]; then
                    out+=$line$'\n'
                    break
                fi
            done
            continue
        fi
        out+=${s:pos:1}
        pos=$((pos + 1))
    done
    printf '%s' "$out"
}

# If a redirection operator starts at $i in $s, append it to out and advance i.
# Keeps N>&M, >|, &>, &>> and friends as one token so & and | inside them are
# not treated as command separators.
take_redirect_token() {
    local j=$i
    while [[ $j -lt $n && "${s:j:1}" == [[:digit:]] ]]; do
        j=$((j + 1))
    done
    # &> and &>> never take a leading fd.
    if [[ $j -eq $i ]]; then
        if [[ "${s:i:3}" == '&>>' ]]; then
            out+=${s:i:3}
            i=$((i + 3))
            return 0
        fi
        if [[ "${s:i:2}" == '&>' ]]; then
            out+=${s:i:2}
            i=$((i + 2))
            return 0
        fi
    fi
    if [[ "${s:j:2}" == '>>' ]]; then
        out+=${s:i:$((j - i + 2))}
        i=$((j + 2))
        return 0
    fi
    if [[ "${s:j:2}" == '>&' || "${s:j:2}" == '<&' ]]; then
        out+=${s:i:$((j - i + 2))}
        i=$((j + 2))
        # Dup target is part of the token (2>&1, 2>&1-, &2).
        while [[ $i -lt $n && "${s:i:1}" == [[:digit:]] ]]; do
            out+=${s:i:1}
            i=$((i + 1))
        done
        if [[ $i -lt $n && "${s:i:1}" == '-' ]]; then
            out+=-
            i=$((i + 1))
        fi
        return 0
    fi
    if [[ "${s:j:2}" == '>|' || "${s:j:2}" == '<>' ]]; then
        out+=${s:i:$((j - i + 2))}
        i=$((j + 2))
        return 0
    fi
    if [[ "${s:j:1}" == '>' || "${s:j:1}" == '<' ]]; then
        out+=${s:i:$((j - i + 1))}
        i=$((j + 1))
        return 0
    fi
    return 1
}

# Split $1 into rough simple commands on newlines, ;, &&, ||, |, and &.
# Redirection operators are copied as single tokens first so 2>&1 / >| / &>
# never introduce a false command break.
split_shell_commands() {
    local s=$1 out="" c
    local i=0 n=${#s}
    while [[ $i -lt $n ]]; do
        if take_redirect_token; then
            continue
        fi
        if [[ "${s:i:2}" == '&&' || "${s:i:2}" == '||' || "${s:i:2}" == '|&' ]]; then
            out+=$'\n'
            i=$((i + 2))
            continue
        fi
        c=${s:i:1}
        case "$c" in
            \; | \| | \& | $'\n') out+=$'\n' ;;
            *) out+=$c ;;
        esac
        i=$((i + 1))
    done
    printf '%s' "$out"
}

# Linear force-push sniff for large bodies (bash 3.2 char loops are O(n²)).
looks_like_force_push_fast() {
    local s=$1 cleaned lease_ok=0
    [[ "$s" == *git* && "$s" == *push* ]] || return 1
    cleaned=$(printf '%s' "$s" | sed -e "s/'[^']*'//g" -e 's/"[^"]*"//g' -e 's/#.*//')
    [[ "$cleaned" == *git* && "$cleaned" == *push* ]] || return 1
    [[ "$ALLOW_LEASE" -eq 1 ]] && lease_ok=1
    if printf '%s' "$cleaned" | grep -a -Eq -- \
        '(^|[^[:alnum:]_])git([[:space:]]|$)'; then
        :
    else
        return 1
    fi
    if printf '%s' "$cleaned" | grep -a -Eq -- \
        '(^|[^[:alnum:]_])push([[:space:]]|$)'; then
        :
    else
        return 1
    fi
    if printf '%s' "$cleaned" | grep -a -Eq -- \
        '--force(=|[[:space:]]|$)|--mirror|(^|[[:space:]])-[A-Za-z]*f([A-Za-z]*[[:space:]]|$)|(^|[[:space:]])\+[A-Za-z0-9_]'; then
        if [[ $lease_ok -eq 1 ]] && printf '%s' "$cleaned" | grep -a -Eq -- \
            '--force-with-lease|--force-if-includes' &&
            ! printf '%s' "$cleaned" | grep -a -Eq -- \
                '--force(=|[[:space:]]|$)|--mirror|(^|[[:space:]])-[A-Za-z]*f|(^|[[:space:]])\+'; then
            return 1
        fi
        return 0
    fi
    return 1
}

# True when $1 looks like it force-pushes after nested heredocs and decoys
# are stripped. Nested bodies go first so quoted delimiters still parse.
# Every simple command in the body is checked, so `echo ok; git push --force`
# matches. Large bodies take the linear fast path.
looks_like_force_push() {
    local out line
    [[ ${#1} -ge 4096 ]] && {
        looks_like_force_push_fast "$1"
        return
    }
    out=$(strip_nested_heredocs "$1")
    out=$(strip_decoy_text "$out")
    out=$(split_shell_commands "$out")
    [[ "$out" == *push* ]] || return 1
    [[ "$out" == *git* ]] || return 1
    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ -n "$line" ]] || continue
        # shellcheck disable=SC2086  # intentional word split for a rough scan
        words_look_like_force_push $line && return 0
    done <<< "$out"
    return 1
}

# True when $1 is a shell binary name (basename already taken).
looks_like_shell_name() {
    case "$1" in
        sh | bash | zsh | dash | ksh) return 0 ;;
    esac
    return 1
}

# True when rough tokens in $1 include a shell after optional command/env/exec.
# -s counts only as a flag on a shell (bash -s), not timeout -s.
tail_has_shell() {
    local prev="" w name
    for w in $1; do
        w=${w%%[\;\&\|\(\)\<\>]*}
        [[ -n "$w" ]] || continue
        name=${w##*/}
        if looks_like_shell_name "$name"; then
            return 0
        fi
        if [[ "$name" =~ ^-[a-zA-Z]*s && -n "$prev" ]] && looks_like_shell_name "$prev"; then
            return 0
        fi
        case "$name" in
            command | env | exec | nohup | sudo | time | nice | timeout | xargs)
                prev=
                ;;
            *) prev=$name ;;
        esac
    done
    return 1
}

# Large-input backstop: line peels + grep, no per-character indexing.
backstop_heredoc_large() {
    local text=$1 rest line decl_tail body delim strip in_body=0
    rest=$text
    while [[ -n $rest || $in_body -eq 1 ]]; do
        if [[ $rest == *$'\n'* ]]; then
            line=${rest%%$'\n'*}
            rest=${rest#*$'\n'}
        else
            line=$rest
            rest=
        fi
        if [[ $in_body -eq 1 ]]; then
            if [[ -n "$strip" ]]; then
                while [[ "$line" == $'\t'* ]]; do
                    line=${line#?}
                done
            fi
            if [[ "$line" == "$delim" ]]; then
                if looks_like_force_push_fast "$body" && tail_has_shell "$decl_tail"; then
                    deny "heredoc-to-shell" "$text"
                fi
                in_body=0
                body=
                continue
            fi
            body+="$line"$'\n'
            [[ -n $rest || -n $line ]] || break
            continue
        fi
        if [[ "$line" == *'<<'* ]]; then
            # Rough parse: take text after the last << on the line.
            decl_tail=${line##*<<}
            strip=
            if [[ "$decl_tail" == -* ]]; then
                strip=-
                decl_tail=${decl_tail#-}
            fi
            while [[ "$decl_tail" == [[:space:]]* ]]; do
                decl_tail=${decl_tail#?}
            done
            delim=${decl_tail%%[[:space:]\;\|\&\(\)\<\>]*}
            delim=${delim//\'/}
            delim=${delim//\"/}
            [[ -n "$delim" ]] || continue
            decl_tail=${decl_tail#"$delim"}
            # Only worth scanning when a shell is on the declaration line.
            tail_has_shell "$decl_tail" || continue
            in_body=1
            body=
            continue
        fi
        [[ -n $rest ]] || break
    done
}

# Fail closed: if a heredoc body looks like a force push and a shell word
# appears on the same declaration line after << (e.g. cat <<EOF | … sh), deny
# even when the precise parse missed the pipe through a compound or quote edge
# case. Heredocs inside quotes are ignored. Shells only on later lines are left
# to the precise parser (writing a script file then running bash is not this
# bypass). Large inputs use a linear path — bash 3.2 char scans are O(n²).
backstop_heredoc_to_shell() {
    local text=$1
    local pos=0 n=${#text} c q delim body rest line strip decl_tail
    [[ "$text" == *'<<'* ]] || return 0
    if [[ $n -ge 8192 ]]; then
        backstop_heredoc_large "$text"
        return 0
    fi
    while [[ $pos -lt $n ]]; do
        c=${text:pos:1}
        # Skip quoted regions so eval '…<<…' and similar are not scanned.
        if [[ "$c" == \$ && "${text:pos+1:1}" == \' ]]; then
            pos=$((pos + 2))
            while [[ $pos -lt $n ]]; do
                c=${text:pos:1}
                if [[ "$c" == \\ ]]; then
                    pos=$((pos + 2))
                    continue
                fi
                [[ "$c" == \' ]] && break
                pos=$((pos + 1))
            done
            [[ $pos -lt $n ]] && pos=$((pos + 1))
            continue
        fi
        if [[ "$c" == \' || "$c" == \" ]]; then
            q=$c
            pos=$((pos + 1))
            while [[ $pos -lt $n ]]; do
                c=${text:pos:1}
                if [[ "$q" == \" && "$c" == \\ ]]; then
                    pos=$((pos + 2))
                    continue
                fi
                [[ "$c" == "$q" ]] && break
                pos=$((pos + 1))
            done
            [[ $pos -lt $n ]] && pos=$((pos + 1))
            continue
        fi
        if [[ "${text:pos:3}" == '<<<' ]]; then
            pos=$((pos + 3))
            continue
        fi
        if [[ "${text:pos:2}" == '<<' ]]; then
            pos=$((pos + 2))
            strip=
            [[ "${text:pos:1}" != '-' ]] || { strip=-; pos=$((pos + 1)); }
            while [[ $pos -lt $n ]] && [[ "${text:pos:1}" == [[:space:]] ]]; do
                pos=$((pos + 1))
            done
            delim=
            while [[ $pos -lt $n ]]; do
                c=${text:pos:1}
                case "$c" in
                    [[:space:]\;\|\&\(\)\<\>]) break ;;
                    \' | \") pos=$((pos + 1)); continue ;;
                    *) delim+=$c; pos=$((pos + 1)) ;;
                esac
            done
            [[ -n "$delim" ]] || continue
            # Remainder of the declaration line (e.g. `| sh` after <<EOF).
            decl_tail=
            while [[ $pos -lt $n ]] && [[ "${text:pos:1}" != $'\n' ]]; do
                decl_tail+=${text:pos:1}
                pos=$((pos + 1))
            done
            [[ $pos -lt $n ]] || break
            pos=$((pos + 1))
            body=
            while [[ $pos -lt $n ]]; do
                line=
                while [[ $pos -lt $n ]] && [[ "${text:pos:1}" != $'\n' ]]; do
                    line+=${text:pos:1}
                    pos=$((pos + 1))
                done
                [[ $pos -lt $n ]] && pos=$((pos + 1))
                rest=$line
                if [[ -n "$strip" ]]; then
                    while [[ "$rest" == $'\t'* ]]; do
                        rest=${rest#?}
                    done
                fi
                [[ "$rest" != "$delim" ]] || break
                body+=$line$'\n'
            done
            if looks_like_force_push "$body" && tail_has_shell "$decl_tail"; then
                deny "heredoc-to-shell" "$text"
            fi
            continue
        fi
        pos=$((pos + 1))
    done
}

scan_text "$cmd"
backstop_heredoc_to_shell "$cmd"

exit 0
