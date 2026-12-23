#!/usr/bin/env bash

LIB_DIR="$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
source "$LIB_DIR/cli.sh"
source "$LIB_DIR/menu.sh"
source "$LIB_DIR/remove.sh"

OPERATION=install
CAN_REMOVE=false
SETUP_LOCK=''

common::check_state() {
    local dir
    for dir in "$HOME/Library" "$HOME/Library/Application Support" "${1%/*}" "$1"; do
        [[ ! -L "$dir" && ( ! -e "$dir" || ( -d "$dir" && -O "$dir" ) ) ]] ||
            cli::die "Unsafe settings directory: $dir"
    done
}

# A lock or receipt rename must finish before the exit trap decides what to undo.
SETUP_SIGNAL=0

common::defer_signals() {
    trap 'SETUP_SIGNAL=129' HUP
    trap 'SETUP_SIGNAL=130' INT
    trap 'SETUP_SIGNAL=143' TERM
}

common::atomic() (
    trap '' HUP INT TERM
    exec "$@"
)

common::signals() {
    trap 'exit 129' HUP
    trap 'exit 130' INT
    trap 'exit 143' TERM
    (( SETUP_SIGNAL == 0 )) || exit "$SETUP_SIGNAL"
}

common::lock() {
    common::defer_signals
    if common::atomic mkdir -m 700 "$1" 2>/dev/null; then SETUP_LOCK="$1"; fi
    common::signals
    [[ -n "$SETUP_LOCK" ]] || cli::die "Another setup is running or a lock remains: $1"
}

common::unlock() {
    if [[ -n "$SETUP_LOCK" ]]; then
        rmdir "$SETUP_LOCK" || true
        SETUP_LOCK=''
    fi
}

# The launcher changes navigation, never approval or installer arguments.
if [[ "${1:-}" == --from-menu ]]; then
    (( $# == 1 )) || cli::die 'Unexpected menu arguments.'
    UI_EMBEDDED=true
    shift
fi

common::require_mac() {
    [[ "$(uname -s)" == Darwin ]] || cli::die 'This installer requires macOS.'
    (( EUID != 0 )) || cli::die 'Run this script as your user, without sudo.'
    [[ "${HOME:-}" == /* && "$HOME" != / ]] || cli::die 'Expected an absolute home directory.'
}
