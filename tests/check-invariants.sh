#!/usr/bin/env bash
# Executable stand-in for the old shell/theme/branch bullets in CLAUDE.md.
#
# Enforces, on this tree:
#   - executable bash entrypoints use `set -euo pipefail`, or carry
#     `# invariant-waiver: strict-mode: <reason>` in the first 20 lines
#   - setup.sh, update.sh, lib/, tests/, and claude/ avoid bash 4 syntax
#     (macOS /bin/bash is 3.2; `bash -n` on bash 5 does not catch this)
#   - lib/dots-root.sh, marked shared with zsh, parses under bash and zsh
#   - the Catppuccin Mocha pins in starship, ghostty, and btop stay put
#   - a pull request head ref matches feat|fix|chore|docs + kebab-case
#
# Does not install a git hook. Refusing a commit on main is still a one-line
# instruction; this script only rejects `main` when --branch is passed or
# when GitHub sets GITHUB_HEAD_REF on a pull request.
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

errors=0

note() {
    printf 'not ok - %s\n' "$1" >&2
    errors=$((errors + 1))
}

branch_ok() {
    local rest
    case "$1" in
        feat/*|fix/*|chore/*|docs/*) ;;
        *) return 1 ;;
    esac
    rest=${1#*/}
    # Spell the alphabet out. On macOS bash 3.2 a range such as [a-z] follows
    # the locale collation and can include A-Z, so feat/Add-Duration would pass.
    # A here-string keeps grep -q out of a pipefail pipeline.
    LC_ALL=C grep -Eq \
        '^[abcdefghijklmnopqrstuvwxyz0123456789]+(-[abcdefghijklmnopqrstuvwxyz0123456789]+)*$' \
        <<< "$rest"
}

has_strict_mode() {
    awk 'NR <= 40 && $0 == "set -euo pipefail" { found = 1 } END { exit !found }' "$1"
}

has_strict_waiver() {
    awk 'NR <= 20 && index($0, "# invariant-waiver: strict-mode:") == 1 { found = 1 } END { exit !found }' "$1"
}

check_strict_file() {
    if has_strict_mode "$1" || has_strict_waiver "$1"; then
        return 0
    fi
    return 1
}

check_bash3_file() {
    if grep -qE '(^|[[:space:]])declare[[:space:]]+-A([[:space:]]|$)' "$1" \
        || grep -qE '(^|[[:space:]])(mapfile|readarray)([[:space:]]|$)' "$1" \
        || grep -qE '\$\{[^}]*(\^\^|,,)\}' "$1" \
        || grep -qE '(^|[[:space:]])[|][&]([[:space:]]|$)' "$1" \
        || grep -qE "(^|[[:space:]]);;?&([[:space:]]|$)" "$1" \
        || grep -qE '(^|[[:space:]])shopt[[:space:]]+-s[[:space:]]+globstar([[:space:]]|$)' "$1"; then
        return 1
    fi
    return 0
}

check_theme_tree() {
    local root=$1
    local ok=0
    if ! grep -F "palette = 'catppuccin_mocha'" "$root/starship/starship.toml" >/dev/null 2>&1 \
        || ! grep -F 'base = "#1e1e2e"' "$root/starship/starship.toml" >/dev/null 2>&1; then
        note "starship/starship.toml must keep the Catppuccin Mocha palette and base #1e1e2e"
        ok=1
    fi
    if ! grep -F 'theme = "Catppuccin Mocha"' "$root/ghostty/config" >/dev/null 2>&1; then
        note "ghostty/config must set theme = \"Catppuccin Mocha\""
        ok=1
    fi
    if ! grep -F 'theme[main_bg]="#1e1e2e"' "$root/btop/themes/catppuccin_mocha.theme" >/dev/null 2>&1; then
        note "btop Catppuccin Mocha theme must keep main_bg #1e1e2e"
        ok=1
    fi
    return "$ok"
}

lint_entrypoints() {
    local root=$1
    local file
    while IFS= read -r file; do
        [ -n "$file" ] || continue
        if [ -x "$file" ] && ! check_strict_file "$file"; then
            note "missing set -euo pipefail (or invariant-waiver) in ${file#"$root"/}"
        fi
    done < <(find "$root" -path '*/.git' -prune -o -type f -name '*.sh' -print)
}

lint_bash3() {
    local root=$1
    local file
    while IFS= read -r file; do
        [ -n "$file" ] || continue
        if ! check_bash3_file "$file"; then
            note "bash 4 syntax in ${file#"$root"/} (macOS bash is 3.2)"
        fi
        if ! bash -n "$file"; then
            note "bash -n failed for ${file#"$root"/}"
        fi
    done < <(find "$root/setup.sh" "$root/update.sh" "$root/lib" "$root/tests" "$root/claude" \
        -path '*/.git' -prune -o -type f -name '*.sh' -print 2>/dev/null)
}

lint_shared_zsh() {
    local root=$1
    local file header
    [ -f "$root/lib/dots-root.sh" ] || return 0
    file=$root/lib/dots-root.sh
    header=$(awk 'NR <= 30 { print }' "$file")
    case "$header" in
        *'Shared by bash'*zsh*) ;;
        *) return 0 ;;
    esac
    if ! command -v zsh >/dev/null 2>&1; then
        return 0
    fi
    if ! zsh -n "$file"; then
        note "zsh -n failed for lib/dots-root.sh"
    fi
}

lint_repo() {
    local root=$1
    lint_entrypoints "$root"
    lint_bash3 "$root"
    lint_shared_zsh "$root"
    check_theme_tree "$root" || true
}

self_test() {
    local tmp
    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' RETURN

    printf '%s\n' '#!/usr/bin/env bash' 'set -euo pipefail' 'echo ok' >"$tmp/good.sh"
    chmod +x "$tmp/good.sh"
    check_strict_file "$tmp/good.sh" || note "self-test: strict entrypoint was rejected"

    printf '%s\n' '#!/usr/bin/env bash' 'echo ok' >"$tmp/bad.sh"
    chmod +x "$tmp/bad.sh"
    if check_strict_file "$tmp/bad.sh"; then
        note "self-test: entrypoint without strict mode was accepted"
    fi

    printf '%s\n' '#!/usr/bin/env bash' '# invariant-waiver: strict-mode: status line must not crash' 'echo ok' >"$tmp/waived.sh"
    chmod +x "$tmp/waived.sh"
    check_strict_file "$tmp/waived.sh" || note "self-test: waiver was rejected"

    printf '%s\n' "declare -$(printf 'A') flags" >"$tmp/bash4.sh"
    if check_bash3_file "$tmp/bash4.sh"; then
        note "self-test: associative-array declaration was accepted"
    fi
    printf '%s\n' "ls $(printf '%s%s' '|' '&') cat" >"$tmp/pipe.sh"
    if check_bash3_file "$tmp/pipe.sh"; then
        note "self-test: pipe-and operator was accepted"
    fi
    # The fixture is a literal parameter expansion, not this script's.
    # shellcheck disable=SC2016
    printf '%s\n' 'cmd=${cmd//[;|&()`]/$'"'"'\n'"'"'}' >"$tmp/class.sh"
    check_bash3_file "$tmp/class.sh" || note "self-test: a character class was rejected"

    branch_ok 'feat/add-duration' || note "self-test: feat/add-duration rejected"
    branch_ok 'fix/stop-hook' || note "self-test: fix/stop-hook rejected"
    if branch_ok 'main'; then note "self-test: main accepted"; fi
    if branch_ok 'feat/Add-Duration'; then note "self-test: uppercase branch accepted"; fi
    if branch_ok 'feat/add_duration'; then note "self-test: underscore branch accepted"; fi
    if branch_ok 'cursor/add-duration'; then note "self-test: cursor/ prefix accepted"; fi
    if branch_ok 'feat/add--duration'; then note "self-test: double hyphen accepted"; fi
    if branch_ok 'feat/'; then note "self-test: empty slug accepted"; fi

    rm -rf "$tmp"
    trap - RETURN
}

self_test

lint_repo "$ROOT"

if [ "${GITHUB_EVENT_NAME:-}" = "pull_request" ] && [ -n "${GITHUB_HEAD_REF:-}" ]; then
    if ! branch_ok "$GITHUB_HEAD_REF"; then
        note "pull request branch '$GITHUB_HEAD_REF' must match feat|fix|chore|docs/<kebab-case>"
    fi
fi

if [ "${1:-}" = "--branch" ]; then
    if [ -z "${2:-}" ]; then
        note "--branch needs a name"
    elif ! branch_ok "$2"; then
        note "branch '$2' must match feat|fix|chore|docs/<kebab-case>"
    fi
fi

if [ "$errors" -ne 0 ]; then
    printf 'invariants: %s problem(s)\n' "$errors" >&2
    exit 1
fi

printf 'ok - invariants\n'
