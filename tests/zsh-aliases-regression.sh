#!/usr/bin/env bash
# Regression tests for functions in zsh/aliases (mkvenv and power).
# Fake commands are written as single-quoted bash lines on purpose.
# shellcheck disable=SC2016

set -euo pipefail

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
ZSH_BIN=$(command -v zsh || true)
TEST_ROOT=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$TEST_ROOT"' EXIT

TOOLS_BIN="$TEST_ROOT/tools"
mkdir -p "$TOOLS_BIN"
for tool in awk bash cat chmod du env grep ls mkdir printf rm sh; do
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
    WORKDIR="$CASE_ROOT/work"
    FAKE_BIN="$CASE_ROOT/bin"
    OUTPUT="$CASE_ROOT/output"
    CALL_LOG="$CASE_ROOT/calls.log"
    mkdir -p "$HOME" "$WORKDIR" "$FAKE_BIN"
    : >"$CALL_LOG"
    export HOME CALL_LOG
    PATH="$FAKE_BIN:$TOOLS_BIN"
    export PATH
}

# Runs a snippet after sourcing zsh/aliases with OSTYPE=$1 under shell $2.
run_in_shell() {
    local ostype=$1
    local shell_bin=$2
    local snippet=$3

    set +e
    if [ "${shell_bin##*/}" = "zsh" ]; then
        (
            cd "$WORKDIR"
            "$shell_bin" -f -c \
                'OSTYPE="$1"; source "$2"; eval "$3"' \
                _ "$ostype" "$REPO_ROOT/zsh/aliases" "$snippet"
        ) >"$OUTPUT" 2>&1
    else
        (
            cd "$WORKDIR"
            "$shell_bin" -c \
                'OSTYPE="$1"; source "$2"; eval "$3"' \
                _ "$ostype" "$REPO_ROOT/zsh/aliases" "$snippet"
        ) >"$OUTPUT" 2>&1
    fi
    RUN_STATUS=$?
    set -e
}

# Runs a test function against bash and, when installed, zsh.
for_each_shell() {
    local fn=$1
    "$fn" "bash" "$BASH"
    if [ -n "$ZSH_BIN" ]; then
        "$fn" "zsh" "$ZSH_BIN"
    fi
}

check_mkvenv_creates_venv_with_python3() {
    local label=$1
    local shell_bin=$2
    new_case "mkvenv-create-${label}"
    write_fake python3 \
        'printf "python3 %s\n" "$*" >>"$CALL_LOG"' \
        'mkdir -p "$3"'
    write_fake python \
        'printf "python %s\n" "$*" >>"$CALL_LOG"' \
        'exit 99'

    run_in_shell "linux-gnu" "$shell_bin" 'mkvenv'

    assert_eq "0" "$RUN_STATUS" "$label: mkvenv should succeed when creating venv"
    assert_eq "python3 -m venv venv" "$(cat "$CALL_LOG")" \
        "$label: mkvenv should invoke python3 -m venv venv"
    [ -d "$WORKDIR/venv" ] || fail "$label: mkvenv should create ./venv"
}

check_mkvenv_skips_when_venv_exists() {
    local label=$1
    local shell_bin=$2
    new_case "mkvenv-exists-${label}"
    mkdir -p "$WORKDIR/venv"
    write_fake python3 \
        'printf "python3 %s\n" "$*" >>"$CALL_LOG"' \
        'exit 99'

    run_in_shell "linux-gnu" "$shell_bin" 'mkvenv'

    assert_eq "0" "$RUN_STATUS" "$label: mkvenv should return 0 when ./venv already exists"
    assert_eq "" "$(cat "$CALL_LOG")" "$label: mkvenv should not call python3 when ./venv exists"
}

check_mkvenv_propagates_python3_failure() {
    local label=$1
    local shell_bin=$2
    new_case "mkvenv-fail-${label}"
    write_fake python3 'exit 7'

    run_in_shell "linux-gnu" "$shell_bin" 'mkvenv'

    assert_eq "7" "$RUN_STATUS" "$label: mkvenv should return python3 exit status on failure"
}

check_power_calls_profiler_once_and_keeps_vars_local() {
    local label=$1
    local shell_bin=$2
    new_case "power-connected-${label}"
    write_fake system_profiler \
        'printf "%s\n" "$*" >>"$CALL_LOG"' \
        'cat <<'\''EOF'\''' \
        'Power:' \
        '    AC Charger Information:' \
        '      Connected: Yes' \
        '      Wattage (W): 96' \
        '      Name: Apple 96W USB-C Power Adapter' \
        'EOF'

    run_in_shell "darwin23.0" "$shell_bin" '
        unset powerAdapter power_adapter wattage power_info
        power
        printf "after:%s|%s|%s|%s\n" \
            "${powerAdapter-unset}" "${power_adapter-unset}" \
            "${wattage-unset}" "${power_info-unset}"
    '

    assert_eq "0" "$RUN_STATUS" "$label: power should succeed when adapter is connected"
    assert_eq "SPPowerDataType" "$(cat "$CALL_LOG")" \
        "$label: system_profiler should be called exactly once"
    assert_eq $'Apple\n96W\nafter:unset|unset|unset|unset' "$(cat "$OUTPUT")" \
        "$label: power should print adapter info without leaking variables"

    : >"$CALL_LOG"
    run_in_shell "darwin23.0" "$shell_bin" '
        powerAdapter=keep1
        power_adapter=keep2
        wattage=keep3
        power_info=keep4
        power >/dev/null
        printf "%s|%s|%s|%s\n" "$powerAdapter" "$power_adapter" "$wattage" "$power_info"
    '

    assert_eq "0" "$RUN_STATUS" "$label: power should succeed with pre-existing caller vars"
    assert_eq "keep1|keep2|keep3|keep4" "$(cat "$OUTPUT")" \
        "$label: power should not overwrite caller variables"
}

check_power_no_adapter_connected() {
    local label=$1
    local shell_bin=$2
    new_case "power-none-${label}"
    write_fake system_profiler \
        'printf "%s\n" "$*" >>"$CALL_LOG"' \
        'cat <<'\''EOF'\''' \
        'Power:' \
        '    AC Charger Information:' \
        '      Connected: No' \
        '      Charging: No' \
        'EOF'

    run_in_shell "darwin23.0" "$shell_bin" 'power'

    assert_eq "0" "$RUN_STATUS" "$label: power should succeed with no adapter"
    assert_eq "SPPowerDataType" "$(cat "$CALL_LOG")" \
        "$label: system_profiler should be called once"
    assert_eq "No power adapter connected." "$(cat "$OUTPUT")" \
        "$label: power should report no adapter connected"
}

check_power_adapter_only_returns_zero() {
    local label=$1
    local shell_bin=$2
    new_case "power-adapter-only-${label}"
    write_fake system_profiler \
        'printf "%s\n" "$*" >>"$CALL_LOG"' \
        'printf "      Name: Apple USB-C Power Adapter\n"'

    run_in_shell "darwin23.0" "$shell_bin" 'power'

    assert_eq "0" "$RUN_STATUS" "$label: power should return 0 when wattage is absent"
    assert_eq "SPPowerDataType" "$(cat "$CALL_LOG")" \
        "$label: system_profiler should be called once"
    assert_eq "Apple" "$(cat "$OUTPUT")" \
        "$label: power should print adapter name only"
}

check_power_wattage_only_returns_zero() {
    local label=$1
    local shell_bin=$2
    new_case "power-wattage-only-${label}"
    write_fake system_profiler \
        'printf "%s\n" "$*" >>"$CALL_LOG"' \
        'printf "      Wattage (W): 67\n"'

    run_in_shell "darwin23.0" "$shell_bin" 'power'

    assert_eq "0" "$RUN_STATUS" "$label: power should return 0 when adapter name is absent"
    assert_eq "SPPowerDataType" "$(cat "$CALL_LOG")" \
        "$label: system_profiler should be called once"
    assert_eq "67W" "$(cat "$OUTPUT")" \
        "$label: power should print wattage only"
}

check_power_propagates_profiler_failure() {
    local label=$1
    local shell_bin=$2
    new_case "power-fail-${label}"
    write_fake system_profiler \
        'printf "%s\n" "$*" >>"$CALL_LOG"' \
        'exit 1'

    run_in_shell "darwin23.0" "$shell_bin" 'power'

    assert_eq "1" "$RUN_STATUS" "$label: power should propagate system_profiler failure"
    assert_eq "SPPowerDataType" "$(cat "$CALL_LOG")" \
        "$label: system_profiler should be called once"
    assert_eq "" "$(cat "$OUTPUT")" \
        "$label: power should not print a false disconnected message on failure"
}

test_mkvenv_creates_venv_with_python3() {
    for_each_shell check_mkvenv_creates_venv_with_python3
}

test_mkvenv_skips_when_venv_exists() {
    for_each_shell check_mkvenv_skips_when_venv_exists
}

test_mkvenv_propagates_python3_failure() {
    for_each_shell check_mkvenv_propagates_python3_failure
}

test_power_calls_profiler_once_and_keeps_vars_local() {
    for_each_shell check_power_calls_profiler_once_and_keeps_vars_local
}

test_power_no_adapter_connected() {
    for_each_shell check_power_no_adapter_connected
}

test_power_adapter_only_returns_zero() {
    for_each_shell check_power_adapter_only_returns_zero
}

test_power_wattage_only_returns_zero() {
    for_each_shell check_power_wattage_only_returns_zero
}

test_power_propagates_profiler_failure() {
    for_each_shell check_power_propagates_profiler_failure
}

tests=(
    test_mkvenv_creates_venv_with_python3
    test_mkvenv_skips_when_venv_exists
    test_mkvenv_propagates_python3_failure
    test_power_calls_profiler_once_and_keeps_vars_local
    test_power_no_adapter_connected
    test_power_adapter_only_returns_zero
    test_power_wattage_only_returns_zero
    test_power_propagates_profiler_failure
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
