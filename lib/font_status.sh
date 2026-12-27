#!/usr/bin/env bash

# Installed files per "scope:id".
declare -A FONT_COUNTS=()

# Set FONT_FILES to the installed files of one family in the current scope.
fonts::find_installed() {
    local id="$1" file
    local directory="$INSTALL_ROOT/${FONT_DESTINATION[$id]}"

    FONT_FILES=()

    for file in "$directory"/*; do
        # Match the same pattern that picks files from the archive.
        # shellcheck disable=SC2053
        if [[ -f "$file" && "${file##*/}" == ${FONT_GLOB[$id]} ]]; then
            FONT_FILES+=("$file")
        fi
    done
}

fonts::scan() {
    local id

    fonts::use_scope "$1"

    for id in "${FONT_IDS[@]}"; do
        fonts::find_installed "$id"
        FONT_COUNTS["$SCOPE:$id"]=${#FONT_FILES[@]}
    done
}

fonts::any_installed() {
    local scope="$1" id

    for id in "${FONT_IDS[@]}"; do
        if (( ${FONT_COUNTS[$scope:$id]} > 0 )); then
            return 0
        fi
    done

    return 1
}

fonts::print_scope() {
    local id

    fonts::use_scope "$1"
    cli::detail "$INSTALL_ROOT"

    for id in "${FONT_IDS[@]}"; do
        printf '      %-27s %2s of %s\n' \
            "${FONT_LABEL[$id]}" "${FONT_COUNTS[$SCOPE:$id]}" "${FONT_STYLES[$id]}"
    done

    if [[ -f "$EMOJI_CONFIG" ]]; then
        printf '      Apple emoji as default\n'
    fi
}

fonts::status() {
    local id styles complete=0 found=false

    fonts::scan user
    fonts::scan system

    for id in "${FONT_IDS[@]}"; do
        styles="${FONT_STYLES[$id]}"

        if (( ${FONT_COUNTS[user:$id]} >= styles || ${FONT_COUNTS[system:$id]} >= styles )); then
            complete=$((complete + 1))
        fi
    done

    if fonts::any_installed user || fonts::any_installed system; then
        found=true
    fi

    if (( complete == ${#FONT_IDS[@]} )); then
        printf 'Installed\n'
    elif [[ "$found" == true ]]; then
        printf '%s of %s\n' "$complete" "${#FONT_IDS[@]}"
    else
        printf 'Not installed\n'
    fi

    fonts::print_scope user
    fonts::print_scope system
}
