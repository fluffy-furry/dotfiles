#!/usr/bin/env bash
set -euo pipefail

source "$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/../lib/setup.sh"
source "$LIB_DIR/profiles.sh"

PROFILE_TOOL=zsh
REMOVE_TITLE='Remove Zsh settings'
MODE=menu

# To add a tweak, list it here and add its lines to profile::block.
TWEAKS=(history completion)
TWEAK_LABELS=('History' 'Completion')
TWEAK_DETAILS=('1M lines, Ctrl+R search' 'Tab menu, ignores case')
SELECTED=()

zsh::selected() {
    [[ " $1 " == *" $2 "* ]]
}

# OPTION is a list of tweaks. Without one, it is the block that older versions wrote.
profile::block() {
    local tweaks="$1"

    if ! zsh::selected "$tweaks" history && ! zsh::selected "$tweaks" completion; then
        tweaks="${TWEAKS[*]}"
    fi

    BLOCK=''

    if zsh::selected "$tweaks" history; then
        BLOCK+='HISTFILE="${HISTFILE:-${ZDOTDIR:-$HOME}/.zsh_history}"
HISTSIZE=1000000
SAVEHIST=1000000

setopt APPEND_HISTORY EXTENDED_HISTORY

if [[ ! -o SHARE_HISTORY && ! -o INC_APPEND_HISTORY_TIME ]]; then
    setopt INC_APPEND_HISTORY
fi

'
    fi

    if zsh::selected "$tweaks" completion; then
        BLOCK+='if (( ! ${+functions[compdef]} )); then
    autoload -Uz compinit
    compinit
fi

zmodload zsh/complist
zstyle '"':completion:*'"' menu select
zstyle '"':completion:*' matcher-list '' 'm:{a-zA-Z}={A-Za-z}'"'

'
    fi

    if zsh::selected "$tweaks" history; then
        BLOCK+="bindkey '^R' history-incremental-search-backward
bindkey '^P' history-beginning-search-backward
bindkey '^N' history-beginning-search-forward"
    fi

    BLOCK="${BLOCK%$'\n\n'}"
}

profile::is_personal() {
    [[ "$CONTENT" == *history-beginning-search-backward* && "$CONTENT" == *zsh/complist* ]]
}

zsh::usage() {
    cli::usage './scripts/configure_zsh.sh [options] [TWEAK...]' \
        "Set up Zsh. Tweaks: ${TWEAKS[*]}. The default is all of them." \
        '--remove' 'remove the settings' \
        '--yes' 'skip the prompts' \
        '--status' 'show the current setup'
}

zsh::status() {
    if profile::enabled; then
        printf 'Installed\n'
    else
        printf 'Not installed\n'
    fi

    profile::print
}

# Check everything at first, or what is already set up when updating.
zsh::check_defaults() {
    MENU_CHECKED=(1 1)

    if [[ "${PROFILE_STATES[0]}" == managed ]]; then
        profile::read "$ZSHRC"
        MENU_CHECKED=(0 0)

        [[ "$CONTENT" != *'SAVEHIST=1000000'* ]] || MENU_CHECKED[0]=1
        [[ "$CONTENT" != *'zmodload zsh/complist'* ]] || MENU_CHECKED[1]=1
    fi
}

zsh::page() {
    local index
    local MENU_NEXT_LABEL=install MENU_NOTE="$ZSHRC"
    local -a MENU_DETAILS=("${TWEAK_DETAILS[@]}")

    if [[ "$MODE" != menu ]]; then
        menu::confirm 'Set up Zsh' Edit "$ZSHRC" Tweaks "${SELECTED[*]}"

        return
    fi

    if (( ${#MENU_CHECKED[@]} == 0 )); then
        zsh::check_defaults
    fi

    menu::page multi 'Set up Zsh' "$MENU_INDEX" "${TWEAK_LABELS[@]}"
    [[ "$MENU_ACTION" == next ]] || return 0

    SELECTED=()

    for index in "${!TWEAKS[@]}"; do
        if [[ "${MENU_CHECKED[index]:-0}" == 1 ]]; then
            SELECTED+=("${TWEAKS[index]}")
        fi
    done

    MENU_ACTION=apply
}

main() {
    if [[ "${1:-}" == --help || "${1:-}" == -h ]]; then
        zsh::usage

        return
    fi

    common::user_setup "$@"

    profile::add "$ZSHRC"
    profile::scan

    while (( $# )); do
        case "$1" in
            --status)
                zsh::status

                return
            ;;

            --yes) MODE=yes ;;

            --remove)
                OPERATION=remove

                if [[ "$MODE" == menu ]]; then
                    MODE=review
                fi
            ;;

            -*) cli::die "Unknown option: $1" ;;

            *)
                zsh::selected "${TWEAKS[*]}" "$1" || cli::die "Unknown tweak: $1"
                SELECTED+=("$1")

                if [[ "$MODE" == menu ]]; then
                    MODE=review
                fi
            ;;
        esac

        shift
    done

    if [[ "$OPERATION" == remove && "$CAN_REMOVE" == false ]]; then
        printf 'Nothing to remove.\n'

        return
    fi

    if (( ${#SELECTED[@]} == 0 )); then
        SELECTED=("${TWEAKS[@]}")
    fi

    menu::wizard "$MODE" 'Set up Zsh' \
        Update zsh::page 0 \
        Remove profile::remove_page 0

    cli::start Zsh

    if [[ "$OPERATION" == remove ]]; then
        profile::remove

        return
    fi

    packages::require zsh
    profile::install 0 "${SELECTED[*]}"
    profile::finish
}

main "$@"
