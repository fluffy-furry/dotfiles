#!/usr/bin/env bash
set -euo pipefail

source "$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/../lib/setup.sh"
source "$LIB_DIR/download.sh"
source "$LIB_DIR/state.sh"
source "$LIB_DIR/font_catalog.sh"

# One line per file these scripts installed, with its hash and name.
FONT_RECORD="$STATE_DIR/fonts/styles"

SELECTED=()
FONT_COUNTS=()
OWNED_COUNTS=()
OWNED=$'\n'

fonts::usage() {
    cli::usage './scripts/install_fonts.sh [options] [FONT...]' \
        'Install or remove Nerd Fonts. Name fonts by ID, or use "all".' \
        '--remove' 'remove the named fonts' \
        '--yes' 'do not ask' \
        '--status' 'check installed fonts' \
        '--list' 'show font IDs'
}

fonts::list() {
    local index

    for index in "${!FONT_IDS[@]}"; do
        printf '%-18s %s\n' "${FONT_IDS[index]}" "${FONT_FAMILIES[index]}"
    done
}

fonts::select() {
    local id="$1" index

    if [[ "$id" == all ]]; then
        SELECTED=("${!FONT_IDS[@]}")

        return
    fi

    for index in "${!FONT_IDS[@]}"; do
        if [[ "${FONT_IDS[index]}" == "$id" ]]; then
            SELECTED+=("$index")

            return
        fi
    done

    cli::die "Unknown font: $id. See --list."
}

# Set FILES to the installed files of one family.
fonts::find_installed() {
    local index="$1" file

    FILES=()

    for file in "$FONT_DIR"/${FONT_GLOBS[index]}; do
        if [[ -f "$file" ]]; then
            FILES+=("$file")
        fi
    done
}

fonts::is_owned() {
    [[ "$OWNED" == *$'\n'"$1"$'\n'* ]]
}

# List the recorded files that still have the contents we installed.
fonts::load_owned() {
    local names

    [[ -f "$FONT_RECORD" && -d "$FONT_DIR" ]] || return 0

    # Older records put the inode before the hash.
    names="$(
        cd -- "$FONT_DIR"
        awk 'NF >= 2 { print $(NF - 1) "  " $NF }' "$FONT_RECORD" |
            shasum -a 256 -c 2>/dev/null |
            sed -n 's/: OK$//p'
    )" || true

    OWNED=$'\n'"$names"$'\n'
}

fonts::count() {
    local index file owned

    for index in "${!FONT_IDS[@]}"; do
        fonts::find_installed "$index"
        FONT_COUNTS[index]=${#FILES[@]}
        owned=0

        for file in ${FILES[@]+"${FILES[@]}"}; do
            if fonts::is_owned "${file##*/}"; then
                owned=$((owned + 1))
            fi
        done

        OWNED_COUNTS[index]=$owned

        if (( owned > 0 )); then
            CAN_REMOVE=true
        fi
    done
}

fonts::state() {
    local index="$1"

    if (( FONT_COUNTS[index] >= FONT_STYLES[index] )); then
        echo on
    elif (( FONT_COUNTS[index] > 0 )); then
        echo part
    else
        echo off
    fi
}

fonts::status() {
    local index complete=0 found=0

    fonts::count

    for index in "${!FONT_IDS[@]}"; do
        found=$((found + FONT_COUNTS[index]))

        if [[ "$(fonts::state "$index")" == on ]]; then
            complete=$((complete + 1))
        fi
    done

    if (( complete == ${#FONT_IDS[@]} )); then
        printf 'Installed\n'
    elif (( found > 0 )); then
        printf '%s of %s\n' "$complete" "${#FONT_IDS[@]}"
    else
        printf 'Not installed\n'
    fi

    for index in "${!FONT_IDS[@]}"; do
        if (( FONT_COUNTS[index] > 0 )); then
            cli::detail "${FONT_COUNTS[index]}/${FONT_STYLES[index]}" "${FONT_LABELS[index]}"
        fi
    done
}

fonts::list_page() {
    local index row title='Fonts'
    local -a labels=() listed=() MENU_STATES=()

    if [[ "$OPERATION" == remove ]]; then
        title='Remove fonts'
    fi

    for index in "${!FONT_IDS[@]}"; do
        if [[ "$OPERATION" == remove ]] && (( OWNED_COUNTS[index] == 0 )); then
            continue
        fi

        listed+=("$index")
        labels+=("${FONT_LABELS[index]}")
        MENU_STATES+=("$(fonts::state "$index")")
    done

    menu::page multi "$title" "$MENU_INDEX" "${labels[@]}"

    SELECTED=()

    for row in "${!listed[@]}"; do
        if [[ "${MENU_CHECKED[row]:-0}" == 1 ]]; then
            SELECTED+=("${listed[row]}")
        fi
    done
}

fonts::page() {
    local index label=fonts
    local -a fields=()

    if (( $1 == 0 )); then
        fonts::list_page

        return
    fi

    for index in "${SELECTED[@]}"; do
        fields+=("$label" "${FONT_FAMILIES[index]}")
        label=''
    done

    if [[ "$OPERATION" == remove ]]; then
        menu::confirm 'Remove fonts' "${fields[@]}" from "$FONT_DIR"
    else
        menu::confirm Fonts "${fields[@]}" to "$FONT_DIR"
    fi
}

# Download and check one family. Nothing is installed until every family has passed.
fonts::prepare() {
    local index="$1" archive="$TEMP_DIR/${FONT_IDS[$1]}.tar.xz"
    local -a files

    download::verified "${FONT_LABELS[index]}" "${FONT_URLS[index]}" "$archive" "${FONT_CHECKSUMS[index]}"

    tar -xf "$archive" -C "$TEMP_DIR/files" "${FONT_GLOBS[index]}" ||
        cli::die "Could not unpack ${FONT_LABELS[index]}."

    files=("$TEMP_DIR/files"/${FONT_GLOBS[index]})
    (( ${#files[@]} >= FONT_STYLES[index] )) || cli::die "${FONT_LABELS[index]} is missing styles."
}

fonts::save_record() {
    local name
    local -a names=()

    while IFS= read -r name; do
        if [[ -n "$name" && -f "$FONT_DIR/$name" ]]; then
            names+=("$name")
        fi
    done <<< "$OWNED"

    if (( ${#names[@]} == 0 )); then
        rm -f -- "$FONT_RECORD"

        return
    fi

    mkdir -p -- "$(dirname -- "$FONT_RECORD")"
    (cd -- "$FONT_DIR" && shasum -a 256 "${names[@]}") > "$FONT_RECORD"
}

# Homebrew also puts fonts in this folder, so leave files alone that came from somewhere else.
fonts::copy_files() {
    local file name target

    mkdir -p -- "$FONT_DIR"

    for file in "$TEMP_DIR/files"/*; do
        name="${file##*/}"
        target="$FONT_DIR/$name"

        if [[ -e "$target" ]] && cmp -s "$file" "$target"; then
            continue
        fi

        if [[ -e "$target" || -L "$target" ]] && ! fonts::is_owned "$name"; then
            skipped=$((skipped + 1))
            continue
        fi

        chmod 644 "$file"
        mv -f -- "$file" "$target" || cli::die "Could not write $target."

        fonts::is_owned "$name" || OWNED+="$name"$'\n'
        installed=$((installed + 1))
    done
}

fonts::install() {
    local index installed=0 skipped=0

    TEMP_DIR="$(mktemp -d)"
    trap 'rm -rf -- "${TEMP_DIR:?}"' EXIT
    mkdir -- "$TEMP_DIR/files"

    for index in "${SELECTED[@]}"; do
        fonts::prepare "$index"
    done

    fonts::copy_files
    fonts::save_record

    if (( skipped > 0 )); then
        cli::step 'Same names from elsewhere' "$skipped kept" '1;33'
    fi

    if (( installed == 0 )); then
        cli::step "$FONT_DIR" 'no change'
        cli::finish

        return
    fi

    cli::step "$FONT_DIR" "$installed files"
    cli::finish 'Restart open apps to see them.'
}

fonts::remove() {
    local index file

    for index in "${SELECTED[@]}"; do
        fonts::find_installed "$index"

        for file in ${FILES[@]+"${FILES[@]}"}; do
            if fonts::is_owned "${file##*/}"; then
                rm -f -- "$file"
            fi
        done

        cli::step "${FONT_LABELS[index]}" removed
    done

    fonts::save_record
    cli::finish
}

fonts::parse_args() {
    while (( $# )); do
        case "$1" in
            --remove) OPERATION=remove ;;
            --yes) MODE=yes ;;
            -*) cli::die "Unknown option: $1" ;;
            *) fonts::select "$1" ;;
        esac

        shift
    done

    if (( ${#SELECTED[@]} == 0 )); then
        [[ "$MODE" != yes ]] || cli::die '--yes needs font names, or "all".'
    elif [[ "$MODE" == menu ]]; then
        MODE=review
    fi
}

# Keep only the named fonts that this script installed.
fonts::limit_to_owned() {
    local index
    local -a owned=()

    for index in ${SELECTED[@]+"${SELECTED[@]}"}; do
        if (( OWNED_COUNTS[index] > 0 )); then
            owned+=("$index")
        fi
    done

    if [[ "$CAN_REMOVE" == false || ( "$MODE" != menu && ${#owned[@]} == 0 ) ]]; then
        printf 'Nothing to remove.\n'

        exit 0
    fi

    SELECTED=(${owned[@]+"${owned[@]}"})
}

main() {
    case "${1:-}" in
        --list)
            fonts::list

            return
        ;;

        -h|--help)
            fonts::usage

            return
        ;;
    esac

    common::require_mac

    if [[ "${1:-}" == --status ]]; then
        fonts::status

        return
    fi

    fonts::parse_args "$@"
    fonts::load_owned
    fonts::count

    if [[ "$OPERATION" == remove ]]; then
        fonts::limit_to_owned
    fi

    menu::wizard "$MODE" Fonts \
        Install fonts::page 1 \
        Remove fonts::page 1

    if [[ "$OPERATION" == remove ]]; then
        cli::start 'Remove fonts'
        fonts::remove
    else
        cli::start Fonts
        fonts::install
    fi
}

main "$@"
