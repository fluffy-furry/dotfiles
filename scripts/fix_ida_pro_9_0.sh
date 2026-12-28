#!/usr/bin/env bash
set -euo pipefail

source "$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/../lib/setup.sh"
source "$LIB_DIR/profiles.sh"
source "$LIB_DIR/state.sh"

PROFILE_TOOL=ida
REMOVE_TITLE='Remove from PATH & app list'
MODE=menu
ADD_LIBRARIES=true
ADD_PATH=false
ADD_APP=false

profile::block() {
    BLOCK='export PATH="$PATH:$HOME/idapro-9.0"'
}

profile::is_personal() {
    grep -Eq '^[[:blank:]]*(export[[:blank:]]+)?PATH=.*idapro-9\.0([/:"[:blank:]]|$)' <<< "$CONTENT"
}

ida::usage() {
    cli::usage './scripts/fix_ida_pro_9_0.sh [options]' 'Set up IDA Pro 9.0.' \
        '--path' 'add ~/idapro-9.0 to PATH' \
        '--app' 'add IDA to the app list' \
        '--remove' 'undo --path and --app' \
        '--yes' 'skip the prompts' \
        '--status' 'show the current setup'
}

ida::status() {
    local package count=0

    packages::resolve ida

    for package in "${PACKAGES[@]}"; do
        if distro::installed "$package"; then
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

    if [[ -f "$APP_FILE" ]]; then
        cli::detail "$APP_FILE: in the app list"
    fi
}

ida::write_app() {
    local icon="$IDA_DIR/appico.png" file

    for file in "$IDA_DIR"/appico*.png; do
        if [[ -f "$file" ]]; then
            icon="$file"
        fi
    done

    if [[ -f "$APP_FILE" ]] && ! state::created ida-app "$APP_FILE"; then
        cli::detail "$APP_FILE is your own, so it stays as it is"

        return
    fi

    mkdir -p -- "${APP_FILE%/*}"

    # TryExec hides the entry while IDA is not there.
    cat > "$APP_FILE" <<APP
[Desktop Entry]
Type=Application
Name=IDA Pro 9.0
GenericName=Disassembler
Comment=Disassemble and debug programs
TryExec=$IDA_DIR/ida
Exec="$IDA_DIR/ida" %f
Path=$IDA_DIR
Icon=$icon
Terminal=false
Categories=Development;Debugger;
APP

    state::remember ida-app "$APP_FILE"
    cli::success "$APP_FILE"

    if [[ ! -x "$IDA_DIR/ida" ]]; then
        cli::warn "IDA shows up once $IDA_DIR/ida exists."
    fi
}

ida::remove_page() {
    local -a FIELDS=()

    profile::add_fields Edit managed

    if [[ "$OWNS_APP" == true ]]; then
        FIELDS+=(Delete "$APP_FILE")
    fi

    menu::confirm "$REMOVE_TITLE" "${FIELDS[@]}"
}

ida::remove() {
    profile::remove

    if [[ "$OWNS_APP" == true ]]; then
        rm -f -- "$APP_FILE"
        state::forget ida-app
        cli::success "deleted $APP_FILE"
    fi
}

ida::page() {
    local step="$1"
    local -a FIELDS=()

    if (( step == 0 )); then
        if (( ${#MENU_CHECKED[@]} == 0 )); then
            MENU_CHECKED=(1 0 0)
        fi

        menu::page multi 'Set up IDA Pro 9.0' "$MENU_INDEX" \
            'Install libraries' \
            'Add to PATH' \
            'Add to app list'

        ADD_LIBRARIES=false
        ADD_PATH=false
        ADD_APP=false

        (( ${MENU_CHECKED[0]:-0} == 0 )) || ADD_LIBRARIES=true
        (( ${MENU_CHECKED[1]:-0} == 0 )) || ADD_PATH=true
        (( ${MENU_CHECKED[2]:-0} == 0 )) || ADD_APP=true

        return
    fi

    if [[ "$ADD_LIBRARIES" == true ]]; then
        packages::resolve ida
        FIELDS+=(Packages "${PACKAGES[*]}")
    fi

    if [[ "$ADD_PATH" == true ]]; then
        profile::add_fields Edit absent
    fi

    if [[ "$ADD_APP" == true ]]; then
        FIELDS+=(App "$APP_FILE")
    fi

    menu::confirm 'Set up IDA Pro 9.0' "${FIELDS[@]}"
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

    IDA_DIR="$HOME/idapro-9.0"
    APP_FILE="$HOME/.local/share/applications/ida-pro-9.0.desktop"
    OWNS_APP=false

    if state::created ida-app "$APP_FILE"; then
        OWNS_APP=true
        CAN_REMOVE=true
    fi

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
            --app) ADD_APP=true ;;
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

    menu::wizard "$MODE" 'Set up IDA Pro 9.0' \
        Install ida::page 1 \
        "$REMOVE_TITLE" ida::remove_page 0

    cli::start 'IDA Pro 9.0'

    if [[ "$OPERATION" == remove ]]; then
        ida::remove

        return
    fi

    if [[ "$ADD_LIBRARIES" == true ]]; then
        packages::require ida

        if (( ${#MISSING[@]} == 0 )); then
            cli::detail 'Libraries already installed'
        fi
    fi

    if [[ "$ADD_PATH" == true ]]; then
        for index in "${!PROFILE_FILES[@]}"; do
            profile::install "$index"
        done
    fi

    if [[ "$ADD_APP" == true ]]; then
        ida::write_app
    fi
}

main "$@"
