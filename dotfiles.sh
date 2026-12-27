#!/usr/bin/env bash
set -euo pipefail

ROOT="$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
source "$ROOT/lib/cli.sh"
source "$ROOT/lib/menu.sh"

TOOLS=()
TITLES=()
MENU_PANELS=()

launcher::register() {
    TOOLS+=("$ROOT/scripts/$1.sh")
    TITLES+=("$2")
    MENU_ADDRESSES+=("$3")
    MENU_BYTES+=("$4")
}

launcher::register install_starship 'Starship' 0x1337 'de ad be ef 13 37'

# feedface and cafebabe open Mac programs. 90 is the x86 instruction that does nothing.
launcher::register install_fonts 'Fonts' 0xface 'fe ed fa ce f0 0d'
launcher::register install_ida_pro_python 'Python for IDA Pro' 0xc0de 'ca fe ba be 90 90'

# Every script prints a short state on its first --status line. Ask them all at once.
launcher::refresh() {
    local index status details

    for index in "${!TOOLS[@]}"; do
        "${TOOLS[index]}" --status > "$LAUNCHER_FOLDER/$index" 2>/dev/null &
    done

    wait

    for index in "${!TOOLS[@]}"; do
        status=''
        details=''

        {
            IFS= read -r status || true
            IFS= read -r -d '' details || true
        } < "$LAUNCHER_FOLDER/$index"

        case "$status" in
            Installed) MENU_STATES[index]=on ;;
            'Not installed') MENU_STATES[index]=off ;;
            *) MENU_STATES[index]=part ;;
        esac

        # The tag already says it when a tool is simply installed.
        if [[ "$status" != Installed ]]; then
            details="status ${status:-Check failed}"$'\n'"$details"
        fi

        MENU_PANELS[index]="${details%$'\n'}"
    done
}

launcher::status() {
    local index

    for index in "${!TOOLS[@]}"; do
        printf '%s: ' "${TITLES[index]}"
        "${TOOLS[index]}" --status || true
    done
}

launcher::list() {
    local index

    for index in "${!TOOLS[@]}"; do
        printf '%-20s %q\n' "${TITLES[index]}" "${TOOLS[index]}"
    done
}

launcher::leave() {
    stty "$LAUNCHER_TTY" || true
    printf '\033[?25h' >&2

    if [[ "${LAUNCHER_SCREEN:-false}" == true ]]; then
        printf '\033[?1049l' >&2
    fi

    rm -rf -- "${LAUNCHER_FOLDER:?}"
}

# Keep a script's output on screen until the user has read it.
launcher::pause() {
    LAUNCHER_SCREEN=false

    # Mode 47 leaves the cursor alone if the script already switched back. 1049 would move it.
    printf '\033[?47l\033[?25h\n  press any key ' >&2

    stty -icanon -echo min 0 time 1
    menu::drain
    MENU_KEY=tick

    while [[ "$MENU_KEY" == tick ]]; do
        menu::read_key
    done

    printf '\r\033[K' >&2
    stty "$LAUNCHER_TTY"
}

launcher::run() {
    local tool="$1" rc=0

    screen::close keep

    # Keys pressed during a long build would show up in the middle of its output.
    stty -echo

    # Keep the launcher running when Ctrl+C stops the script.
    trap : INT
    "$tool" --from-menu || rc=$?
    trap 'exit 130' INT
    stty "$LAUNCHER_TTY"

    case "$rc" in
        21) ;;
        22) exit 0 ;;
        *) launcher::pause ;;
    esac
}

launcher::menu() {
    local choice=0

    menu::require_terminal 'Use --status or --list.'

    LAUNCHER_FOLDER="$(mktemp -d)"
    LAUNCHER_TTY="$(stty -g)"
    trap launcher::leave EXIT
    trap 'exit 129' HUP
    trap 'exit 130' INT
    trap 'exit 143' TERM

    launcher::refresh

    while true; do
        LAUNCHER_SCREEN=true
        screen::open
        menu::page home '' "$choice" "${TITLES[@]}"
        choice=$MENU_INDEX

        if [[ "$MENU_ACTION" != next ]]; then
            screen::close keep

            return
        fi

        launcher::run "${TOOLS[choice]}"
        launcher::refresh
    done
}

main() {
    case "${1:-}" in
        '')
            [[ "$(uname -s)" == Darwin ]] || cli::die 'This only runs on macOS.'
            launcher::menu
        ;;

        --status) launcher::status ;;
        --list) launcher::list ;;

        -h|--help)
            cli::usage './dotfiles.sh [options]' 'Set up a Mac.' \
                '--status' 'check what is installed' \
                '--list' 'show the scripts behind the menu'
        ;;

        *) cli::die "Unknown option: $1" ;;
    esac
}

main "$@"
