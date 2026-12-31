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

# Show which bash is running the hook (suite is also launched under BASH=…).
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
run allow 'echo hi # git push -f'
run allow 'git push # -f'
run allow 'grep -r "git push -f" .'
run allow 'gh pr create --body "Use git push; never git push --force" && git push'
run allow 'git push > -f'
run allow 'git push origin main; test -f x'
run allow 'sudo -u git push -f'
run allow 'bash push.sh -f'
run allow 'git push 2>&1 origin main'
run allow 'git push >|log origin main'
run allow $'cat <<EOF | sh\nhello\nEOF'
run allow $'cat <<EOF | bash\necho hi\nEOF'

# Heredoc force push fed to a shell — Guard rounds 1–9 (and |&).
# pipe_amp is split so bash 3.2 / ShellCheck do not see a |& token.
pipe_amp='|''&'
for op in '|' "$pipe_amp"; do
    run deny "cat <<EOF $op sh"$'\ngit push --force\nEOF'
    run deny "cat <<'EOF' $op bash"$'\ngit push --force\nEOF'
    run deny "cat <<-EOF $op sh"$'\n\tgit push --force\n\tEOF'
    run deny "cat <<EOF $op /bin/sh"$'\ngit push --force\nEOF'
    run deny "cat <<EOF $op command sh"$'\ngit push --force\nEOF'
    run deny "cat <<EOF $op env bash"$'\ngit push --force\nEOF'
    run deny "cat <<EOF $op bash -s"$'\ngit push --force\nEOF'
    run deny "cat <<EOF $op if true; then sh; fi"$'\ngit push --force\nEOF'
    run deny "cat <<EOF $op if true; then if true; then :; fi; sh; fi"$'\ngit push --force\nEOF'
    run deny "cat <<EOF $op if true; then ( : ); sh; fi"$'\ngit push --force\nEOF'
    run deny "cat <<EOF $op while true; do sh; break; done"$'\ngit push --force\nEOF'
    run deny "cat <<EOF $op for x in a; do sh; done"$'\ngit push --force\nEOF'
    run deny "cat <<EOF $op until false; do sh; break; done"$'\ngit push --force\nEOF'
    run deny "cat <<EOF $op select x in a; do bash; break; done"$'\ngit push --force\nEOF'
    run deny "cat <<EOF $op case x in x) sh ;; esac"$'\ngit push --force\nEOF'
    run deny "cat <<EOF $op case x in (x) sh;; esac"$'\ngit push --force\nEOF'
    run deny "cat <<EOF $op case fi in fi|done|esac) sh;; esac"$'\ngit push --force\nEOF'
    run deny "cat <<EOF $op case x in x) :;; esac $op git push --force"$'\nhi\nEOF'
    run deny "cat <<EOF $op while true; do :; break; done $op git push --force"$'\nhi\nEOF'
    run deny "cat <<EOF $op if true; then :; fi $op git push --force"$'\nhi\nEOF'
    run deny "cat <<EOF $op { :; } $op git push --force"$'\nhi\nEOF'
    run deny "cat <<EOF $op ( : ) $op git push --force"$'\nhi\nEOF'
    run deny "cat <<EOF $op if true; then 'fi'; sh; fi"$'\ngit push --force\nEOF'
    run deny "cat <<EOF $op if true; then 'esac'; sh; fi"$'\ngit push --force\nEOF'
    run deny "cat <<'EOF' $op select x in a; do bash; break; done"$'\n1\ngit push 2>&1 -f\nEOF'
    run deny "cat <<EOF $op if true; then sh; fi"$'\necho ok; git push --force\nEOF'
    run deny "cat <<EOF $op sh"$'\ntrue && git push -f\nEOF'
    run deny "cat >f <<EOF $op bash"$'\ngit push --force\nEOF'
done

# Compound / function / coproc / time heredoc consumers (main denies these).
run deny $'{ bash; } <<EOF\ngit push --force\nEOF'
run deny $'f() { sh; } <<EOF\ngit push --force\nEOF'
run deny $'function f { bash; } <<EOF\ngit push --force\nEOF'
run deny $'( bash ) <<EOF\ngit push --force\nEOF'
run deny $'while false; do bash; done <<EOF\ngit push --force\nEOF'
run deny $'until false; do bash; done <<EOF\ngit push --force\nEOF'
run deny $'for x in a; do bash; done <<EOF\ngit push --force\nEOF'
run deny $'time -p bash <<EOF\ngit push --force\nEOF'
run deny $'coproc bash <<EOF\ngit push --force\nEOF'
run deny $'bash <<EOF; true\ngit push --force\nEOF'
run deny $'bash <<EOF | cat\ngit push --force\nEOF'
run deny $'bash <<EOF && echo done\ngit push --force\nEOF'
run deny $'cat >f <<EOF && bash f\ngit push origin "+main"\nEOF'
run deny $'cat >f <<EOF; sh f\ngit push --force\nEOF'
run deny $'cat >f <<EOF || bash f\ngit push -f\nEOF'
run deny $'cat <<EOF | sh\ngit push --force-with-lease\nEOF'
run deny $'cat <<EOF | sh\ngit push --force-if-includes\nEOF'
run deny $'cat <<EOF | sh\ngit push origin +main\nEOF'
run deny $'cat <<EOF | sh\ngit push origin "+main"\nEOF'

# Large heredoc bodies must stay well under the 10s hook timeout on bash 3.2.
# Use --rawfile so a 512KB body never hits ARG_MAX.
for kb in 32 128 512; do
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
    [[ $SECONDS -lt 2 ]] || got="$got after ${SECONDS}s"
    check deny "after ${kb}KB heredoc body (${SECONDS}s)" "$got"
done

# Many short lines (~90KB) instead of one huge line.
short_file=$(mktemp)
{
    printf 'cat <<EOF | sh\ngit push --force\n'
    # shellcheck disable=SC2034
    for i in $(seq 1 3000); do printf 'line %s push note\n' "$i"; done
    printf 'EOF\n'
} >"$short_file"
SECONDS=0
payload=$(jq -n --rawfile c "$short_file" '{tool_name:"Bash",tool_input:{command:$c}}')
got=$(verdict "$payload")
rm -f "$short_file"
[[ $SECONDS -lt 2 ]] || got="$got after ${SECONDS}s"
check deny "after ~90KB of short lines (${SECONDS}s)" "$got"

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

# Fail-closed paths: invalid JSON, cut-off payloads, and jq missing from PATH.
check deny 'invalid JSON with force push' "$(verdict '{not json git push -f')"
check allow 'invalid JSON without push' "$(verdict '{not json ls -la')"
force_payload=$(bash_payload 'git push -f')
check deny 'cut-off JSON with force push' "$(verdict "${force_payload:0:$((${#force_payload} - 2))}")"

nojq=$(mktemp -d)
trap 'rm -rf "$nojq"' EXIT
ln -s "$(command -v cat)" "$nojq/cat"
check deny 'no jq: git push -f' "$(verdict "$(bash_payload 'git push -f')" "$nojq")"
check deny 'no jq: git push origin +main' "$(verdict "$(bash_payload 'git push origin +main')" "$nojq")"
check allow 'no jq: git status' "$(verdict "$(bash_payload 'git status')" "$nojq")"
check allow 'no jq: git push origin main' "$(verdict "$(bash_payload 'git push origin main')" "$nojq")"

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[[ $fail -eq 0 ]]
