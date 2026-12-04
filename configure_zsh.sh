#!/usr/bin/env bash
set -euo pipefail

source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/common.sh"

main() {
    local settings directory

    common::parse_no_options './configure_zsh.sh [options]' 'Configure Zsh history and completion.' "$@"
    common::require_target_user

    common::require_linux
    command -v zsh >/dev/null 2>&1 || common::die 'Install Zsh, then rerun this script.'

    common::step 'Configuring Zsh'
    common::detail "Target user: $TARGET_USER"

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

    directory="$(common::zsh_config_dir)"

    common::update_shell_config "$directory/.zshrc" \
        '# >>> Zsh settings (managed by configure_zsh.sh) >>>' \
        '# <<< Zsh settings (managed by configure_zsh.sh) <<<' "$settings" ''

    common::detail 'Use Ctrl+P and Ctrl+N to search history by command prefix.'
    common::detail 'Start a new Zsh session with: exec zsh'
    common::summary 'Enabled completion menus and history for up to 1,000,000 commands'
}

main "$@"
