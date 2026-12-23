#!/usr/bin/env bash

# Indexed arrays keep both the checklist and explicit IDs usable in macOS Bash 3.2.
FONT_IDS=()
FONT_LABELS=()
FONT_URLS=()
FONT_HASHES=()
FONT_PATTERNS=()
FONT_FACES=()
FONT_STYLES=()

fonts::register() {
    local -a faces=(Regular Italic Bold BoldItalic Light LightItalic SemiBold SemiBoldItalic "${@:6}")
    FONT_IDS+=("$1")
    FONT_LABELS+=("$2")
    FONT_URLS+=("$3")
    FONT_HASHES+=("$4")
    FONT_PATTERNS+=("$5")
    FONT_FACES+=("${faces[*]}")
    FONT_STYLES+=("${#faces[@]}")
}

sf_release='https://github.com/fluffy-flufff/SF-Mono-Nerd-Font/releases/download/v18.0d1e1-3.5.1'
nerd_release='https://github.com/ryanoasis/nerd-fonts/releases/download/v3.5.1'

fonts::register sf-mono 'SF Mono Nerd Font' "$sf_release/SFMonoNerdFont.tar.xz" \
    8ac7af44827ff758571518dc883b1b58809079f2f54d14956ea6f43a8018a050 \
    'SFMonoNerdFont-*.otf' Medium MediumItalic Heavy HeavyItalic

fonts::register sf-mono-terminal 'SF Mono Terminal Nerd Font' "$sf_release/SFMonoTerminalNerdFont.tar.xz" \
    6ece67c2c097843ec196547c420093b6ba8cd62acd75c293a23cf8a4dae8eeb6 \
    'SFMonoTerminalNerdFont-*.ttf' Medium MediumItalic Heavy HeavyItalic

fonts::register jetbrains-mono 'JetBrains Mono Nerd Font' "$nerd_release/JetBrainsMono.tar.xz" \
    04d5e8f903693f9dd13e16f867e994834e681eb3c72c0d337a770dcda09010cf \
    'JetBrainsMonoNerdFont-*.ttf' Medium MediumItalic ExtraBold ExtraBoldItalic ExtraLight ExtraLightItalic Thin ThinItalic

fonts::register cascadia-mono 'Cascadia Mono Nerd Font' "$nerd_release/CascadiaMono.tar.xz" \
    e4fe0248bbe2558e907d26b55ed287403972f946239a4ea3f7a8afd3365ad6ba \
    'CaskaydiaMonoNerdFontMono-*.ttf' ExtraLight ExtraLightItalic SemiLight SemiLightItalic
