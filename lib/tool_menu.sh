#!/usr/bin/env bash

tools::zsh() {
    menu::review 'Zsh history and completion' \
        'Startup file' "$ZSHRC" \
        History 'Keep 1,000,000 commands' \
        Completion 'Menu with case-insensitive fallback' \
        Keys 'Ctrl+R searches history; Ctrl+P and Ctrl+N match prefixes'
}

tools::pyenv() {
    local -a choices=('My login shell' 'Both Bash and Zsh')
    if (( $1 == 0 )); then
        menu::page select 'Initialize pyenv in' "$MENU_INDEX" "${choices[@]}"
        if (( MENU_INDEX )); then CONFIGURE_ALL_SHELLS=true; else CONFIGURE_ALL_SHELLS=false; fi
        return
    fi

    local shells="${SHELL_NAME:-Unknown login shell}"
    if [[ "$CONFIGURE_ALL_SHELLS" == true ]]; then shells="${choices[1]}"; fi
    menu::review pyenv Root 'Install or update ~/.pyenv' Shells "$shells" \
        Packages 'Install missing build dependencies with apt'
}

tools::dependencies() {
    local -a choices=('Leave PATH alone' 'Add ~/idapro-9.0 to PATH')
    if (( $1 == 0 )); then
        menu::page select 'IDA Pro 9.0 shell setup' "$MENU_INDEX" "${choices[@]}"
        if (( MENU_INDEX )); then ADD_PATH=true; else ADD_PATH=false; fi
        return
    fi

    local path="${choices[0]}"
    if [[ "$ADD_PATH" == true ]]; then path="${choices[1]}"; fi
    menu::review 'IDA Pro 9.0 dependencies' 'Apt packages' "${DEPS[*]}" PATH "$path"
}
