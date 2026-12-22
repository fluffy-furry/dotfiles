#!/usr/bin/env bash

declare -a FONT_IDS=()
declare -A FONT_LABEL=()
declare -A FONT_REPOSITORY=()
declare -A FONT_ASSET=()
declare -A FONT_GLOB=()
declare -A FONT_DESTINATION=()

fonts::register() {
    local id="$1"

    FONT_IDS+=("$id")
    FONT_LABEL["$id"]="$2"
    FONT_REPOSITORY["$id"]="$3"
    FONT_ASSET["$id"]="$4"
    FONT_GLOB["$id"]="$5"
    FONT_DESTINATION["$id"]="$6"
}

fonts::register_catalog() {
    fonts::register jetbrains-mono 'JetBrainsMono Nerd Font' 'ryanoasis/nerd-fonts' \
        'JetBrainsMono.tar.xz' 'JetBrainsMonoNerdFont-*.ttf' 'JetBrainsMonoNerd'

    fonts::register sf-mono 'SF Mono Nerd Font' 'fluffy-flufff/SF-Mono-Nerd-Font' \
        'SFMonoNerdFont.tar.xz' 'SFMonoNerdFont-*.otf' 'SFMonoNerdFont'

    fonts::register sf-mono-terminal 'SF Mono Terminal Nerd Font' 'fluffy-flufff/SF-Mono-Nerd-Font' \
        'SFMonoTerminalNerdFont.tar.xz' 'SFMonoTerminalNerdFont-*.ttf' 'SFMonoTerminalNerdFont'

    fonts::register apple-emoji 'Apple Color Emoji' 'samuelngs/apple-emoji-ttf' \
        'AppleColorEmoji-Linux.ttf' 'AppleColorEmoji-Linux.ttf' 'AppleColorEmoji'
}

fonts::register_catalog
