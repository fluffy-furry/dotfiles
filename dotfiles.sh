#!/usr/bin/env bash
set -euo pipefail

ROOT="$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
source "$ROOT/lib/cli.sh"
source "$ROOT/lib/menu.sh"

tools=()
titles=()
MENU_GROUPS=()
MENU_GROUP_COLORS=()
MENU_DETAILS=()
MENU_RESULTS=()

launcher::register() {
    tools+=("$1")
    titles+=("$2")
    MENU_GROUPS+=("${3:-}")
    MENU_GROUP_COLORS+=("${4:-}")
}

launcher::register configure_zsh 'Zsh history and completion' Terminal '1;33'
launcher::register install_starship 'Starship prompt'
launcher::register install_fonts Fonts

launcher::register install_pyenv pyenv Development '1;32'
launcher::register fix_ida_pro_9_0 'IDA Pro 9.0 dependencies'
launcher::register install_ida_pro_python 'Python for IDA Pro'

launcher::register configure_tpm 'TPM2 disk unlock' System '1;35'

launcher::refresh() {
    local i status
    for i in "${!tools[@]}"; do
        status="$("$ROOT/scripts/${tools[i]}.sh" --status 2>/dev/null)" || status=Unavailable
        MENU_DETAILS[i]="${status%%$'\n'*}"
    done
}

launcher::status() {
    local i rc=0
    for i in "${!tools[@]}"; do
        cli::section "${titles[i]}"
        "$ROOT/scripts/${tools[i]}.sh" --status || rc=1
    done
    return "$rc"
}

launcher::header() {
    local distro=Linux name='' version='' key value packages='not detected' prompt='not detected' manager

    if [[ -r /etc/os-release ]]; then
        while IFS='=' read -r key value; do
            value="${value#\"}"
            value="${value%\"}"
            case "$key" in
                NAME) name="$value" ;;
                VERSION_ID) version="$value" ;;
            esac
        done < /etc/os-release
        distro="${name:-Linux}${version:+ $version}"
    fi

    for manager in apt-get dnf pacman zypper apk yum; do
        if command -v "$manager" >/dev/null 2>&1; then
            packages="$manager"
            break
        fi
    done

    # A child Bash cannot inspect its parent's prompt function. Use only shell integration hints.
    if [[ -n "${STARSHIP_SHELL:-}" && -z "${POSH_SHELL:-}" ]]; then
        prompt=Starship
    elif [[ -n "${POSH_SHELL:-}" && -z "${STARSHIP_SHELL:-}" ]]; then
        prompt='Oh My Posh'
    fi

    cli::measure
    cli::logo Shell "Bash ${BASH_VERSINFO[0]}.${BASH_VERSINFO[1]}" Distro "$distro" Packages "$packages" Prompt "$prompt"
}

launcher::list() {
    local i command

    cli::measure
    for i in "${!tools[@]}"; do
        if [[ -n "${MENU_GROUPS[i]}" ]]; then cli::section "${MENU_GROUPS[i]}"; fi
        cli::option "$((i + 1))" "${titles[i]}"

        printf -v command '%q' "$ROOT/scripts/${tools[i]}.sh"
        case "${tools[i]}" in
            install_fonts) command+=' --list' ;;
            configure_tpm) (( EUID == 0 )) || command="sudo -- $command" ;;
        esac
        cli::detail "  $command"
    done
}

launcher::open() {
    local i="$1" rc=0

    # Return an Esc lookahead on fd 3 without redirecting installer output.
    { MENU_PENDING="$("$ROOT/scripts/${tools[i]}.sh" --from-menu 3>&1 >&4 4>&-)" || rc=$?; } 4>&1
    case "$rc" in
        0)   MENU_RESULTS[i]=ok ;;
        20)  MENU_RESULTS[i]=cancelled ;;
        21)  return 0 ;;
        22)  exit 0 ;;
        23)  MENU_RESULTS[i]=unchanged ;;
        130) exit 130 ;;
        *)   MENU_RESULTS[i]="failed  $rc" ;;
    esac
}

main() {
    local cursor=0
    (( $# <= 1 )) || cli::die 'Use --status, --list or --help, or run without arguments.'

    case "${1:-}" in
        -h|--help)
            cli::usage './dotfiles.sh [options]' 'Manage Linux tweaks.' \
                '    --status' 'check installed tweaks' \
                '    --list' 'show standalone commands'
            cli::detail 'Enter opens a tool. R refreshes status. Esc goes back.'
            return
        ;;
        --status) launcher::status; return ;;
        --list) launcher::list; return ;;
        '') ;;
        *) cli::die "Unknown option: $1" ;;
    esac

    menu::require_terminal 'Use --status or --list.'
    [[ "$(uname -s)" == Linux ]] || cli::die 'Run this launcher on Linux.'
    launcher::header
    while true; do
        launcher::refresh
        menu::start_input
        menu::page home '' "$cursor" "${titles[@]}" Quit
        menu::stop_input
        cursor=$MENU_INDEX
        if [[ "$MENU_ACTION" == refresh ]]; then continue; fi
        [[ "$MENU_ACTION" == next && "$cursor" -lt "${#tools[@]}" ]] || return 0
        launcher::open "$cursor"
    done
}

main "$@"
