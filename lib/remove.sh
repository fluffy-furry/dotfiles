#!/usr/bin/env bash

remove::digest() {
    local digest
    digest="$(shasum -a 256)" || return 1
    printf '%s\n' "${digest%% *}"
}

remove::regular() {
    [[ -f "$1" && ! -L "$1" && -O "$1" && -r "$1" ]]
}

remove::fingerprint() {
    local identity digest
    identity="$(stat -f '%d:%i' "$1")" || return 1
    digest="$(remove::digest < "$1")" || return 1
    printf '%s %s\n' "$identity" "$digest"
}

# Keep the originals in a private Trash folder. If any move fails, unwind in reverse.
remove::begin() {
    local trash="$HOME/.Trash"
    [[ ! -L "$trash" ]] || cli::die 'Refusing a symlinked Trash folder.'
    if [[ ! -e "$trash" ]]; then mkdir -m 700 "$trash"; fi
    [[ -d "$trash" && -O "$trash" ]] || cli::die 'Cannot use your Trash folder.'

    REMOVE_DONE=false
    REMOVE_SOURCES=()
    REMOVE_TARGETS=()
    REMOVE_DIR="$(mktemp -d "$trash/dotfiles.XXXXXXXX")" || cli::die 'Cannot create a folder in Trash.'
    trap remove::cleanup EXIT
    common::signals
}

remove::move() {
    local file="$1" saved="$REMOVE_DIR/${1##*/}" identity
    [[ ! -L "$file" && -O "$file" && ! -e "$saved" && ! -L "$saved" ]] || cli::die "Cannot move $file."
    identity="$(stat -f '%d:%i' "$file")"
    [[ "${identity%%:*}" == "$(stat -f %d "$REMOVE_DIR")" ]] || cli::die "Not on the same volume as Trash: $file"

    REMOVE_SOURCES+=("$file")
    REMOVE_TARGETS+=("$saved")
    mv -n "$file" "$saved" || cli::die "Cannot move $file to Trash."
    [[ ! -L "$saved" && "$(stat -f '%d:%i' "$saved")" == "$identity" ]] || cli::die "Changed during removal: $file"
}

remove::commit() {
    REMOVE_DONE=true
    common::signals
    if (( ${#REMOVE_TARGETS[@]} )); then cli::detail "Trash: $REMOVE_DIR"; fi
}

remove::cleanup() {
    local i file saved
    if [[ "$REMOVE_DONE" == false ]]; then
        for (( i=${#REMOVE_TARGETS[@]}-1; i>=0; i-- )); do
            file="${REMOVE_SOURCES[i]}"
            saved="${REMOVE_TARGETS[i]}"
            [[ -e "$saved" || -L "$saved" ]] || continue
            if [[ ! -e "$file" && ! -L "$file" ]]; then mv -n "$saved" "$file" || true; fi
            if [[ -e "$saved" || -L "$saved" ]]; then cli::warn "Recover the original from $saved"; fi
        done
    fi
    common::unlock
    rmdir "$REMOVE_DIR" 2>/dev/null || true
}
