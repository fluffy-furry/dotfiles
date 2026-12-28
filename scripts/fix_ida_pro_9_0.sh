#!/usr/bin/env bash
set -euo pipefail

source "$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/../lib/setup.sh"
source "$LIB_DIR/profiles.sh"

PROFILE_TOOL=ida
REMOVE_TITLE='Take IDA off PATH'
MODE=menu
ADD_PATH=false
PACKAGES=(libxcb-cursor0 qtwayland5)

profile::block() {
    BLOCK='export PATH="$PATH:$HOME/idapro-9.0"'
}

profile::is_personal() {
    grep -Eq '^[[:blank:]]*(export[[:blank:]]+)?PATH=.*idapro-9\.0([/:"[:blank:]]|$)' <<< "$CONTENT"
}

ida::usage() {
    cli::usage './scripts/fix_ida_pro_9_0.sh [options]' 'Install the libraries IDA Pro 9.0 needs.' \
        '--path' 'also add ~/idapro-9.0 to PATH' \
        '--remove' 'take IDA off PATH' \
        '--yes' 'do not ask' \
        '--status' 'check the current setup'
}

ida::status() {
    local package count=0

    for package in "${PACKAGES[@]}"; do
        if packages::installed "$package"; then
            count=$((count + 1))
        fi
    done

    if (( count == ${#PACKAGES[@]} )); then
        printf 'Installed\n'
    elif (( count > 0 )); then
        printf '%s of %s\n' "$count" "${#PACKAGES[@]}"
    else
        printf 'Not installed\n'
    fi

    profile::print
}

ida::page() {
    local step="$1"
    local -a FIELDS=()

    if (( step == 0 )); then
        menu::page select 'Fix IDA Pro 9.0 libraries' "$MENU_INDEX" 'Libraries only' 'Libraries + ~/idapro-9.0 in PATH'
        ADD_PATH=false

        if (( MENU_INDEX == 1 )); then
            ADD_PATH=true
        fi

        return
    fi

    FIELDS+=(Packages "${PACKAGES[*]}")

    if [[ "$ADD_PATH" == true ]]; then
        profile::add_fields Edit absent
    fi

    menu::confirm 'Fix IDA Pro 9.0 libraries' "${FIELDS[@]}"
}

main() {
    local file index

    if [[ "${1:-}" == --help || "${1:-}" == -h ]]; then
        ida::usage

        return
    fi

    common::user_setup "$@"

    for file in "$ZSHRC" "$HOME/.bashrc" "$HOME/.profile"; do
        if [[ -f "$file" ]]; then
            profile::add "$file"
        fi
    done

    profile::scan

    if (( $# )); then
        MODE=review
    fi

    while (( $# )); do
        case "$1" in
            --status)
                ida::status

                return
            ;;

            --path) ADD_PATH=true ;;
            --remove) OPERATION=remove ;;
            --yes) MODE=yes ;;
            *) cli::die "Unknown option: $1" ;;
        esac

        shift
    done

    if [[ "$OPERATION" == remove && "$CAN_REMOVE" == false ]]; then
        printf 'Nothing to remove.\n'

        return
    fi

    menu::wizard "$MODE" 'Fix IDA Pro 9.0 libraries' \
        Install ida::page 1 \
        "$REMOVE_TITLE" profile::remove_page 0

    cli::start 'IDA Pro 9.0'

    if [[ "$OPERATION" == remove ]]; then
        profile::remove

        return
    fi

    packages::require "${PACKAGES[@]}"

    if (( ${#MISSING[@]} == 0 )); then
        cli::detail 'Libraries already installed'
    fi

    if [[ "$ADD_PATH" == true ]]; then
        for index in "${!PROFILE_FILES[@]}"; do
            profile::install "$index"
        done
    fi
}

main "$@"
