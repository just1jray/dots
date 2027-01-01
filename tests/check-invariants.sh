#!/usr/bin/env bash
# Checks the shell rules that ShellCheck and the regression suites do not:
#   - executable scripts use `set -euo pipefail`, or say why not with
#     `# invariant-waiver: strict-mode: <reason>` in the first 20 lines
#   - no script uses bash 4 syntax. macOS /bin/bash is 3.2, and `bash -n` on
#     bash 5 does not catch this
#   - every script parses, and lib/dots-root.sh, shared with zsh, parses there too
#   - tmux/tmux.conf guards optional Catppuccin loading and loads cleanly
#     without Catppuccin installed (and runs it when present)
#   - tracked theme files stay on Catppuccin Mocha
#
# Run: bash tests/check-invariants.sh
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

errors=0

note() {
    printf 'not ok - %s\n' "$1" >&2
    errors=$((errors + 1))
}

# Extended regular expressions, one per line.
IFS= read -r -d '' BASH4_PATTERNS <<'EOF' || true
(^|[^[:alnum:]_-])(declare|local|typeset)[[:space:]]+(-[[:alpha:]]+[[:space:]]+)*-[[:alpha:]]*[Agn]
(^|[^[:alnum:]_-])(mapfile|readarray)([[:space:]]|$)
\$\{([[:alpha:]_][[:alnum:]_]*|[0-9@*]+)(\[[^]]*\])?[,^]
(^|[^];[|&\"'])[|]&([^&]|$)
;&([[:space:]]|$)
(^|[[:space:]])shopt[[:space:]]+-s[[:space:]]+globstar
EOF
# A trailing newline would be an empty pattern, which matches every line.
BASH4_PATTERNS=${BASH4_PATTERNS%$'\n'}

has_strict_mode() {
    awk '
        NR <= 40 && $0 == "set -euo pipefail" { found = 1 }
        NR <= 20 && /^# invariant-waiver: strict-mode: ./ { found = 1 }
        END { exit !found }
    ' "$1"
}

# Prints the lines that need bash 4, leaving out comments.
bash4_lines() {
    awk '!/^[[:space:]]*#/ { print NR ": " $0 }' "$1" | grep -E "$BASH4_PATTERNS" || true
}

# Prints nothing when $1 contains the fixed string $2.
missing_fixed() {
    local file="$1" needle="$2"
    if [ ! -f "$file" ]; then
        printf 'missing file\n'
        return 0
    fi
    grep -Fq -- "$needle" "$file" || printf 'missing %s\n' "$needle"
}

has_unguarded_catppuccin_run() {
    awk '
        /^[[:space:]]*#/ { next }
        /^[[:space:]]*(run|run-shell)[[:space:]].*catppuccin\.tmux/ { found = 1 }
        END { exit !found }
    ' "$1"
}

check_tmux_conf() {
    local conf="$ROOT/tmux/tmux.conf"
    if has_unguarded_catppuccin_run "$conf"; then
        note "tmux/tmux.conf: catppuccin.tmux load must be guarded"
    fi
    if ! grep -Fq 'if "test -f ~/.tmux/plugins/tmux/catppuccin.tmux"' "$conf"; then
        note "tmux/tmux.conf: missing test -f guard for catppuccin.tmux"
    fi
    if ! grep -Fq 'set -g @catppuccin_flavor "mocha"' "$conf"; then
        note "tmux/tmux.conf: missing Catppuccin Mocha flavor setting"
    fi

    if ! command -v tmux >/dev/null 2>&1; then
        return 0
    fi

    local tmp sock1 sock2 out status flavor
    tmp=$(mktemp -d)
    sock1="$tmp/s1"
    sock2="$tmp/s2"
    mkdir -p "$tmp/home/.tmux/plugins/tpm"
    printf '#!/bin/sh\nexit 0\n' >"$tmp/home/.tmux/plugins/tpm/tpm"
    chmod +x "$tmp/home/.tmux/plugins/tpm/tpm"

    status=0
    out=$(
        unset TMUX TMUX_PANE
        HOME="$tmp/home" TMUX_TMPDIR="$tmp" \
            tmux -S "$sock1" -f /dev/null new-session -d -s inv 'sleep 60' 2>&1 || exit $?
        HOME="$tmp/home" TMUX_TMPDIR="$tmp" \
            tmux -S "$sock1" source-file "$conf" 2>&1
    ) || status=$?
    flavor=$(
        unset TMUX TMUX_PANE
        HOME="$tmp/home" TMUX_TMPDIR="$tmp" \
            tmux -S "$sock1" show-options -gqv @catppuccin_flavor 2>/dev/null || true
    )
    (
        unset TMUX TMUX_PANE
        HOME="$tmp/home" TMUX_TMPDIR="$tmp" tmux -S "$sock1" kill-server 2>/dev/null || true
    )
    if [ "$status" -ne 0 ] || [ -n "$out" ]; then
        note "tmux/tmux.conf: failed to load without catppuccin.tmux (status=$status): $out"
    fi
    if [ "$flavor" != "mocha" ]; then
        note "tmux/tmux.conf: expected @catppuccin_flavor=mocha, got '$flavor'"
    fi

    mkdir -p "$tmp/home/.tmux/plugins/tmux"
    printf '#!/bin/sh\n: >"%s/loaded"\n' "$tmp" >"$tmp/home/.tmux/plugins/tmux/catppuccin.tmux"
    chmod +x "$tmp/home/.tmux/plugins/tmux/catppuccin.tmux"

    status=0
    out=$(
        unset TMUX TMUX_PANE
        HOME="$tmp/home" TMUX_TMPDIR="$tmp" \
            tmux -S "$sock2" -f /dev/null new-session -d -s inv 'sleep 60' 2>&1 || exit $?
        HOME="$tmp/home" TMUX_TMPDIR="$tmp" \
            tmux -S "$sock2" source-file "$conf" 2>&1
    ) || status=$?
    (
        unset TMUX TMUX_PANE
        HOME="$tmp/home" TMUX_TMPDIR="$tmp" tmux -S "$sock2" kill-server 2>/dev/null || true
    )
    if [ "$status" -ne 0 ] || [ -n "$out" ]; then
        note "tmux/tmux.conf: failed to load with catppuccin.tmux (status=$status): $out"
    fi
    if [ ! -f "$tmp/loaded" ]; then
        note "tmux/tmux.conf: guarded catppuccin.tmux did not run when present"
    fi

    rm -rf "$tmp"
}

lint_repo() {
    local file rel found
    while IFS= read -r file; do
        rel=${file#"$ROOT"/}
        if [ -x "$file" ] && ! has_strict_mode "$file"; then
            note "$rel: no set -euo pipefail, and no invariant-waiver"
        fi
        if ! "$BASH" -n "$file"; then
            note "$rel: does not parse"
        fi
        # This file holds the samples below.
        if [ "$rel" != tests/check-invariants.sh ]; then
            found=$(bash4_lines "$file")
            [ -z "$found" ] || note "$rel: needs bash 4, but macOS has 3.2: $found"
        fi
    done < <(find "$ROOT" -name .git -prune -o -type f -name '*.sh' -print)

    if command -v zsh >/dev/null 2>&1 && ! zsh -n "$ROOT/lib/dots-root.sh"; then
        note "lib/dots-root.sh: does not parse in zsh"
    fi

    check_tmux_conf
    check_mocha_pins
}

# Each pin is a tracked setting. The error names the replacement text.
check_mocha_pins() {
    local rel needle found
    while IFS='|' read -r rel needle; do
        [ -n "$rel" ] || continue
        found=$(missing_fixed "$ROOT/$rel" "$needle")
        [ -z "$found" ] || note "$rel: $found. Restore Catppuccin Mocha with: $needle"
    done <<'EOF'
starship/starship.toml|palette = 'catppuccin_mocha'
ghostty/config|theme = "Catppuccin Mocha"
btop/btop.conf|color_theme = "catppuccin_mocha"
nvim/lua/chadrc.lua|theme = "catppuccin"
zsh/zshrc|vivid generate catppuccin-mocha
zsh/zshrc|bg:#1e1e2e
git/gitconfig|features = catppuccin-mocha
tmux/tmux.conf|set -g @catppuccin_flavor "mocha"
EOF
}

# A checker that finds nothing looks the same as a clean repo, so try each
# rule on samples first.
self_test() {
    local tmp line
    tmp=$(mktemp -d)

    printf '%s\n' '#!/usr/bin/env bash' 'set -euo pipefail' >"$tmp/strict.sh"
    has_strict_mode "$tmp/strict.sh" || note "self-test: strict mode was rejected"
    printf '%s\n' '#!/usr/bin/env bash' 'set -e' >"$tmp/loose.sh"
    ! has_strict_mode "$tmp/loose.sh" || note "self-test: a script without strict mode was accepted"
    printf '%s\n' '#!/bin/bash' '# invariant-waiver: strict-mode: must not crash' >"$tmp/waived.sh"
    has_strict_mode "$tmp/waived.sh" || note "self-test: a waiver was rejected"
    printf '%s\n' '#!/bin/bash' '# invariant-waiver: strict-mode: ' >"$tmp/no-reason.sh"
    ! has_strict_mode "$tmp/no-reason.sh" || note "self-test: a waiver without a reason was accepted"

    while IFS= read -r line; do
        printf '%s\n' "$line" >"$tmp/line.sh"
        [ -n "$(bash4_lines "$tmp/line.sh")" ] || note "self-test: bash 4 syntax was accepted: $line"
    done <<'EOF'
declare -A map
declare -gA map
declare -r -A map
    local -A map
local -n ref=$1
if true; then local -A map; fi
mapfile -t lines
readarray lines
echo "${x^}"
echo "${x^^}"
echo "${x,}"
echo "${x,,}"
echo "${1^}"
echo "${names[0]^}"
make |& tee log
make|&tee log
a) echo a ;&
a) echo a ;;&
shopt -s globstar
EOF

    while IFS= read -r line; do
        printf '%s\n' "$line" >"$tmp/line.sh"
        [ -z "$(bash4_lines "$tmp/line.sh")" ] || note "self-test: bash 3.2 syntax was rejected: $line"
    done <<'EOF'
declare -a list
local -r name=$1
local n=1 A=2
# mapfile and ${x^} need bash 4
echo "${x%,}" "${x//,/ }" "${x/^/}" "${x:-a,b}"
cmd=${cmd//[;|&()]/ }
a || b && c
make 2>&1 | tee log &
a) echo a ;;
shopt -s nullglob
EOF

    printf '%s\n' 'run ~/.tmux/plugins/tmux/catppuccin.tmux' >"$tmp/tmux-bad.conf"
    has_unguarded_catppuccin_run "$tmp/tmux-bad.conf" \
        || note "self-test: unguarded catppuccin run was accepted"
    printf '%s\n' "run-shell '~/.tmux/plugins/tmux/catppuccin.tmux'" >"$tmp/tmux-bad2.conf"
    has_unguarded_catppuccin_run "$tmp/tmux-bad2.conf" \
        || note "self-test: unguarded catppuccin run-shell was accepted"
    printf '%s\n' '# run ~/.tmux/plugins/tmux/catppuccin.tmux' \
        'if "test -f ~/.tmux/plugins/tmux/catppuccin.tmux" "run '\''~/.tmux/plugins/tmux/catppuccin.tmux'\''"' \
        >"$tmp/tmux-good.conf"
    ! has_unguarded_catppuccin_run "$tmp/tmux-good.conf" \
        || note "self-test: guarded catppuccin run was rejected"

    printf '%s\n' 'palette = '\''catppuccin_mocha'\''' >"$tmp/theme-good"
    [ -z "$(missing_fixed "$tmp/theme-good" "palette = 'catppuccin_mocha'")" ] \
        || note "self-test: a Mocha pin was rejected"
    printf '%s\n' 'palette = '\''catppuccin_latte'\''' >"$tmp/theme-bad"
    [ -n "$(missing_fixed "$tmp/theme-bad" "palette = 'catppuccin_mocha'")" ] \
        || note "self-test: a non-Mocha palette was accepted"
    [ -n "$(missing_fixed "$tmp/missing-theme" "palette = 'catppuccin_mocha'")" ] \
        || note "self-test: a missing theme file was accepted"

    rm -rf "$tmp"
}

self_test
lint_repo

if [ "$errors" -ne 0 ]; then
    printf 'invariants: %s problem(s)\n' "$errors" >&2
    exit 1
fi
printf 'ok - invariants\n'
