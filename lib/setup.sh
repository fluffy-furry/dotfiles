#!/usr/bin/env bash

LIB_DIR="$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
source "$LIB_DIR/cli.sh"
source "$LIB_DIR/menu.sh"
source "$LIB_DIR/packages.sh"
source "$LIB_DIR/distro.sh"

OPERATION=install
CAN_REMOVE=false

if [[ "${1:-}" == --from-menu ]]; then
    UI_EMBEDDED=true

    # The launcher left its screen up. Close it if setup fails before the first page.
    SCREEN_OPEN=true
    shift
fi

common::require_linux() {
    [[ "$(uname -s)" == Linux ]] || cli::die 'This only runs on Linux.'
}

common::run_privileged() {
    if (( EUID == 0 )); then
        "$@"
    else
        sudo -- "$@"
    fi
}

# Switch back to the user who called sudo, so root does not end up owning their files.
common::user_setup() {
    common::require_linux

    if (( EUID == 0 )) && [[ -n "${SUDO_USER:-}" ]]; then
        [[ "$(id -u -- "$SUDO_USER")" =~ ^[1-9][0-9]*$ ]] || cli::die 'Run this as your normal user.'

        if [[ "$UI_EMBEDDED" == true ]]; then
            set -- --from-menu
        fi

        exec sudo -H -u "$SUDO_USER" -- "$0" "$@"
    fi

    if (( EUID == 0 )) && [[ "${1:-}" != --status ]]; then
        cli::die 'Run this as your normal user.'
    fi

    [[ "${HOME:-}" == /* && "$HOME" != / ]] || cli::die 'HOME is not set to a folder.'
}
