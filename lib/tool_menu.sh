#!/usr/bin/env bash

tools::zsh() {
    menu::review 'Zsh history and completion' \
        'Startup file' '~/.zshrc (respects ZDOTDIR)' \
        History 'Keep 1,000,000 commands' \
        Completion 'Menu with case-insensitive fallback' \
        Keys 'Ctrl+R searches history; Ctrl+P and Ctrl+N match prefixes'
}

tools::starship() {
    local first=Frappe
    cli::utf8 && first='Frappé'
    local -a names=("$first" Latte Macchiato Mocha 'Keep my Starship config')
    local -a flavors=(frappe latte macchiato mocha keep)
    local preset

    if (( $1 == 0 )); then
        menu::page select 'Starship prompt' "$MENU_INDEX" '' "${names[@]}"
        return
    fi

    flavor="${flavors[MENU_FOCUS[0]]}"
    preset="Catppuccin ${names[MENU_FOCUS[0]]}"
    [[ "$flavor" != keep ]] || preset='Keep current settings'

    menu::review 'Starship prompt' \
        Preset "$preset" Config "${STARSHIP_CONFIG:-~/.config/starship.toml}" \
        Shell 'Enable Starship in Zsh' \
        Install 'Starship and Zsh if missing'
}

tools::pyenv() {
    local -a choices=('My login shell' 'Both Bash and Zsh')

    if (( $1 == 0 )); then
        menu::page select 'Initialize pyenv in' "$MENU_INDEX" '' "${choices[@]}"
        return
    fi

    menu::review pyenv \
        Root 'Install or update ~/.pyenv' \
        Shells "${choices[MENU_FOCUS[0]]}" \
        Packages 'Install missing build dependencies with apt'
}

tools::dependencies() {
    local -a choices=('Leave PATH alone' 'Add ~/idapro-9.0 to PATH')

    if (( $1 == 0 )); then
        menu::page select 'IDA Pro 9.0 shell setup' "$MENU_INDEX" '' "${choices[@]}"
        return
    fi

    menu::review 'IDA Pro 9.0 dependencies' \
        'Apt packages' 'libxcb-cursor0 and qtwayland5' \
        PATH "${choices[MENU_FOCUS[0]]}"
}

tools::python() {
    local -a build=('Reuse a matching build' 'Rebuild the IDA Python version')
    local -a output=('Normal' 'Verbose build log')

    case "$1" in
        0)
            menu::input 'Python version' 'Latest stable Python 3' "$version" version
            version="$MENU_VALUE"
        ;;
        1)
            menu::input 'IDA directory' 'Auto-detect IDA' "$directory" path
            directory="$MENU_VALUE"
        ;;
        2) menu::page select 'Python build' "$MENU_INDEX" '' "${build[@]}" ;;
        3) menu::page select 'Build output' "$MENU_INDEX" '' "${output[@]}" ;;
        4)
            menu::review 'Python for IDA Pro' \
                Python "${version:-Latest stable Python 3}" \
                'IDA directory' "${directory:-Automatic}" \
                Build "${build[MENU_FOCUS[2]]}" Output "${output[MENU_FOCUS[3]]}" \
                Action 'Register pyenv build with idapyswitch'
        ;;
    esac
}

tools::tpm() {
    local -a choices=('Systemd default' 'Bind to PCR 7')
    local MENU_QUESTION='Continue to volume selection?' MENU_ACCEPT='Select volume with sudo'

    if (( $1 == 0 )); then
        menu::page select 'TPM2 PCR policy' "$MENU_INDEX" 'Keep your recovery key handy.' "${choices[@]}"
        return
    fi

    menu::review 'TPM2 disk unlock' \
        'PCR policy' "${choices[MENU_FOCUS[0]]}" \
        'Next step' 'Inspect LUKS2 volumes with sudo' \
        Confirmation 'Review enrollment and boot changes separately before applying'
}
