#!/usr/bin/env bash

declare -a FONT_IDS=()
declare -A FONT_LABEL=()
declare -A FONT_REPOSITORY=()
declare -A FONT_ASSET=()
declare -A FONT_GLOB=()
declare -A FONT_DESTINATION=()
declare -A FONT_STYLES=()

EMOJI_CONFIG_NAME=99-dotfiles-apple-color-emoji.conf

fonts::register() {
    local id="$1"

    FONT_IDS+=("$id")
    FONT_LABEL["$id"]="$2"
    FONT_REPOSITORY["$id"]="$3"
    FONT_ASSET["$id"]="$4"
    FONT_GLOB["$id"]="$5"
    FONT_DESTINATION["$id"]="$6"
    FONT_STYLES["$id"]="$7"
}

fonts::register jetbrains-mono 'JetBrainsMono Nerd Font' 'ryanoasis/nerd-fonts' \
    'JetBrainsMono.tar.xz' 'JetBrainsMonoNerdFont-*.ttf' 'JetBrainsMonoNerd' 16

fonts::register sf-mono 'SF Mono Nerd Font' 'fluffy-flufff/SF-Mono-Nerd-Font' \
    'SFMonoNerdFont.tar.xz' 'SFMonoNerdFont-*.otf' 'SFMonoNerdFont' 12

fonts::register sf-mono-terminal 'SF Mono Terminal Nerd Font' 'fluffy-flufff/SF-Mono-Nerd-Font' \
    'SFMonoTerminalNerdFont.tar.xz' 'SFMonoTerminalNerdFont-*.ttf' 'SFMonoTerminalNerdFont' 12

fonts::register apple-emoji 'Apple Color Emoji' 'samuelngs/apple-emoji-ttf' \
    'AppleColorEmoji-Linux.ttf' 'AppleColorEmoji-Linux.ttf' 'AppleColorEmoji' 1

fonts::use_scope() {
    local data="${XDG_DATA_HOME:-}" config="${XDG_CONFIG_HOME:-}"

    SCOPE="$1"

    if [[ "$SCOPE" == system ]]; then
        INSTALL_ROOT=/usr/local/share/fonts
        EMOJI_CONFIG=/etc/fonts/conf.d/$EMOJI_CONFIG_NAME

        return
    fi

    # The XDG spec says to ignore relative paths.
    [[ "$data" == /* ]] || data="${HOME:-}/.local/share"
    [[ "$config" == /* ]] || config="${HOME:-}/.config"

    INSTALL_ROOT="${data%/}/fonts"
    EMOJI_CONFIG="${config%/}/fontconfig/conf.d/$EMOJI_CONFIG_NAME"
}
