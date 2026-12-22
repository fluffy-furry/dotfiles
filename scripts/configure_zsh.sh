#!/usr/bin/env bash
set -euo pipefail

source "$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/../lib/setup.sh"

main() {
    local settings directory

    cli::parse_no_options './scripts/configure_zsh.sh [options]' \
        'Configure Zsh history and completion.' "$@"

    common::require_linux
    common::require_target_user

    cli::start 'Zsh history and completion'

    command -v zsh >/dev/null 2>&1 || cli::die 'Install Zsh, then rerun this script.'
    directory="$(common::zsh_config_dir)"

    cli::field 'Startup file' "$directory/.zshrc"
    cli::field 'History' '1,000,000 commands'
    cli::field 'Completion' 'Menu with case-insensitive fallback'

    settings="$(cat <<'ZSH'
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
    )"

    common::update_shell_config zsh "$directory/.zshrc" "$settings"
    cli::success 'Update .zshrc'

    cli::summary 'Zsh configured'
    cli::detail 'Use Ctrl+P and Ctrl+N to search history by command prefix.'
    cli::detail 'Start a new Zsh session with: exec zsh'
}

main "$@"
