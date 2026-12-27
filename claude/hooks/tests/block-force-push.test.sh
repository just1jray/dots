#!/usr/bin/env bash
set -euo pipefail

# Feeds commands through block-force-push.sh and asserts allow/deny.
# Run: bash claude/hooks/tests/block-force-push.test.sh

hook="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/block-force-push.sh"
bash_bin=${BASH:-/bin/bash}
pass=0
fail=0

# Prints "deny" or "allow" for a raw stdin payload, with an optional PATH override.
verdict() {
    local payload=$1 path=${2:-$PATH} out rc=0
    out=$(printf '%s' "$payload" | PATH="$path" "$bash_bin" "$hook" 2>&1) || rc=$?
    if [[ $rc -eq 2 ]] || [[ "$out" == *'"permissionDecision": "deny"'* ]]; then
        printf 'deny'
    elif [[ $rc -eq 0 ]]; then
        printf 'allow'
    else
        printf 'error(%s)' "$rc"
    fi
}

check() {
    local expected=$1 label=$2 got=$3
    if [[ "$got" == "$expected" ]]; then
        pass=$((pass + 1))
        printf 'ok    %-5s %s\n' "$got" "$label"
    else
        fail=$((fail + 1))
        printf 'FAIL  %-5s %s (expected %s)\n' "$got" "$label" "$expected"
    fi
}

bash_payload() {
    jq -n --arg c "$1" '{tool_name: "Bash", tool_input: {command: $c}}'
}

run() {
    check "$1" "$2" "$(verdict "$(bash_payload "$2")")"
}

# Run a copy of the hook that prints the version of the bash executing it.
version_dir=$(mktemp -d)
{
    printf '%s\n' '#!/usr/bin/env bash' 'printf "hook BASH_VERSION=%s\n" "$BASH_VERSION" >&2'
    tail -n +2 "$hook"
} >"$version_dir/block-force-push.sh"
printf '%s\n' "$("$bash_bin" "$version_dir/block-force-push.sh" </dev/null 2>&1)"
rm -rf "$version_dir"

run deny 'git push -f'
run deny 'git push --force'
run deny 'git push origin main --force'
run deny 'git push -uf origin main'
run deny 'git push -fu origin main'
run deny 'git push --force=true'
run deny 'git -C dir push -f'
run deny 'git -c k=v push -f'
run deny 'GIT_TRACE=1 git push -f'
run deny 'command git push -f'
run deny 'env git push -f'
run deny $'git status\ngit push -f'
run deny 'git push -f&&echo done'
run deny 'git push --force-with-lease'
run deny 'git push --force-if-includes'
run deny 'git push origin +main'
run deny 'git push origin +HEAD:main'
run deny 'git push "+main"'
run deny 'git push --mirror'
run deny '/usr/bin/git push -f'
run deny 'sh -c "git push -f"'
run deny "bash -c 'git push --force'"
run deny 'git push "-f"'
run deny "git push '--force'"
run deny $'git push \\\n  --force'
run deny 'echo hi; git push origin main -f'

# Shell keywords and grouping before git.
run deny 'if true; then git push -f; fi'
run deny 'if git push -f; then echo pushed; fi'
run deny 'if true; then :; else git push -f; fi'
run deny 'while git push -f; do :; done'
run deny 'for b in a b; do git push -f origin $b; done'
run deny '{ git push -f; }'
run deny '(git push -f)'
run deny '! git push --force'
run deny 'f() { git push -f; }; f'
run deny 'function f { git push -f; }; f'
run deny 'case $x in a) git push -f ;; esac'

# Quoted words stay one word.
run deny 'git -C "/tmp/my repo" push --force'
run deny 'GIT_SSH_COMMAND="ssh -i key" git push --force'
run deny 'git commit -m "it; works" && git push --force'
run deny "git commit -m \$'it\\'s done' && git push --force"
run deny $'echo "a\nb"; git push -f'
run deny 'git push \--force'

# Wrapper options that take a value.
run deny 'sudo -u bob git push -f'
run deny 'sudo -nu bob git push -f'
run deny 'sudo --user bob git push -f'
run deny 'sudo -ubob git push -f'
run deny 'timeout -s KILL 10 git push -f'
run deny 'timeout --signal=KILL 1.5m git push -f'
run deny 'env -u GIT_DIR git push -f'
run deny 'env -i PATH=/bin git push -f'
run deny 'env -S "git push -f"'
run deny 'nice -n 5 git push -f'
run deny 'echo main | xargs -n 1 git push -f origin'
run deny 'time -p git push -f'
run deny 'sudo -- git push -f'

# Text that a shell does run.
run deny 'bash -eo pipefail -c "cd x; git push -f"'
run deny 'eval "git push -f"'
run deny 'echo "$(git push -f)"'
run deny 'echo `git push -f`'
run deny 'diff <(git push -f) x'
run deny $'bash <<EOF\ngit push --force\nEOF'
run deny $'cat <<\'EOF\' | sh\ngit push --force\nEOF'
run deny $'cat <<EOF\nnotes\nEOF\ngit push --force'
run deny $'cat <<-EOF\n\tnotes\n\tEOF\ngit push --force'

# Redirections are not arguments.
run deny '2>/dev/null git push -f'
run deny 'git push 2>&1 -f'
run deny 'git push &>log -f'
run deny 'cat <<<x; git push -f'
run deny $'echo $((1 << 2))\ngit push -f'

run allow 'git push'
run allow 'git push origin main'
run allow 'git push -u origin feat/x'
run allow 'git push && rm -f junk'
run allow 'git log --grep push -f'
run allow 'git stash push -f'
run allow 'git commit -m "make push work with -f flag"'
run allow 'echo git push -f'
run allow 'ls -la'
run allow 'git fetch --force'

# Mentions of a force push that do not run one.
run allow 'git commit -m "never run; git push --force"'
run allow "git commit -m 'docs: explain (git push -f)'"
run allow $'git commit -m "subject\n\ngit push --force is blocked"'
run allow $'git commit -m "$(cat <<\'EOF\'\nsubject\n\ngit push --force isn\'t allowed\nEOF\n)"'
run allow $'cat > notes.md <<EOF\ngit push --force\nEOF'
run allow $'bash -c \'git status\'; cat > notes.md <<EOF\ngit push --force\nEOF'
# A heredoc on a shell is the script, even when ; | && or & follow on the line.
run deny $'bash <<EOF; true\ngit push --force\nEOF'
run deny $'bash <<EOF | cat\ngit push --force\nEOF'
run deny $'bash <<EOF && echo done\ngit push --force\nEOF'
run deny $'sh <<EOF & echo done\ngit push --force\nEOF'
run deny $'bash -s <<EOF; git status\ngit push --force\nEOF'
# |& is a pipe too; the trailing & must not clear pipe_chain. Build the
# operator at runtime so the bash-4 invariants scan does not see a literal |&.
pipe_amp='|''&'
run deny "cat <<EOF ${pipe_amp} sh"$'\ngit push --force\nEOF'
run deny "cat <<EOF ${pipe_amp} bash"$'\ngit push --force\nEOF'
run deny "cat <<'EOF' ${pipe_amp} sh"$'\ngit push --force\nEOF'
run deny "cat <<-EOF ${pipe_amp} sh"$'\n\tgit push --force\n\tEOF'
run deny "cat <<EOF ${pipe_amp} /bin/sh"$'\ngit push --force\nEOF'
run deny "cat <<EOF ${pipe_amp} command sh"$'\ngit push --force\nEOF'
run deny "cat <<EOF ${pipe_amp} env sh"$'\ngit push --force\nEOF'
run deny "cat <<EOF ${pipe_amp} bash -s"$'\ngit push --force\nEOF'
# A piped compound keeps the pipe through ; and ) until fi/done/esac.
run deny $'cat <<EOF | if true; then sh; fi\ngit push --force\nEOF'
run deny $'cat <<EOF | if true; then :; else sh; fi\ngit push --force\nEOF'
run deny $'cat <<EOF | while true; do sh; break; done\ngit push --force\nEOF'
run deny $'cat <<EOF | for x in a; do sh; done\ngit push --force\nEOF'
run deny $'cat <<EOF | until false; do sh; break; done\ngit push --force\nEOF'
run deny $'cat <<EOF | case x in x) sh ;; esac\ngit push --force\nEOF'
run deny "cat <<EOF ${pipe_amp} if true; then sh; fi"$'\ngit push --force\nEOF'
run deny "cat <<EOF ${pipe_amp} if true; then :; else sh; fi"$'\ngit push --force\nEOF'
run deny "cat <<EOF ${pipe_amp} while true; do sh; break; done"$'\ngit push --force\nEOF'
run deny "cat <<EOF ${pipe_amp} for x in a; do sh; done"$'\ngit push --force\nEOF'
run deny "cat <<EOF ${pipe_amp} until false; do sh; break; done"$'\ngit push --force\nEOF'
run deny "cat <<EOF ${pipe_amp} case x in x) sh ;; esac"$'\ngit push --force\nEOF'
run allow 'git push origin main'
run allow 'git push -u origin feat'

# Redirects that stay attached to git push; the force flag is a later argument.
push_redirects=('2>&1' '>&2' '&>/dev/null' '&>>log' '>|log' '>>log' '2>>log' '<&0' '<>file')
force_flags=('-f' '--force' '+main')

heredoc_bodies=(
    $'git push --force'
    $'echo ok; git push --force'
    $'true && git push -f'
)

for op in '|' "$pipe_amp"; do
    for compound in \
        'if true; then if true; then :; fi; sh; fi' \
        'if true; then if true; then :; else :; fi; sh; fi' \
        'while true; do if true; then :; fi; sh; break; done' \
        '{ if true; then :; fi; sh; }' \
        '{ :; sh; }' \
        'case x in (x) sh;; esac' \
        'if true; then ( : ); sh; fi' \
        'case fi in fi|done|esac) sh;; esac' \
        "if true; then 'fi'; sh; fi" \
        "if true; then 'esac'; sh; fi" \
        "case x in x) 'fi'; sh;; esac" \
        'select x in a; do bash; break; done'
    do
        for body in "${heredoc_bodies[@]}"; do
            run deny "cat <<EOF $op $compound"$'\n'"$body"$'\nEOF'
        done
    done
done

# Redirect operators before a force flag must still deny (backstop + precise).
for op in '|' "$pipe_amp"; do
    for wrap in \
        'select x in a; do bash; break; done' \
        'if true; then sh; fi'
    do
        for redir in "${push_redirects[@]}"; do
            for flag in "${force_flags[@]}"; do
                run deny "cat <<'EOF' $op $wrap"$'\n'"git push $redir $flag"$'\nEOF'
            done
        done
    done
done

# A heredoc without a force-push, even when piped into a shell, still allows.
run allow $'cat <<EOF | sh\nhello\nEOF'
run allow "cat <<EOF ${pipe_amp} bash"$'\necho hi\nEOF'
run allow $'cat <<EOF | sh\necho ok; echo hi\nEOF'
run allow $'cat <<EOF | sh\ngit push 2>&1 origin main\nEOF'
run allow $'cat <<EOF | sh\ngit push >|log origin main\nEOF'
run allow 'git push 2>&1 origin main'
run allow 'git push >|log origin main'

# GEN is $2 wrapped in compound form $1.
wrap_compound() {
    local inner=$2
    case "$1" in
        if) GEN="if true; then :; $inner; fi" ;;
        while) GEN="while true; do :; $inner; break; done" ;;
        until) GEN="until false; do :; $inner; break; done" ;;
        for) GEN="for x in a; do :; $inner; done" ;;
        select) GEN="select x in a; do :; $inner; break; done" ;;
        case) GEN="case x in x) :; $inner ;; esac" ;;
        case-paren) GEN="case x in (x) :; $inner ;; esac" ;;
        brace) GEN="{ :; $inner; }" ;;
        subshell) GEN="( :; $inner )" ;;
        quoted-fi) GEN="if true; then 'fi'; $inner; fi" ;;
        case-keywords) GEN="case fi in fi|done|esac) :; $inner ;; esac" ;;
        # Nested ( … ) inside a compound must not clear the outer pipe.
        if-paren) GEN="if true; then ( : ); $inner; fi" ;;
        # Nested compounds that start after then/else/do/{.
        then-if) GEN="if true; then if true; then :; fi; $inner; fi" ;;
        else-if) GEN="if false; then :; else if true; then :; fi; $inner; fi" ;;
        do-if) GEN="while true; do if true; then :; fi; $inner; break; done" ;;
        brace-if) GEN="{ if true; then :; fi; $inner; }" ;;
    esac
}

compound_forms=(if while until for select case case-paren brace subshell quoted-fi case-keywords if-paren then-if else-if do-if brace-if)
piped_shells=(sh bash 'bash -s')
generated=0

# Builds a force-push heredoc body, sometimes with a redirect before the flag.
make_force_body() {
    local n=$1 redir flag
    case $((n % 5)) in
        0) GEN=$'git push --force' ;;
        1) GEN=$'echo ok; git push --force' ;;
        2) GEN=$'true && git push -f' ;;
        3)
            redir=${push_redirects[$((n % ${#push_redirects[@]}))]}
            flag=${force_flags[$((n % ${#force_flags[@]}))]}
            GEN="git push $redir $flag"
            ;;
        *)
            redir=${push_redirects[$(((n + 3) % ${#push_redirects[@]}))]}
            flag=${force_flags[$(((n + 1) % ${#force_flags[@]}))]}
            GEN="echo ok; git push $redir $flag"
            ;;
    esac
}

# Builds a chain of the given forms around a shell, alternating between putting
# the shell in the innermost block and putting it after that block closes.
check_compound_chain() {
    local shell=$1 op=$2 placement=$3
    shift 3
    local forms=("$@") n=$# j body hbody
    if [[ $placement -eq 1 ]] && [[ $n -gt 1 ]]; then
        wrap_compound "${forms[$((n - 1))]}" ':'
        body="$GEN; $shell"
        n=$((n - 1))
    else
        body=$shell
    fi
    for ((j = n - 1; j >= 0; j--)); do
        wrap_compound "${forms[$j]}" "$body"
        body=$GEN
    done
    make_force_body "$generated"
    hbody=$GEN
    generated=$((generated + 1))
    run deny "cat <<EOF $op $body"$'\n'"$hbody"$'\nEOF'
}

# Depth 1: every form with every pipe and every shell.
for op in '|' "$pipe_amp"; do
    for shell in "${piped_shells[@]}"; do
        for outer in "${compound_forms[@]}"; do
            check_compound_chain "$shell" "$op" 0 "$outer"
        done
    done
done

# Depths 2 and 3: every pair of outer and inner forms, with both pipes.
# At depth 3 the middle form varies across the pairs.
count=${#compound_forms[@]}
for depth in 2 3; do
    for op in '|' "$pipe_amp"; do
        for ((a = 0; a < count; a++)); do
            for ((b = 0; b < count; b++)); do
                shell=${piped_shells[$(((a + b) % 3))]}
                placement=$(((a + b) % 2))
                if [[ $depth -eq 2 ]]; then
                    check_compound_chain "$shell" "$op" "$placement" \
                        "${compound_forms[$a]}" "${compound_forms[$b]}"
                else
                    check_compound_chain "$shell" "$op" "$placement" \
                        "${compound_forms[$a]}" "${compound_forms[$(((a + 2 * b) % count))]}" \
                        "${compound_forms[$b]}"
                fi
            done
        done
    done
done
printf 'generated %d piped compound cases\n' "$generated"

# Heredoc attached to a compound/function that already ran a shell.
for form in \
    '{ bash; }' \
    'f() { sh; }' \
    '( bash )' \
    'while false; do bash; done' \
    'until false; do bash; done' \
    'for x in a; do bash; done'
do
    run deny "$form <<EOF"$'\ngit push --force\nEOF'
    run deny "$form <<EOF"$'\ngit push origin "+main"\nEOF'
done

# Pipe after a compound closer (including esac while case_pattern is live).
for op in '|' "$pipe_amp"; do
    for closer in \
        'case x in x) :;; esac' \
        'while true; do :; break; done' \
        'if true; then :; fi' \
        '{ :; }' \
        '( : )'
    do
        run deny "cat <<EOF $op $closer $op git push --force"$'\nhi\nEOF'
        run deny "$closer $op git push --force"
    done
done

# Shell after the heredoc on the same line with non-pipe separators.
for sep in '&&' ';' '||'; do
    run deny "cat >f <<EOF $sep bash f"$'\ngit push --force\nEOF'
    run deny "cat >f <<EOF $sep bash f"$'\ngit push origin "+main"\nEOF'
done

# Large heredoc bodies must stay under the 10s hook timeout on bash 3.2.
# Build the JSON via --rawfile so a 128KB body never hits ARG_MAX on argv.
for kb in 32 128; do
    body_file=$(mktemp)
    {
        printf 'cat <<EOF | sh\ngit push --force\n'
        dd if=/dev/zero bs=1024 count="$kb" 2>/dev/null | tr '\0' x
        printf '\nEOF\n'
    } >"$body_file"
    SECONDS=0
    payload=$(jq -n --rawfile c "$body_file" '{tool_name:"Bash",tool_input:{command:$c}}')
    got=$(verdict "$payload")
    rm -f "$body_file"
    [[ $SECONDS -lt 5 ]] || got="$got after ${SECONDS}s"
    check deny "after ${kb}KB heredoc body (${SECONDS}s)" "$got"
done

run allow 'echo hi # git push -f'
run allow 'git push # -f'
run allow 'grep -r "git push -f" .'
run allow 'gh pr create --body "Use git push; never git push --force" && git push'
run allow 'git push > -f'
run allow 'git push origin main; test -f x'
run allow 'sudo -u git push -f'
run allow 'bash push.sh -f'

# The hook has 10 seconds before Claude Code gives up on it. This takes well
# under one, and took forty when every character was read on its own.
long=$(printf 'a long message about a push %.0s' {1..2000})
SECONDS=0
got=$(verdict "$(bash_payload "git commit -m '$long'; git commit -m \"$long\"; git push --force")")
[[ $SECONDS -lt 10 ]] || got="$got after ${SECONDS}s"
check deny 'after two very long commit messages' "$got"

# The same limit for long commands made of many short pieces.
many() {
    printf "$1%.0s" {1..4000}
}
for long in "$(many 'echo push\n')" "$(many 'echo "a" push; ')" "# $(many 'push a b c ')" \
    "cat >f <<EOF"$'\n'"$(many "it's a push\\n")"$'\n'EOF; do
    SECONDS=0
    got=$(verdict "$(bash_payload "$long"$'\n''git push --force')")
    [[ $SECONDS -lt 10 ]] || got="$got after ${SECONDS}s"
    check deny "after ${#long} characters starting ${long:0:12}" "$got"
done

# The hook reads long text in pieces. Quotes, escapes, and heredocs that cross
# from one piece to the next must not change the verdict.
for pad in 440 460 470 480 490 500 510; do
    long=$(printf '%*s' "$pad" '' | tr ' ' x)
    run deny "echo '$long' \"it's\" \$'it\\'s'; git push --force"
    run allow "echo '$long; git push --force' \"$long; git push --force\""
    run deny "cat <<EOF"$'\n'"$long"$'\n'"EOF"$'\n'"git push --force"
    run allow "cat <<EOF"$'\n'"$long EOF"$'\n'"git push --force"$'\n'"EOF"
done

check allow 'non-Bash tool' "$(verdict '{"tool_name":"Edit","tool_input":{"file_path":"x"}}')"
check allow 'empty command' "$(verdict '{"tool_name":"Bash","tool_input":{}}')"

# Fail-closed paths: invalid JSON, and jq missing from PATH.
check deny 'invalid JSON with force push' "$(verdict '{not json git push -f')"
check allow 'invalid JSON without push' "$(verdict '{not json ls -la')"

nojq=$(mktemp -d)
trap 'rm -rf "$nojq"' EXIT
ln -s "$(command -v cat)" "$nojq/cat"
check deny 'no jq: git push -f' "$(verdict "$(bash_payload 'git push -f')" "$nojq")"
check deny 'no jq: git push origin +main' "$(verdict "$(bash_payload 'git push origin +main')" "$nojq")"
check allow 'no jq: git status' "$(verdict "$(bash_payload 'git status')" "$nojq")"
check allow 'no jq: git push origin main' "$(verdict "$(bash_payload 'git push origin main')" "$nojq")"

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[[ $fail -eq 0 ]]
