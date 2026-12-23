#!/usr/bin/env bash
set -euo pipefail

ROOT="$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
source "$ROOT/lib/cli.sh"
source "$ROOT/lib/menu.sh"
source "$ROOT/lib/tool_menu.sh"

tools=()
titles=()
pages=()
MENU_GROUPS=()
MENU_GROUP_COLORS=()
MENU_DETAILS=()
MENU_RESULTS=()

launcher::register() {
    tools+=("$1")
    titles+=("$2")
    pages+=("$3")
    MENU_DETAILS+=("$4")
    MENU_GROUPS+=("${5:-}")
    MENU_GROUP_COLORS+=("${6:-}")
}

launcher::register configure_zsh 'Zsh history and completion' tools::zsh 'Ctrl+R search, Ctrl+P/N recall' Terminal '1;33'
launcher::register install_starship 'Starship prompt' tools::starship 'Catppuccin Powerline'
launcher::register install_fonts Fonts fonts::page 'JetBrains, SF Mono, Apple Emoji'

launcher::register install_pyenv pyenv tools::pyenv 'Python versions and shell setup' Development '1;32'
launcher::register fix_ida_pro_9_0 'IDA Pro 9.0 dependencies' tools::dependencies 'Qt packages and optional PATH'
launcher::register install_ida_pro_python 'Python for IDA Pro' tools::python 'Build and register with pyenv'

launcher::register configure_tpm 'TPM2 disk unlock' tools::tpm 'LUKS2 volumes and dracut' System '1;35'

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

# Convert the approved choices only at the process boundary. Each installer owns
# its traps, privileges and strict mode, and receives literal arguments, not shell text.
launcher::apply() {
    local i="$1" name="${tools[$1]}" start rc=0
    local -a program=("$ROOT/scripts/$name.sh") args=(--from-menu)

    if [[ "$(uname -s)" != Linux ]]; then
        cli::error 'Run this tool on Linux.'
        MENU_RESULTS[i]='failed'
        return 0
    fi

    case "$name" in
        install_starship)
            if [[ "$flavor" == keep ]]; then args+=(--keep-config); else args+=(--flavor "$flavor"); fi
        ;;
        install_fonts)
            args+=("--$SCOPE")
            [[ "$EMOJI_CONFIG" == true ]] || args+=(--no-set-default)
            args+=("${SELECTED_FONTS[@]}")
        ;;
        install_pyenv) (( MENU_FOCUS[0] == 0 )) || args+=(--all-shells) ;;
        fix_ida_pro_9_0) (( MENU_FOCUS[0] == 0 )) || args+=(--path) ;;
        install_ida_pro_python)
            [[ -z "$version" ]] || args+=("$version")
            [[ -z "$directory" ]] || args+=(--ida-dir "$directory")
            (( MENU_FOCUS[2] == 0 )) || args+=(--rebuild)
            (( MENU_FOCUS[3] == 0 )) || args+=(--verbose)
        ;;
        configure_tpm)
            (( MENU_FOCUS[0] == 0 )) || args+=(--pcr7)
            (( EUID == 0 )) || program=(sudo -- "${program[@]}")
        ;;
    esac

    cli::measure
    cli::section "${titles[i]}"
    start=$SECONDS
    "${program[@]}" "${args[@]}" || rc=$?

    case "$name:$rc" in
        *:0)              MENU_RESULTS[i]="ok  $((SECONDS - start))s" ;;
        configure_tpm:20) MENU_RESULTS[i]=cancelled ;;
        configure_tpm:21) MENU_RESULTS[i]=unchanged ;;
        *)                MENU_RESULTS[i]="failed  $rc" ;;
    esac
}

launcher::open() {
    local i="$1" flavor='' version='' directory=''
    local SCOPE EMOJI_CONFIG INSTALL_ROOT FONTCONFIG_ROOT
    local -a SELECTED_FONTS=() MENU_FOCUS=()

    if [[ "${tools[i]}" == install_fonts ]]; then
        if (( BASH_VERSINFO[0] < 4 )); then
            cli::error 'The font installer needs Bash 4 or newer.'
            return 0
        fi
        source "$ROOT/lib/font_catalog.sh"
        source "$ROOT/lib/font_menu.sh"
    fi

    menu::wizard "${pages[i]}"

    case "$MENU_ACTION" in
        quit) exit 0 ;;
        back) return 0 ;;
        cancel)
            MENU_RESULTS[i]=cancelled
            cli::outcome Cancelled 'No settings changed.'
        ;;
        apply) launcher::apply "$i" ;;
    esac
}

main() {
    local cursor=0
    (( $# <= 1 )) || cli::die 'Use --list or --help, or run without arguments.'

    case "${1:-}" in
        -h|--help)
            cli::usage './dotfiles.sh [options]' \
                'Choose a Linux setup tool and review its changes.' \
                '    --list' 'show tools and standalone commands'
            cli::detail 'Up/Down moves, Space checks a box, and A toggles all.'
            cli::detail 'Enter continues. Esc goes back one page. Q quits.'
            cli::detail 'Select Apply changes and press Enter to run. Cancel is the default.'
            return
        ;;
        --list) launcher::list; return ;;
        '') ;;
        *) cli::die "Unknown option: $1" ;;
    esac

    menu::require_terminal 'Use --list for standalone commands.'
    launcher::header

    while true; do
        menu::page home '' "$cursor" '' "${titles[@]}" Quit
        cursor=$MENU_INDEX
        [[ "$MENU_ACTION" == next && "$cursor" -lt "${#tools[@]}" ]] || return 0
        launcher::open "$cursor"
    done
}

main "$@"
