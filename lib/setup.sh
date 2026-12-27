#!/usr/bin/env bash

LIB_DIR="$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
source "$LIB_DIR/cli.sh"
source "$LIB_DIR/menu.sh"

OPERATION=install
CAN_REMOVE=false
MODE=menu

# The launcher passes this.
if [[ "${1:-}" == --from-menu ]]; then
    UI_EMBEDDED=true

    # The launcher left its screen up. Close it if setup fails before the first page.
    SCREEN_OPEN=true
    shift
fi

common::require_mac() {
    [[ "$(uname -s)" == Darwin ]] || cli::die 'This only runs on macOS.'
    (( EUID != 0 )) || cli::die 'Run this without sudo.'
    [[ "${HOME:-}" == /* && "$HOME" != / ]] || cli::die 'HOME is not set to a folder.'
}
