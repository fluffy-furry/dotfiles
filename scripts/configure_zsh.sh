#!/usr/bin/env bash
set -euo pipefail

source "$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/../lib/setup.sh"

PROFILE_TOOL=zsh
REMOVE_TITLE='Remove Zsh settings'
KEEP='History and other shell settings'

source "$LIB_DIR/profiles.sh"
source "$LIB_DIR/tool_menu.sh"
if [[ "${1:-}" == --help || "${1:-}" == -h ]]; then
    profile::usage 'Configure Zsh history and completion.'
fi
common::user_setup "$@"

profile::settings() {
    [[ "$1" == - ]] || cli::die 'Invalid Zsh record.'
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

profile::external() {
    [[ "$ORIGINAL" == *'history-beginning-search-backward'* && "$ORIGINAL" == *'zsh/complist'* ]]
}

profile::status() {
    case "$PROFILE_STATE" in
        managed) printf 'Configured\n' ;;
        external) printf 'Configured, protected\n' ;;
        absent) printf 'Not configured\n' ;;
        *) printf 'Check Zsh settings, %s\n' "$PROFILE_STATE" ;;
    esac
}

profile::add "$ZSHRC"
profile::run 'Zsh history and completion' tools::zsh 0 'Configure Zsh' "$@"

command -v zsh >/dev/null 2>&1 || cli::die 'Install Zsh, then rerun this script.'
profile::lock
profile::apply 0
change::commit
cli::summary 'Zsh configured'
cli::detail 'Start a new Zsh session with: exec zsh'
