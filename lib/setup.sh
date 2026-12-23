#!/usr/bin/env bash

LIB_DIR="$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
source "$LIB_DIR/cli.sh"
source "$LIB_DIR/menu.sh"

OPERATION=install
CAN_REMOVE=false

# Embedded mode changes navigation, never approval.
if [[ "${1:-}" == --from-menu ]]; then
    (( $# == 1 )) || cli::die 'Unexpected menu arguments.'
    UI_EMBEDDED=true
    shift
fi

common::require_linux() {
    [[ "$(uname -s)" == Linux ]] || cli::die 'This script supports Linux only.'
}

common::run_privileged() {
    if [[ "$EUID" -eq 0 ]]; then
        "$@"
    else
        sudo -- "$@"
    fi
}

# Keep profile data, receipts and any commands they refer to outside the root process.
common::user_setup() {
    common::require_linux
    if (( EUID == 0 )) && [[ -n "${SUDO_USER:-}" ]]; then
        [[ "$(id -u -- "$SUDO_USER")" =~ ^[1-9][0-9]*$ ]] || cli::die 'Expected a non-root invoking user.'
        if [[ "$UI_EMBEDDED" == true ]]; then set -- --from-menu; fi
        exec sudo -H -u "$SUDO_USER" -- "$0" "$@"
    fi
    if (( EUID == 0 )) && [[ "${1:-}" != --status ]]; then
        cli::die 'Run as your user or with sudo from your account.'
    fi
    [[ "${HOME:-}" == /* && "$HOME" != / ]] || cli::die 'Expected an absolute home directory.'
}
