#!/usr/bin/env bash
set -euo pipefail

ROOT="$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
source "$ROOT/lib/cli.sh"

tools=()
titles=()
groups=()
results=()

menu::register() {
    local i=$(( ${#tools[@]} + 1 ))

    tools[i]="$1"
    titles[i]="$2"
    groups[i]="${3:-}"
}

menu::register configure_zsh          'Zsh history and completion' Terminal
menu::register install_starship       'Starship prompt'
menu::register install_fonts          'Fonts'

menu::register install_pyenv          'pyenv' Development
menu::register fix_ida_pro_9_0        'IDA Pro 9.0 dependencies'
menu::register install_ida_pro_python 'Python for IDA Pro'

menu::register configure_tpm          'TPM2 disk unlock' System

# Only the preview is shell-escaped. The launcher executes the original argument array.
menu::command() {
    local name="$1"
    shift

    program=("$ROOT/scripts/$name.sh")

    if [[ "$name" == configure_tpm && "$EUID" -ne 0 ]]; then
        program=(sudo -- "${program[@]}")
    fi

    printf -v standalone '%q ' "${program[@]}" "$@"
    standalone="${standalone% }"
}

menu::show() {
    local i result color standalone
    local -a program

    cli::measure

    for i in "${!tools[@]}"; do
        if [[ -n "${groups[i]}" ]]; then
            cli::section "${groups[i]}"
        fi

        result="${results[i]:-}"

        if [[ -n "$result" ]]; then
            case "$result" in
                ok*)     color='1;32' ;;
                failed*) color='1;31' ;;
                *)       color='1;33' ;;
            esac

            cli::status "  $i) " "${titles[i]}" "$result" "$color"
        else
            cli::option "$i" "${titles[i]}"
        fi

        if [[ "${1:-}" == --list ]]; then
            case "${tools[i]}" in
                install_fonts) menu::command install_fonts --list ;;
                *)             menu::command "${tools[i]}" ;;
            esac

            cli::detail "  $standalone"
        fi
    done
}

menu::read() {
    cli::prompt "$1"

    if ! IFS= read -r REPLY; then
        printf '\n' >&2
        exit 0
    fi

    case "$REPLY" in
        q|Q) exit 0 ;;
        b|B) return 1 ;;
    esac
}

menu::pick() {
    local prompt="$1" label n=0
    shift

    for label in "$@"; do
        n=$((n + 1))
        cli::option "$n" "$label"
    done

    while menu::read "$prompt"; do
        if [[ "$REPLY" =~ ^[1-9]$ ]] && (( REPLY <= n )); then
            return 0
        fi

        cli::warn 'Choose a number from the list or press b to go back.'
    done

    return 1
}

menu::fonts() {
    local id label selected
    local -a labels=()

    if (( BASH_VERSINFO[0] < 4 )); then
        cli::error 'The font installer needs Bash 4 or newer.'
        return 1
    fi

    source "$ROOT/lib/font_catalog.sh"

    for id in "${FONT_IDS[@]}"; do
        label="${FONT_LABEL[$id]}"

        if [[ "$id" == sf-mono ]]; then
            label+=' and Terminal'
        fi

        labels+=("$label")
    done

    menu::pick 'Font:' "${labels[@]}" 'All fonts' || return
    selected="${FONT_IDS[REPLY - 1]:-all}"

    menu::pick 'Install for:' 'My account' 'All users with sudo' || return

    if [[ "$REPLY" == 2 ]]; then
        args+=(--system)
    else
        args+=(--user)
    fi

    if [[ "$selected" == all || "$selected" == apple-emoji ]]; then
        menu::pick 'Emoji preference:' 'Leave fontconfig alone' 'Prefer Apple Color Emoji' || return

        if [[ "$REPLY" == 1 ]]; then
            args+=(--no-set-default)
        fi
    fi

    args+=("$selected")
}

menu::python() {
    cli::detail 'Requires pyenv. Building Python can take several minutes.'

    while true; do
        menu::read 'Python version [latest stable 3]:' || return
        [[ -n "$REPLY" ]] || break

        if [[ "$REPLY" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]]; then
            args+=("$REPLY")
            break
        fi

        cli::warn 'Enter a version such as 3.12 or 3.12.5.'
    done

    menu::read 'IDA directory [auto-detect]:' || return

    if [[ -n "$REPLY" ]]; then
        args+=(--ida-dir "$REPLY")
    fi

    menu::pick 'Build:' 'Reuse a matching build if present' 'Rebuild the IDA Python version' || return

    if [[ "$REPLY" == 2 ]]; then
        args+=(--rebuild)
    fi

    menu::pick 'Output:' 'Normal' 'Verbose build log' || return

    if [[ "$REPLY" == 2 ]]; then
        args+=(--verbose)
    fi
}

menu::prepare() {
    case "$1" in
        configure_zsh)
            cli::detail 'Enable completion menus. Keep up to 1,000,000 commands in history.'
            cli::detail 'Ctrl+R searches history. Ctrl+P and Ctrl+N match the command prefix.'
        ;;

        install_starship)
            cli::detail 'Install Starship and enable the Catppuccin Frappé prompt in Zsh.'
            cli::detail 'Missing tools may need apt. Icons need a Nerd Font.'
        ;;

        install_fonts)
            menu::fonts || return
        ;;

        install_pyenv)
            cli::detail 'Install missing build packages with apt. Install or update ~/.pyenv.'
            menu::pick 'Initialize pyenv in:' 'My login shell' 'Both Bash and Zsh' || return

            if [[ "$REPLY" == 2 ]]; then
                args+=(--all-shells)
            fi
        ;;

        fix_ida_pro_9_0)
            cli::detail 'Install libxcb-cursor0 and qtwayland5 with apt.'
            menu::pick 'Shell setup:' 'Leave PATH alone' 'Add ~/idapro-9.0 to PATH' || return

            if [[ "$REPLY" == 2 ]]; then
                args+=(--path)
            fi
        ;;

        install_ida_pro_python)
            menu::python || return
        ;;

        configure_tpm)
            cli::detail 'Select a LUKS2 volume after sudo. Review boot changes before enrollment.'
            cli::warn 'Keep your recovery key handy.'

            menu::pick 'PCR policy:' 'Systemd default' 'Bind to PCR 7' || return

            if [[ "$REPLY" == 2 ]]; then
                args+=(--pcr7)
            fi
        ;;
    esac
}

menu::run() {
    local i="$1" name="${tools[$1]}" standalone start rc=0
    local -a args=(--from-menu) program

    cli::section "${titles[i]}"
    cli::detail 'b) Back to menu    q) Quit'
    menu::prepare "$name" || return 0

    menu::command "$name" "${args[@]:1}"
    cli::field 'Standalone' "$standalone"

    while true; do
        menu::read 'Run this tool? [y/N]' || return 0

        case "$REPLY" in
            [yY]|[yY][eE][sS]) break ;;
            ''|[nN]|[nN][oO])  return 0 ;;
            *)                 cli::warn 'Enter y or n.' ;;
        esac
    done

    if [[ "$(uname -s)" != Linux ]]; then
        cli::error 'Run this tool on Linux.'
        return 0
    fi

    # A child owns its traps, strict mode, locks and umask. Keep its terminal attached.
    start=$SECONDS
    "${program[@]}" "${args[@]}" || rc=$?

    case "$name:$rc" in
        *:0)              results[i]="ok  $((SECONDS - start))s" ;;
        configure_tpm:20) results[i]=cancelled ;;
        configure_tpm:21) results[i]=unchanged ;;
        *)                results[i]="failed  $rc" ;;
    esac
}

main() {
    (( $# <= 1 )) || cli::die 'Use --list or --help, or run without arguments.'

    case "${1:-}" in
        -h|--help)
            cli::usage './dotfiles.sh [options]' \
                'Choose a Linux setup tool. Review its options before running it.' \
                '    --list' 'show tools and standalone commands'
            return
        ;;

        --list)
            menu::show --list
            return
        ;;

        '') ;;
        *) cli::die "Unknown option: $1" ;;
    esac

    [[ -t 0 && -t 1 && -t 2 ]] || cli::die 'The menu needs a terminal. Use --list for standalone commands.'

    cli::measure
    cli::logo

    while true; do
        menu::show
        printf '\n'
        cli::option q 'Quit'

        menu::read 'Choose a tool:' || continue

        if [[ "$REPLY" =~ ^[1-9]$ ]] && (( REPLY <= ${#tools[@]} )); then
            menu::run "$REPLY"
        else
            cli::warn 'Choose a tool by number or press q to quit.'
        fi
    done
}

main "$@"
