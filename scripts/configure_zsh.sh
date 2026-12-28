#!/usr/bin/env bash
set -euo pipefail

source "$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/../lib/setup.sh"
source "$LIB_DIR/profiles.sh"

PROFILE_TOOL=zsh
REMOVE_TITLE='Remove Zsh settings'
MODE=menu

profile::block() {
    IFS= read -r -d '' BLOCK <<'ZSH' || true
HISTFILE="${HISTFILE:-${ZDOTDIR:-$HOME}/.zsh_history}"
HISTSIZE=1000000
SAVEHIST=1000000

setopt APPEND_HISTORY EXTENDED_HISTORY

if [[ ! -o SHARE_HISTORY && ! -o INC_APPEND_HISTORY_TIME ]]; then
    setopt INC_APPEND_HISTORY
fi

if (( ! ${+functions[compdef]} )); then
    autoload -Uz compinit
    compinit
fi

zmodload zsh/complist
zstyle ':completion:*' menu select
zstyle ':completion:*' matcher-list '' 'm:{a-zA-Z}={A-Za-z}'

bindkey '^R' history-incremental-search-backward
bindkey '^P' history-beginning-search-backward
bindkey '^N' history-beginning-search-forward
ZSH

    BLOCK="${BLOCK%$'\n'}"
}

profile::is_personal() {
    [[ "$CONTENT" == *history-beginning-search-backward* && "$CONTENT" == *zsh/complist* ]]
}

zsh::usage() {
    cli::usage './scripts/configure_zsh.sh [options]' 'Set up Zsh history and completion.' \
        '--remove' 'remove these settings' \
        '--yes' 'do not ask' \
        '--status' 'check the current setup'
}

zsh::status() {
    if profile::enabled; then
        printf 'Installed\n'
    else
        printf 'Not installed\n'
    fi

    profile::print
}

zsh::page() {
    menu::confirm 'Set up Zsh history & completion' \
        Edit "$ZSHRC" \
        History '1,000,000 lines' \
        Tab 'menu, ignores case' \
        Ctrl+R 'search' \
        Ctrl+P/N 'previous / next match'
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

            *) cli::die "Unknown option: $1" ;;
        esac

        shift
    done

    if [[ "$OPERATION" == remove && "$CAN_REMOVE" == false ]]; then
        printf 'Nothing to remove.\n'

        return
    fi

    menu::wizard "$MODE" 'Set up Zsh history & completion' \
        Update zsh::page 0 \
        Remove profile::remove_page 0

    cli::start Zsh

    if [[ "$OPERATION" == remove ]]; then
        profile::remove

        return
    fi

    packages::require zsh
    profile::install 0
    profile::finish
}

main "$@"
