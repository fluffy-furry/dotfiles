#!/usr/bin/env bash

FONT_DIR="${HOME:?}/Library/Fonts"

FONT_IDS=()
FONT_LABELS=()
FONT_FAMILIES=()
FONT_URLS=()
FONT_CHECKSUMS=()
FONT_GLOBS=()
FONT_STYLES=()

NERD_FONTS='https://github.com/ryanoasis/nerd-fonts/releases/download/v3.5.1'
SF_MONO='https://github.com/fluffy-flufff/SF-Mono-Nerd-Font/releases/download/v18.0d1e1-3.5.1'

fonts::register() {
    FONT_IDS+=("$1")
    FONT_LABELS+=("$2")
    FONT_FAMILIES+=("$3")
    FONT_URLS+=("$4")
    FONT_CHECKSUMS+=("$5")
    FONT_GLOBS+=("$6")
    FONT_STYLES+=("$7")
}

fonts::register jetbrains-mono 'JetBrains Mono' 'JetBrainsMono Nerd Font' \
    "$NERD_FONTS/JetBrainsMono.tar.xz" \
    04d5e8f903693f9dd13e16f867e994834e681eb3c72c0d337a770dcda09010cf \
    'JetBrainsMonoNerdFont-*.ttf' 16

fonts::register cascadia-mono 'Cascadia Mono' 'CaskaydiaMono Nerd Font Mono' \
    "$NERD_FONTS/CascadiaMono.tar.xz" \
    e4fe0248bbe2558e907d26b55ed287403972f946239a4ea3f7a8afd3365ad6ba \
    'CaskaydiaMonoNerdFontMono-*.ttf' 12

fonts::register sf-mono 'SF Mono' 'SF Mono Nerd Font' \
    "$SF_MONO/SFMonoNerdFont.tar.xz" \
    8ac7af44827ff758571518dc883b1b58809079f2f54d14956ea6f43a8018a050 \
    'SFMonoNerdFont-*.otf' 12

fonts::register sf-mono-terminal 'SF Mono Terminal' 'SF Mono Terminal Nerd Font' \
    "$SF_MONO/SFMonoTerminalNerdFont.tar.xz" \
    6ece67c2c097843ec196547c420093b6ba8cd62acd75c293a23cf8a4dae8eeb6 \
    'SFMonoTerminalNerdFont-*.ttf' 12
