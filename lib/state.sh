#!/usr/bin/env bash

# Remember which files these scripts created, so removal leaves your own files alone.

STATE_BASE="${XDG_STATE_HOME:-}"

if [[ "$STATE_BASE" != /* ]]; then
    STATE_BASE="${HOME:?}/.local/state"
fi

STATE_DIR="${STATE_BASE%/}/dotfiles"

state::hash() {
    local digest

    digest="$(sha256sum)" || return 1
    printf '%s\n' "${digest%% *}"
}

state::remember() {
    local name="$1" file="$2"

    mkdir -p -- "$STATE_DIR"
    state::hash < "$file" > "$STATE_DIR/$name"
}

state::forget() {
    local name="$1"

    rm -f -- "${STATE_DIR:?}/${name:?}"
}

# True while the file still has the contents it was created with.
state::created() {
    local name="$1" file="$2" saved

    [[ -f "$file" && -f "$STATE_DIR/$name" ]] || return 1

    # Older records put the inode before the hash.
    saved="$(< "$STATE_DIR/$name")"
    saved="${saved##* }"

    [[ "$(state::hash < "$file")" == "$saved" ]]
}
