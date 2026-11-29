# Superlogical Rex: the Mac app on macOS, the server package on Linux.
# Sourced by setup.sh, which provides log_*, command_exists, record_failure
# and DRY_RUN.
#
# Docs: https://www.superlogical.com/rex/docs/installation
#
# macOS: Rex for Mac is a closed-beta download with no Homebrew cask and no
# scripted installer, so setup only reports whether Rex.app is present.
#
# Linux: the signed apt repository that the official install.sh sets up,
# written out step by step: keyring, deb822 source, and an apt pin. Debian
# ships an unrelated Perl package also named rex, (R)?ex, at a higher version
# number, so the pin gives Rex's repository priority 1001 and every other rex
# -1. The keyring is checked against REX_KEY_FINGERPRINT before it is saved.
#
# The channel is stable. Until Superlogical publishes a stable release the
# stable suite does not exist, so setup falls back to preview, as install.sh
# does. A machine already on stable never moves back to preview.
#
# The personal server runs as the user: the package's user rex.socket
# socket-activates the user rex.service on a local unix socket, and linger
# keeps it running while logged out.
#
# Remote access uses Rex's built-in Tailscale (tsnet): the server joins the
# tailnet as its own device, <short hostname>-rex, and only the Tailscale
# user who owns that device may connect. It does not use `tailscale serve`,
# whose :443 is taken on some hosts. On Linux a systemd user drop-in adds the
# flags to rex.service. On macOS the Rex app starts the server and keeps its
# Tailscale settings itself, so setup only says what to turn on.
# The first sign-in is interactive. No auth key is stored anywhere.
#
# DOTS_SKIP_REX=1 skips all of this. DOTS_REX_TAILSCALE=0 skips only the
# Tailscale part. DOTS_REX_TAILSCALE_HOSTNAME overrides the device name.
# DOTS_REX_TAILSCALE_ALLOW_TAILNET_MEMBERS=1 lets in anyone the tailnet ACLs
# allow instead of only the owner, and =0 turns that off again. A drop-in
# that dots wrote keeps its device name and allow flag until one of these
# variables changes them. update.sh only re-syncs a drop-in dots wrote.

REX_REPO="https://pkgs.superlogical.com/rex"
REX_KEY_FINGERPRINT="E28636AC71905C6DDE40C1EDFAA6B80F641307A7"
REX_DOCS="https://www.superlogical.com/rex/docs/installation"
REX_TAILSCALE_DOCS="https://www.superlogical.com/rex/docs/linux/remote-access.md#built-in-tailscale"
# Overridable so the regression tests can write somewhere other than /etc.
REX_APT_ETC="${REX_APT_ETC:-/etc/apt}"
REX_USER_UNIT="${REX_USER_UNIT:-/usr/lib/systemd/user/rex.service}"
# The package's ExecStart, used when the unit file can't be read.
REX_DEFAULT_EXEC_START="/usr/bin/rex server run --log-format text"
REX_RUN_USER_BASE="${REX_RUN_USER_BASE:-/run/user}"
REX_DROPIN_HEADER="# Written by dots (lib/rex.sh)."
REX_MAC_CLI="$HOME/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex"

REX_SUDO=()

install_rex() {
    if [ "${DOTS_SKIP_REX:-0}" = 1 ]; then
        log_info "Rex: skipped because DOTS_SKIP_REX=1."
        return 0
    fi
    case "$(uname)" in
        Darwin) check_rex_mac ;;
        Linux) install_rex_linux ;;
        *) log_info "Rex: no install path for $(uname); skipping." ;;
    esac
}

check_rex_mac() {
    local host
    if [ -d /Applications/Rex.app ] || [ -d "$HOME/Applications/Rex.app" ]; then
        log_info "Rex for Mac is installed. It runs its own server."
    else
        log_warning "Rex for Mac is not installed. It has no Homebrew cask or scripted installer."
        log_info "  Download it from $REX_DOCS (closed beta) and move Rex.app to /Applications."
    fi

    rex_tailscale_wanted || return 0
    if ! host=$(rex_tailscale_hostname); then
        log_warning "Rex: could not derive a Tailscale device name from '$(uname -n)'. Set DOTS_REX_TAILSCALE_HOSTNAME."
        return 0
    fi
    # `rex server tailscale on` lasts only until the server restarts, and the
    # app, not a launch flag, decides how its server starts. The app's
    # Settings > Server > Tailscale is what persists.
    log_info "Rex: Tailscale on macOS is set in the app: Settings > Server > Tailscale."
    log_info "  Turn on Serve over Tailscale, set Preferred Hostname to $host, and keep"
    log_info "  Limit access to your Tailscale account on. The app shows the sign-in link."
    rex_report_tailscale_login "$REX_MAC_CLI"
}

rex_tailscale_wanted() {
    if [ "${DOTS_REX_TAILSCALE:-1}" = 0 ]; then
        log_info "Rex: Tailscale skipped because DOTS_REX_TAILSCALE=0."
        return 1
    fi
}

# Tailnet device name: DOTS_REX_TAILSCALE_HOSTNAME, else $1 (the name a
# dots drop-in already uses), else <short hostname>-rex.
# Fails unless the result is one DNS label, as Tailscale requires.
rex_tailscale_hostname() {
    local name="${DOTS_REX_TAILSCALE_HOSTNAME:-${1:-}}"
    if [ -z "$name" ]; then
        name=$(uname -n 2>/dev/null) || name=""
        name=${name%%.*}
        [ -n "$name" ] && name="$name-rex"
    fi
    name=$(printf '%s' "$name" | tr '[:upper:]' '[:lower:]')
    case "$name" in
        ''|-*|*-|*[!a-z0-9-]*) return 1 ;;
    esac
    [ "${#name}" -le 63 ] || return 1
    printf '%s\n' "$name"
}

# Prints the pending Tailscale sign-in link, if a running server has one.
# $1 is a rex binary to try before the one on PATH. --autostart=false only
# stops rex from launching a server itself: on Linux a connection to the
# listening rex.socket still starts rex.service, so ask only a running one.
rex_report_tailscale_login() {
    local cli="${1:-}" url
    if [ "$(uname)" = Linux ]; then
        systemctl --user is-active --quiet rex.service 2>/dev/null || return 0
    fi
    if [ ! -x "$cli" ]; then
        cli=$(command -v rex 2>/dev/null) || return 0
    fi
    url=$("$cli" --autostart=false server status --json 2>/dev/null \
        | grep -o 'https://login\.tailscale\.com/[^"[:space:]]*' | head -n1) || url=""
    if [ -n "$url" ]; then
        log_warning "Rex: Tailscale is waiting for its first sign-in. Open: $url"
    fi
}

# Sets REX_SUDO to what runs a command as root. Returns 1 when that needs a
# password and there is no terminal to type it in.
rex_resolve_sudo() {
    REX_SUDO=()
    [ "$(id -u)" -eq 0 ] && return 0
    if ! command_exists sudo; then
        return 1
    fi
    REX_SUDO=(sudo)
    if [ ! -t 0 ]; then
        sudo -n true >/dev/null 2>&1 || return 1
        REX_SUDO=(sudo -n)
    fi
}

rex_root() {
    ${REX_SUDO[@]+"${REX_SUDO[@]}"} "$@"
}

rex_package_installed() {
    command_exists dpkg-query || return 1
    case "$(dpkg-query -W -f '${Maintainer}' rex 2>/dev/null)" in
        *[Ss]uperlogical*) return 0 ;;
    esac
    return 1
}

# True when $1 is a signed apt Release file for a Rex channel.
rex_suite_exists() {
    local body
    body=$(curl -fsSL "$REX_REPO/apt/dists/$1/InRelease" 2>/dev/null) || return 1
    case "$body" in
        *"BEGIN PGP SIGNED MESSAGE"*) return 0 ;;
    esac
    return 1
}

rex_pick_channel() {
    local current=""
    if [ -f "$REX_APT_ETC/sources.list.d/rex.sources" ]; then
        current=$(sed -n 's/^Suites: *//p' "$REX_APT_ETC/sources.list.d/rex.sources")
    fi
    if [ "$current" = stable ] || rex_suite_exists stable; then
        printf '%s\n' stable
        return 0
    fi
    if rex_suite_exists preview; then
        log_warning "Rex has no stable release yet; using the preview channel. Re-run setup to move to stable once it ships." >&2
        printf '%s\n' preview
        return 0
    fi
    return 1
}

# Install $1 to $2 (mode 0644) as root unless $2 already matches.
# Returns 0 when nothing changed, 10 when the file was written, 1 on failure.
rex_put_file() {
    if [ -f "$2" ] && cmp -s "$1" "$2"; then
        return 0
    fi
    if rex_root install -m 0644 "$1" "$2"; then
        log_success "Wrote $2"
        return 10
    fi
    log_error "Could not write $2"
    return 1
}

# Downloads the keyring and checks its primary key fingerprint into $1.
rex_fetch_keyring() {
    local out="$1" fpr
    if ! curl -fsSLo "$out" "$REX_REPO/keys/rex-archive-keyring.gpg"; then
        log_error "Could not download the Rex signing key."
        return 1
    fi
    fpr=$(gpg --show-keys --with-colons "$out" 2>/dev/null | sed -n 's/^fpr:*\([0-9A-F]*\):*$/\1/p' | head -n1)
    if [ "$fpr" != "$REX_KEY_FINGERPRINT" ]; then
        log_error "Rex signing key fingerprint is '${fpr:-unreadable}', expected $REX_KEY_FINGERPRINT. Not trusting it."
        return 1
    fi
}

# Writes the keyring, source, and pin. Returns 10 when any of them changed.
rex_configure_apt() {
    local channel="$1" arch="$2" tmp status changed=0
    tmp=$(mktemp -d)

    if ! rex_fetch_keyring "$tmp/keyring.gpg"; then
        rm -rf "$tmp"
        return 1
    fi

    cat >"$tmp/rex.sources" <<EOF
Types: deb
URIs: $REX_REPO/apt
Suites: $channel
Components: main
Architectures: $arch
Signed-By: $REX_APT_ETC/keyrings/rex-archive-keyring.gpg
EOF
    cat >"$tmp/rex.pref" <<EOF
Package: rex
Pin: origin pkgs.superlogical.com
Pin-Priority: 1001

Package: rex
Pin: release *
Pin-Priority: -1
EOF

    if ! rex_root install -d -m 0755 "$REX_APT_ETC/keyrings" "$REX_APT_ETC/sources.list.d" "$REX_APT_ETC/preferences.d"; then
        log_error "Could not create apt directories under $REX_APT_ETC"
        rm -rf "$tmp"
        return 1
    fi

    local pair
    for pair in "keyring.gpg:keyrings/rex-archive-keyring.gpg" \
        "rex.sources:sources.list.d/rex.sources" \
        "rex.pref:preferences.d/rex"; do
        status=0
        rex_put_file "$tmp/${pair%%:*}" "$REX_APT_ETC/${pair#*:}" || status=$?
        case "$status" in
            0) ;;
            10) changed=1 ;;
            *) rm -rf "$tmp"; return 1 ;;
        esac
    done
    rm -rf "$tmp"
    [ "$changed" -eq 1 ] && return 10
    return 0
}

# apt must be about to install rex from Rex's repository, never (R)?ex.
rex_candidate_ok() {
    local candidate
    candidate=$(LC_ALL=C apt-cache policy rex 2>/dev/null | sed -n 's/^ *Candidate: *//p')
    [ -n "$candidate" ] && [ "$candidate" != "(none)" ] || return 1
    LC_ALL=C apt-cache madison rex 2>/dev/null | tr -s ' ' \
        | grep -F -- "rex | $candidate | $REX_REPO/apt " >/dev/null
}

install_rex_linux() {
    local arch channel status

    if ! command_exists apt-get || ! command_exists dpkg; then
        log_info "Rex: this Linux system does not use apt; skipping. See $REX_DOCS"
        return 0
    fi
    arch=$(dpkg --print-architecture 2>/dev/null) || arch=""
    case "$arch" in
        amd64|arm64) ;;
        *)
            log_info "Rex: no package for architecture '${arch:-unknown}' (amd64 and arm64 only); skipping."
            return 0
            ;;
    esac

    if [ "${DRY_RUN:-false}" = true ]; then
        log_info "Would set up the Rex apt repository ($REX_REPO/apt, stable, else preview) and install rex"
        log_info "Would enable the user rex.socket and turn on linger for $(id -un)"
        if [ "${DOTS_REX_TAILSCALE:-1}" != 0 ]; then
            log_info "Would write $(rex_tailscale_dropin) to add Rex's built-in Tailscale ($(rex_tailscale_hostname "$(rex_dropin_hostname)" || echo '<invalid hostname>'))"
        fi
        return 0
    fi

    if ! command_exists curl; then
        log_error "Rex: curl is required to set up the Rex apt repository."
        record_failure "Rex install"
        return 0
    fi
    if ! rex_resolve_sudo; then
        log_error "Rex: apt needs root, and sudo needs a password with no terminal attached. Not installing Rex."
        record_failure "Rex install"
        return 0
    fi
    if ! command_exists gpg; then
        log_info "Rex: installing gnupg to check the signing key."
        if ! rex_root apt-get update; then
            log_warning "apt-get update reported errors. Continuing with the package lists on disk."
        fi
        if ! rex_root env DEBIAN_FRONTEND=noninteractive apt-get install -y gnupg; then
            log_error "Rex: could not install gnupg."
            record_failure "Rex install"
            return 0
        fi
    fi

    if ! channel=$(rex_pick_channel); then
        log_error "Rex: could not reach $REX_REPO/apt (neither stable nor preview)."
        record_failure "Rex install"
        return 0
    fi

    status=0
    rex_configure_apt "$channel" "$arch" || status=$?
    if [ "$status" -ne 0 ] && [ "$status" -ne 10 ]; then
        record_failure "Rex install"
        return 0
    fi

    if [ "$status" -eq 0 ] && rex_package_installed; then
        log_info "Rex is installed from the $channel channel. apt upgrades it."
    else
        log_info "Installing Rex from the $channel channel..."
        if ! rex_root apt-get update; then
            log_warning "apt-get update reported errors. Continuing with the package lists on disk."
        fi
        if ! rex_candidate_ok; then
            log_error "Rex: apt would not install rex from $REX_REPO/apt. Check 'apt-cache policy rex'."
            record_failure "Rex install"
            return 0
        fi
        # --allow-downgrades lets the pin replace (R)?ex, whose version sorts higher.
        if ! rex_root env DEBIAN_FRONTEND=noninteractive apt-get install -y --allow-downgrades \
            -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold rex; then
            log_error "Rex: apt-get install rex failed."
            record_failure "Rex install"
            return 0
        fi
        log_success "Installed Rex ($channel channel)."
    fi

    if enable_rex_user_server; then
        configure_rex_tailscale_linux setup
    elif [ "${DOTS_REX_TAILSCALE:-1}" != 0 ]; then
        log_warning "Rex: Tailscale is set on the user rex.service, so it is skipped too."
    fi
}

# The personal server is a unit of the login user's systemd user manager.
# Only called with remote active, so not reaching it is a failure. Root gets
# no personal server. sudo -iu, su, and cron often leave XDG_RUNTIME_DIR
# unset even though the manager runs (always, once linger is on).
rex_user_manager_ready() {
    local uid runtime
    uid=$(id -u)
    if [ "$uid" -eq 0 ]; then
        log_warning "Rex: running as root; the personal server belongs to your user. Re-run as your user."
        return 1
    fi
    if [ -z "${XDG_RUNTIME_DIR:-}" ]; then
        runtime="$REX_RUN_USER_BASE/$uid"
        if [ -S "$runtime/bus" ] || [ -e "$runtime/bus" ]; then
            XDG_RUNTIME_DIR=$runtime
            export XDG_RUNTIME_DIR
        fi
    fi
    if ! command_exists systemctl || ! systemctl --user show-environment >/dev/null 2>&1; then
        log_warning "Rex: no systemd user manager reachable (XDG_RUNTIME_DIR=${XDG_RUNTIME_DIR:-unset}). The user server and its Tailscale drop-in were not set up."
        log_info "  Run setup from a normal login session as your user, or turn on linger first: loginctl enable-linger $(id -un)"
        record_failure "Rex server"
        return 1
    fi
}

# User rex.socket plus linger, as the login user.
# Returns 1 when there is no user rex.socket to configure.
enable_rex_user_server() {
    local user
    user=$(id -un)

    rex_user_manager_ready || return 1

    if systemctl --user is-enabled rex.socket >/dev/null 2>&1; then
        log_info "Rex: user rex.socket already enabled."
    elif systemctl --user is-enabled rex.service >/dev/null 2>&1 \
        || systemctl --user is-active --quiet rex.service; then
        # The unit's documented alternative to the socket. systemd won't
        # listen on rex.socket while rex.service runs, so leave it be.
        log_info "Rex: user rex.service is enabled or running directly; leaving it without rex.socket."
    elif systemctl --user enable --now rex.socket; then
        log_success "Rex: enabled the user rex.socket."
    else
        log_error "Rex: could not enable the user rex.socket."
        record_failure "Rex server"
        return 1
    fi

    if [ "$(loginctl show-user "$user" --property=Linger --value 2>/dev/null)" = yes ]; then
        log_info "Rex: linger already on for $user."
    elif loginctl enable-linger "$user"; then
        log_success "Rex: turned on linger for $user, so the server survives logout."
    else
        log_warning "Rex: could not turn on linger. An admin can run: loginctl enable-linger $user"
        record_failure "Rex linger"
    fi
}

rex_tailscale_dropin() {
    printf '%s\n' "${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/rex.service.d/tailscale.conf"
}

# The package unit's ExecStart. A drop-in must clear it and repeat it whole
# to add flags. Continued lines are not parsed; the default is used instead.
rex_unit_exec_start() {
    local line=""
    if [ -r "$REX_USER_UNIT" ]; then
        line=$(sed -n 's/^ExecStart=\(..*\)$/\1/p' "$REX_USER_UNIT" | tail -n1)
    fi
    case "$line" in
        ''|*\\) line=$REX_DEFAULT_EXEC_START ;;
    esac
    printf '%s\n' "$line"
}

rex_dropin_is_ours() {
    [ -f "$1" ] || return 1
    case "$(head -n1 "$1")" in
        "$REX_DROPIN_HEADER"*) return 0 ;;
    esac
    return 1
}

# The device name in a dots drop-in, if there is one.
rex_dropin_hostname() {
    local dropin
    dropin=$(rex_tailscale_dropin)
    rex_dropin_is_ours "$dropin" || return 0
    sed -n 's/^ExecStart=.*--tailscale-hostname \([^ ]*\).*$/\1/p' "$dropin" | head -n1
}

# Other places that set rex.service's ExecStart would be overridden by (or
# override) the Tailscale drop-in, losing their flags.
rex_warn_other_exec_start() {
    local unit_dir conf
    unit_dir="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
    if [ -f "$unit_dir/rex.service" ]; then
        log_warning "Rex: $unit_dir/rex.service replaces the package unit; check that its ExecStart still matches the drop-in."
    fi
    for conf in "$unit_dir"/rex.service.d/*.conf; do
        [ -f "$conf" ] || continue
        [ "$conf" = "$(rex_tailscale_dropin)" ] && continue
        if grep -q '^ExecStart=.' "$conf"; then
            log_warning "Rex: $conf also sets ExecStart. Drop-ins apply in name order, so one of them loses its flags."
        fi
    done
}

# Writes the rex.service drop-in that turns on built-in Tailscale, then
# reloads the user manager. A running server is not restarted, because that
# ends the programs in its terminals; it picks the flags up on its next start.
# $1 is "setup", which may create the drop-in or replace (and back up) one
# dots did not write, or "refresh" (update.sh), which only re-syncs a drop-in
# dots wrote and otherwise just says how to add one.
configure_rex_tailscale_linux() {
    local mode="${1:-setup}" dropin host allow flags tmp backup ours=false

    rex_tailscale_wanted || return 0
    dropin=$(rex_tailscale_dropin)
    rex_dropin_is_ours "$dropin" && ours=true

    if [ "$mode" = refresh ] && [ "$ours" = false ]; then
        if [ -e "$dropin" ]; then
            log_info "Rex: $dropin was not written by dots; update leaves it alone. ./setup.sh --profile remote replaces it, keeping a backup."
        else
            log_info "Rex: no Tailscale drop-in here, so update leaves Tailscale off. ./setup.sh --profile remote adds it."
        fi
        return 0
    fi

    if ! host=$(rex_tailscale_hostname "$(rex_dropin_hostname)"); then
        log_error "Rex: '$(uname -n)' does not make a valid Tailscale device name. Set DOTS_REX_TAILSCALE_HOSTNAME."
        record_failure "Rex Tailscale"
        return 0
    fi
    case "${DOTS_REX_TAILSCALE_ALLOW_TAILNET_MEMBERS:-}" in
        1) allow=1 ;;
        0) allow=0 ;;
        *)
            allow=0
            if [ "$ours" = true ] && grep -q -e '--tailscale-allow-tailnet-members' "$dropin"; then
                allow=1
            fi
            ;;
    esac
    flags="--tailscale --tailscale-hostname $host"
    if [ "$allow" = 1 ]; then
        flags="$flags --tailscale-allow-tailnet-members"
    fi
    rex_warn_other_exec_start

    tmp=$(mktemp)
    cat >"$tmp" <<DROPIN
$REX_DROPIN_HEADER Re-run setup to change it; edits are replaced.
# Rex's built-in Tailscale: this server is its own tailnet device, $host.
[Service]
ExecStart=
ExecStart=$(rex_unit_exec_start) $flags
DROPIN

    if [ -f "$dropin" ] && cmp -s "$tmp" "$dropin"; then
        rm -f "$tmp"
        log_info "Rex: Tailscale drop-in already up to date ($host)."
        [ "${DRY_RUN:-false}" = true ] && return 0
        if [ "$(systemctl --user show rex.service --property=NeedDaemonReload --value 2>/dev/null)" = yes ] \
            && ! systemctl --user daemon-reload; then
            log_error "Rex: systemctl --user daemon-reload failed."
            record_failure "Rex Tailscale"
        fi
        rex_report_tailscale_login
        return 0
    fi

    if [ "${DRY_RUN:-false}" = true ]; then
        rm -f "$tmp"
        if [ "$ours" = true ]; then
            log_info "Would rewrite $dropin ($flags), then run systemctl --user daemon-reload"
        elif [ -e "$dropin" ]; then
            log_info "Would back up $dropin and replace it ($flags), then run systemctl --user daemon-reload"
        else
            log_info "Would write $dropin ($flags), then run systemctl --user daemon-reload"
        fi
        return 0
    fi

    if [ -e "$dropin" ] && [ "$ours" = false ]; then
        backup="$dropin.old_$(date +%F_%H-%M-%S)"
        if ! mv "$dropin" "$backup"; then
            rm -f "$tmp"
            log_error "Rex: could not back up $dropin"
            record_failure "Rex Tailscale"
            return 0
        fi
        log_info "Rex: backed up the previous drop-in to $backup"
    fi
    if ! mkdir -p "$(dirname "$dropin")" || ! mv "$tmp" "$dropin"; then
        rm -f "$tmp"
        log_error "Rex: could not write $dropin"
        record_failure "Rex Tailscale"
        return 0
    fi
    chmod 0644 "$dropin"
    log_success "Rex: wrote $dropin ($flags)"

    if ! systemctl --user daemon-reload; then
        log_error "Rex: systemctl --user daemon-reload failed."
        record_failure "Rex Tailscale"
        return 0
    fi

    if systemctl --user is-active --quiet rex.service; then
        log_warning "Rex: the running server keeps its old flags until it restarts, which ends the programs in its terminals."
        log_info "  When that's fine: systemctl --user restart rex.service"
    fi
    log_info "Rex: the first Tailscale sign-in is interactive. Once the server runs with these flags:"
    log_info "  rex server tailscale login    (or the login URL in: rex --autostart=false server status --json)"
    log_info "  Then reach it at https://$host.<tailnet>.ts.net. See $REX_TAILSCALE_DOCS"
    rex_report_tailscale_login
}

# update.sh --profile remote: re-sync only a Tailscale drop-in dots wrote. Never
# touches apt or sudo, and never restarts the server.
refresh_rex_remote() {
    if [ "${DOTS_SKIP_REX:-0}" = 1 ]; then
        log_info "Rex: skipped because DOTS_SKIP_REX=1."
        return 0
    fi
    case "$(uname)" in
        Darwin) refresh_rex_mac; return 0 ;;
        Linux) ;;
        *) log_info "Rex: nothing to update on $(uname)."; return 0 ;;
    esac
    # full implies remote, and setup skips Rex on hosts it can't serve (armhf,
    # no apt), so a missing package is a hint, not a failure.
    if [ ! -r "$REX_USER_UNIT" ]; then
        rex_not_installed_hint
        return 0
    fi
    rex_user_manager_ready || return 0
    configure_rex_tailscale_linux refresh
}

rex_not_installed_hint() {
    local arch=""
    if command_exists dpkg; then
        arch=$(dpkg --print-architecture 2>/dev/null) || arch=""
    fi
    case "$arch" in
        amd64|arm64)
            log_warning "Rex: $REX_USER_UNIT not found, so Rex is not installed. Run ./setup.sh --profile remote to install it."
            ;;
        '')
            log_info "Rex: not installed. Setup installs it only on apt systems (amd64, arm64)."
            ;;
        *)
            log_info "Rex: not installed. Rex has no package for $arch (amd64 and arm64 only), so there is nothing to update."
            ;;
    esac
}

# The setup steps are printed by setup; update only reports a pending
# sign-in, or a one-line reminder when the app is missing.
refresh_rex_mac() {
    if [ -d /Applications/Rex.app ] || [ -d "$HOME/Applications/Rex.app" ]; then
        rex_report_tailscale_login "$REX_MAC_CLI"
    else
        log_info "Rex: Rex for Mac is not installed. ./setup.sh --profile remote says how to get it."
    fi
}
