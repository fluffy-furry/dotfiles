#!/usr/bin/env bash
set -euo pipefail

source "$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/../lib/setup.sh"

ADD_PATH=false
DEPS=(libxcb-cursor0 qtwayland5)

PROFILE_TOOL=ida
REMOVE_TITLE='Remove IDA from PATH'
KEEP='IDA, system packages and other startup settings'

source "$LIB_DIR/profiles.sh"
source "$LIB_DIR/tool_menu.sh"
if [[ "${1:-}" == --help || "${1:-}" == -h ]]; then
    profile::usage 'Install the Linux dependencies for IDA Pro 9.0.' \
        '    --path' 'add ~/idapro-9.0 to PATH'
fi
common::user_setup "$@"

profile::settings() {
    [[ "$1" == - ]] || cli::die 'Invalid IDA PATH record.'
    BLOCK='export PATH="$PATH:$HOME/idapro-9.0"'
}

profile::external() {
    grep -Eq '^[[:blank:]]*(export[[:blank:]]+)?PATH=.*idapro-9\.0([/:"[:blank:]]|$)' <<< "$ORIGINAL"
}

profile::status() {
    local package count=0
    for package in "${DEPS[@]}"; do
        if [[ "$(dpkg-query -W -f='${db:Status-Status}' "$package" 2>/dev/null || true)" == installed ]]; then
            count=$((count + 1))
        fi
    done
    printf '%s/%s packages' "$count" "${#DEPS[@]}"
    if (( PROFILE_COUNT )); then printf ', PATH enabled'; fi
    if (( PROFILE_KEPT )); then printf ', %s protected' "$PROFILE_KEPT"; fi
    printf '\n'
}

for file in "$ZSHRC" "$HOME/.bashrc" "$HOME/.profile"; do profile::add "$file"; done
profile::run 'IDA Pro 9.0 dependencies' tools::dependencies 1 'Install dependencies' "$@"

if [[ "$ADD_PATH" == true ]]; then profile::lock; fi
cli::step 'Updating package index'
common::run_privileged apt-get update

cli::step "Installing ${DEPS[*]}"
common::run_privileged apt-get install -y "${DEPS[@]}"
cli::success 'Install dependencies'

if [[ "$ADD_PATH" == false ]]; then
    cli::summary 'IDA Pro dependencies installed'
    exit 0
fi

for i in "${!PROFILES[@]}"; do
    if [[ -f "${PROFILES[i]}" ]]; then profile::apply "$i"; fi
done
change::commit
cli::summary 'IDA Pro dependencies installed'
