#!/usr/bin/env bash
set -euo pipefail

ROOT="$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
source "$ROOT/lib/cli.sh"
source "$ROOT/lib/menu.sh"

TOOLS=()
TITLES=()
MENU_DETAILS=()
MENU_STATES=()
MENU_GROUPS=()
MENU_TICKER='FLUFFY PRESENTS DOTFILES FOR LINUX        GREETZ TO  RAZOR 1911  FAIRLIGHT  PARADOX  CORE  TMG  ORION        '

# Puts a heading above the next script that is registered.
launcher::group() {
    MENU_GROUPS[${#TOOLS[@]}]="$1"
}

launcher::register() {
    TOOLS+=("$ROOT/scripts/$1.sh")
    TITLES+=("$2")
}

launcher::group Shell
launcher::register configure_zsh 'Set up Zsh'
launcher::register install_starship 'Install Starship prompt'
launcher::register install_fonts 'Install fonts'

launcher::group Development
launcher::register configure_git 'Set up Git signing & identity'
launcher::register install_docker 'Install Docker'
launcher::register install_pyenv 'Install pyenv'

launcher::group 'IDA Pro'
launcher::register fix_ida_pro_9_0 'Set up IDA Pro 9.0'
launcher::register install_ida_pro_python 'Install Python for IDA Pro'

launcher::group System
launcher::register configure_tpm 'Set up TPM disk unlock'
launcher::register configure_fingerprint 'Set up fingerprint for sudo'

# Start every --status before reading any, so they run in parallel.
launcher::refresh() {
    local index status
    local -a outputs=()

    for index in "${!TOOLS[@]}"; do
        exec {outputs[index]}< <("${TOOLS[index]}" --status 2>/dev/null || true)
    done

    for index in "${!TOOLS[@]}"; do
        status=''
        IFS= read -r status <&"${outputs[index]}" || true
        exec {outputs[index]}<&-

        MENU_DETAILS[index]=''

        # The mark already says installed or not.
        case "$status" in
            'Not installed') MENU_STATES[index]=off ;;
            Installed) MENU_STATES[index]=on ;;

            ''|Check\ *|*' of '*|*missing|*', not '*)
                MENU_STATES[index]=part
                MENU_DETAILS[index]="${status:-status failed}"
                MENU_DETAILS[index]="${MENU_DETAILS[index]#Installed, }"
            ;;

            *)
                MENU_STATES[index]=on
                MENU_DETAILS[index]="$status"
            ;;
        esac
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
        printf '%-32s %q\n' "${TITLES[index]}" "${TOOLS[index]}"
    done
}

launcher::leave() {
    if [[ -n "${LAUNCHER_TTY:-}" ]]; then
        stty "$LAUNCHER_TTY" || true
    fi

    printf '\033[?25h' >&2

    if [[ "${LAUNCHER_SCREEN:-false}" == true ]]; then
        printf '\033[?1049l' >&2
    fi
}

launcher::pause() {
    LAUNCHER_SCREEN=false

    # Mode 47 leaves the cursor alone if the script already switched back. 1049 would move it.
    printf '\033[?47l\033[?25h\n  Press any key.' >&2

    stty -icanon -echo
    menu::drain
    IFS= read -rsn1 -d '' _ || true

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
    launcher::refresh

    LAUNCHER_TTY="$(stty -g)"
    trap launcher::leave EXIT
    trap 'exit 129' HUP
    trap 'exit 130' INT
    trap 'exit 143' TERM

    while true; do
        LAUNCHER_SCREEN=true
        screen::open
        menu::page home setup "$choice" "${TITLES[@]}"
        choice=$MENU_INDEX

        case "$MENU_ACTION" in
            next) launcher::run "${TOOLS[choice]}" ;;

            *)
                screen::close keep

                return
            ;;
        esac

        launcher::refresh
    done
}

main() {
    case "${1:-}" in
        '')
            [[ "$(uname -s)" == Linux ]] || cli::die 'This only runs on Linux.'
            launcher::menu
        ;;

        --status) launcher::status ;;
        --list) launcher::list ;;

        -h|--help)
            cli::usage './dotfiles.sh [options]' 'Set up a Linux machine.' \
                '--status' 'show what is installed' \
                '--list' 'list the scripts'
        ;;

        *) cli::die "Unknown option: $1" ;;
    esac
}

main "$@"
