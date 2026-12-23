#!/usr/bin/env bash
set -euo pipefail

ROOT="$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
source "$ROOT/lib/cli.sh"
source "$ROOT/lib/menu.sh"
source "$ROOT/lib/starship.sh"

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

launcher::register install_starship 'Starship prompt' Terminal '1;33'
launcher::register install_fonts 'Nerd Fonts'
launcher::register install_ida_pro_python 'Python for IDA Pro' Development '1;32'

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
    local os=macOS brew='not found' pyenv='not found' starship='not found'
    starship::find_binary >/dev/null && starship=installed
    if [[ "$starship" == "${STARSHIP_STATUS:-}" ]]; then return; fi
    STARSHIP_STATUS="$starship"

    if command -v sw_vers >/dev/null 2>&1; then
        os="macOS $(sw_vers -productVersion)"
    fi
    command -v brew >/dev/null 2>&1 && brew=available
    command -v pyenv >/dev/null 2>&1 && pyenv=available

    cli::measure
    cli::logo System "$os" Homebrew "$brew" Starship "$STARSHIP_STATUS" pyenv "$pyenv"
}

launcher::list() {
    local i command

    cli::measure
    for i in "${!tools[@]}"; do
        if [[ -n "${MENU_GROUPS[i]}" ]]; then cli::section "${MENU_GROUPS[i]}"; fi
        cli::option "$((i + 1))" "${titles[i]}"
        printf -v command '%q' "$ROOT/scripts/${tools[i]}.sh"
        [[ "${tools[i]}" != install_fonts ]] || command+=' --list'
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
        130) exit 130 ;;
        *)   MENU_RESULTS[i]="failed  $rc" ;;
    esac
}

main() {
    local cursor=0 STARSHIP_STATUS=''
    (( $# <= 1 )) || cli::die 'Use --status, --list or --help, or run without arguments.'

    case "${1:-}" in
        -h|--help)
            cli::usage './dotfiles.sh [options]' 'Manage macOS tweaks.' \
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
    while true; do
        launcher::refresh
        launcher::header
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
