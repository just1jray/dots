#!/usr/bin/env bash
set -euo pipefail

# Feeds Edit/MultiEdit/Write payloads through shellcheck.sh and asserts exit codes.
# Run: bash claude/hooks/tests/shellcheck.test.sh

hook="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/shellcheck.sh"
bash_bin=${BASH:-/bin/bash}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# Put a minimal .shellcheckrc in the temp root so host defaults don't leak in.
: >"$tmp/.shellcheckrc"

pass=0
fail=0

run_hook() {
    local payload=$1 path=${2:-$PATH}
    HOOK_RC=0
    HOOK_OUT=$(printf '%s' "$payload" | PATH="$path" "$bash_bin" "$hook" 2>&1) || HOOK_RC=$?
}

payload_for() {
    jq -n --arg t "$1" --arg f "$2" '{tool_name: $t, tool_input: {file_path: $f}}'
}

check_rc() {
    local expected=$1 label=$2
    if [[ "$HOOK_RC" -eq "$expected" ]]; then
        pass=$((pass + 1))
        printf 'ok    rc=%-2d %s\n' "$HOOK_RC" "$label"
    else
        fail=$((fail + 1))
        printf 'FAIL  rc=%-2d %s (expected %d, output: %s)\n' "$HOOK_RC" "$label" "$expected" "$HOOK_OUT"
    fi
}

check_contains() {
    local needle=$1 label=$2
    if [[ "$HOOK_OUT" == *"$needle"* ]]; then
        pass=$((pass + 1))
        printf 'ok    msg   %s\n' "$label"
    else
        fail=$((fail + 1))
        printf 'FAIL  msg   %s (missing %s in: %s)\n' "$label" "$needle" "$HOOK_OUT"
    fi
}

# Clean and broken .sh / .bash files.
printf '#!/usr/bin/env bash\necho "ok"\n' >"$tmp/clean.sh"
printf '#!/usr/bin/env bash\nunused=1\necho $1\n' >"$tmp/broken.sh"
printf '#!/usr/bin/env bash\nunused=1\n' >"$tmp/broken.bash"

for tool in Edit MultiEdit Write; do
    run_hook "$(payload_for "$tool" "$tmp/clean.sh")"
    check_rc 0 "$tool on clean .sh"

    run_hook "$(payload_for "$tool" "$tmp/broken.sh")"
    check_rc 2 "$tool on broken .sh"
    check_contains "shellcheck found issues" "$tool reports issues on stderr"
done

run_hook "$(payload_for Edit "$tmp/broken.bash")"
check_rc 2 "Edit on broken .bash"

# Non-edit tools must be ignored even on a broken script.
for tool in Read Bash Grep; do
    run_hook "$(payload_for "$tool" "$tmp/broken.sh")"
    check_rc 0 "$tool is ignored"
done

# Shell dotfiles without a shebang get the right -s dialect (no SC2148).
mkdir -p "$tmp/dot-clean" "$tmp/dot-broken"
printf 'export FOO="bar"\n' >"$tmp/dot-clean/.bashrc"
printf 'export FOO="bar"\n' >"$tmp/dot-clean/.profile"
printf 'export FOO="bar"\n' >"$tmp/dot-clean/.kshrc"
printf 'unused=1\n' >"$tmp/dot-broken/.bashrc"
printf 'unused=1\n' >"$tmp/dot-broken/.profile"
printf 'unused=1\n' >"$tmp/dot-broken/.kshrc"

for dot in .bashrc .profile .kshrc; do
    run_hook "$(payload_for Edit "$tmp/dot-clean/$dot")"
    check_rc 0 "clean $dot without shebang passes"

    run_hook "$(payload_for Edit "$tmp/dot-broken/$dot")"
    check_rc 2 "broken $dot without shebang fails"
done

# Extensionless scripts are selected by shebang.
for sh_name in bash sh dash ksh; do
    printf '#!/usr/bin/env %s\necho "ok"\n' "$sh_name" >"$tmp/clean-$sh_name"
    printf '#!/usr/bin/env %s\nunused=1\n' "$sh_name" >"$tmp/broken-$sh_name"

    run_hook "$(payload_for Write "$tmp/clean-$sh_name")"
    check_rc 0 "extensionless clean $sh_name shebang"

    run_hook "$(payload_for Write "$tmp/broken-$sh_name")"
    check_rc 2 "extensionless broken $sh_name shebang"
done

# Unsupported shebangs and non-shell files are skipped.
printf '#!/usr/bin/env zsh\nunused=1\n' >"$tmp/script-zsh"
printf '#!/usr/bin/env python3\nunused = 1\n' >"$tmp/script-py"
printf 'plain text, not a script\n' >"$tmp/no-shebang"
printf 'unused=1\n' >"$tmp/notes.txt"

for skip_file in script-zsh script-py no-shebang notes.txt; do
    run_hook "$(payload_for Edit "$tmp/$skip_file")"
    check_rc 0 "skip $skip_file"
done

# A relative filename starting with '-' must not be parsed as a shellcheck option.
printf '#!/usr/bin/env bash\nunused=1\n' >"$tmp/-leading-dash.sh"
old_pwd=$PWD
cd "$tmp"
run_hook "$(payload_for Edit "-leading-dash.sh")"
cd "$old_pwd"
check_rc 2 "leading-dash filename is linted, not treated as an option"
check_contains "SC2034" "leading-dash filename reports real shellcheck code"

# Graceful exits on missing file, empty/invalid JSON, missing jq, missing shellcheck.
run_hook "$(payload_for Edit "$tmp/does-not-exist.sh")"
check_rc 0 "nonexistent file is ignored"

run_hook '{not json'
check_rc 0 "invalid JSON exits 0"

run_hook '{}'
check_rc 0 "empty object exits 0"

only_cat="$tmp/only-cat"
mkdir -p "$only_cat"
ln -s "$(command -v cat)" "$only_cat/cat"
run_hook "$(payload_for Edit "$tmp/broken.sh")" "$only_cat"
check_rc 0 "missing jq and shellcheck exits 0"

only_jq="$tmp/only-jq"
mkdir -p "$only_jq"
ln -s "$(command -v cat)" "$only_jq/cat"
ln -s "$(command -v jq)" "$only_jq/jq"
run_hook "$(payload_for Edit "$tmp/broken.sh")" "$only_jq"
check_rc 0 "missing shellcheck exits 0"

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[[ $fail -eq 0 ]]
