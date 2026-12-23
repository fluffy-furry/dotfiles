#!/usr/bin/env bash

STATE_BASE="${XDG_STATE_HOME:-}"
[[ "$STATE_BASE" == /* ]] || STATE_BASE="$HOME/.local/state"
STATE_DIR="${STATE_BASE%/}/dotfiles"

state::plain_path() {
    [[ "$1" == /* && "$1" != / && "$1" != *[[:cntrl:]]* && ! -L "$1" &&
       "$(realpath -m -- "$1")" == "$1" ]]
}

state::check() {
    state::plain_path "$STATE_DIR" &&
        [[ ! -e "$STATE_DIR" || ( -d "$STATE_DIR" && -O "$STATE_DIR" && -r "$STATE_DIR" && -x "$STATE_DIR" ) ]] ||
        cli::die "Unsafe setup directory: $STATE_DIR"
}

state::hash() {
    local digest
    digest="$(sha256sum)" || return 1
    printf '%s\n' "${digest%% *}"
}

state::id() {
    local id
    id="$(TZ=UTC0 stat -c '%d:%i:%w' -- "$1")" || return 1
    printf '%s\n' "${id// /_}"
}

state::fingerprint() {
    local id digest
    if ! state::plain_path "$1"; then
        printf 'protected\n'
    elif [[ ! -e "$1" ]]; then
        printf 'absent\n'
    elif [[ -f "$1" && -O "$1" && -r "$1" ]]; then
        id="$(state::id "$1")" && digest="$(state::hash < "$1")" || return 1
        printf '%s %s\n' "$id" "$digest"
    else
        printf 'protected\n'
    fi
}

# Publication uses temporary hard links for rollback, but live inputs must not be shared.
state::live() {
    if [[ -f "$1" && "$(stat -c %h -- "$1")" != 1 ]]; then
        printf 'protected\n'
    else
        state::fingerprint "$1"
    fi
}

state::record() {
    local signature
    signature="$(state::live "$1")" || return 1
    [[ "$signature" != protected ]] || cli::die "Unsafe setup record: $1"
    printf '%s\n' "$signature"
}

# One lock covers every writer to shared profiles, not just the current installer.
change::begin() {
    state::check
    (umask 077; mkdir -p -- "$STATE_DIR")
    state::check
    exec 9< "$STATE_DIR"
    flock -n 9 || cli::die 'Another setup is running.'

    CHANGE_DIRS=()
    CHANGE_FILES=()
    CHANGE_AFTER=()
    CHANGE_BEFORE=()
    COMMITTED=false
    RECOVERY=''
    trap change::cleanup EXIT
    trap 'exit 129' HUP
    trap 'exit 130' INT
    trap 'exit 143' TERM
}

change::stage() {
    local parent="${1%/*}"
    state::plain_path "$1" || cli::die "Expected an absolute path without links: $1"
    mkdir -p -- "$parent"
    STAGE="$(mktemp -d -- "$parent/.dotfiles.XXXXXXXX")"
    CHANGE_DIRS+=("$STAGE")
}

change::backup() {
    if [[ -z "$RECOVERY" ]]; then
        RECOVERY="$(mktemp -d -- "$STATE_DIR/removed.XXXXXXXX")"
    fi
    cp -p -- "$1" "$RECOVERY/${#CHANGE_DIRS[@]}-${1##*/}"
}

# The staged inode identifies our write even if a signal arrives during publication.
change::publish() {
    local path="$1" before="$2" stage="$STAGE" after=absent
    local i=$((${#CHANGE_DIRS[@]} - 1))

    [[ "$before" != protected && "$(state::live "$path")" == "$before" ]] ||
        cli::die "File changed after review: $path"

    if [[ -f "$stage/new" ]]; then
        after="$(state::fingerprint "$stage/new")"
        [[ "$after" != protected ]] || cli::die "Invalid staged file: $path"
    fi
    if [[ "$before" != absent ]]; then
        if [[ "$OPERATION" == remove ]]; then change::backup "$path"; fi
        ln -T -- "$path" "$stage/original"
        [[ "$(state::fingerprint "$stage/original")" == "$before" && "$path" -ef "$stage/original" ]] ||
            cli::die "File changed while saving: $path"
    fi

    CHANGE_BEFORE[i]="$before"
    CHANGE_AFTER[i]="$after"
    CHANGE_FILES[i]="$path"

    if [[ "$after" == absent ]]; then
        mv -nT -- "$path" "$stage/removed"
        [[ "$(state::fingerprint "$stage/removed")" == "$before" ]] || cli::die "Unexpected file: $path"
    elif [[ "$before" == absent ]]; then
        ln -T -- "$stage/new" "$path" || cli::die "Refusing to replace $path."
    else
        mv -fT -- "$stage/new" "$path"
    fi
    [[ "$(state::fingerprint "$path")" == "$after" ]] || cli::die "File changed during setup: $path"
}

change::record() {
    change::stage "$1"
    if [[ -n "$3" ]]; then (umask 077; printf '%s\n' "$3" > "$STAGE/new"); fi
    change::publish "$1" "$2"
}

change::cleanup() {
    local i stage path current saved
    trap '' HUP INT TERM
    for (( i=${#CHANGE_DIRS[@]}-1; i>=0; i-- )); do
        stage="${CHANGE_DIRS[i]}"
        path="${CHANGE_FILES[i]:-}"
        if [[ "$COMMITTED" == false && -n "$path" ]]; then
            current="$(state::fingerprint "$path" || true)"
            saved="$stage/original"
            if [[ -e "$stage/removed" || -L "$stage/removed" ]]; then saved="$stage/removed"; fi
            if [[ "$current" == "${CHANGE_BEFORE[i]}" ]]; then
                :
            elif [[ "$current" != "${CHANGE_AFTER[i]}" ]]; then
                cli::warn "Changed externally. Check $path and $stage."
                continue
            elif [[ "$current" == absent ]]; then
                mv -nT -- "$saved" "$path" || true
                if [[ -e "$saved" || -L "$saved" ]]; then cli::warn "Recover $path from $stage"; continue; fi
            elif [[ "${CHANGE_BEFORE[i]}" == absent ]]; then
                mv -nT -- "$path" "$stage/undo" || true
                if [[ "$(state::fingerprint "$stage/undo" || true)" != "$current" ]]; then
                    cli::warn "Check $path and $stage."
                    continue
                fi
            elif ! mv -fT -- "$saved" "$path"; then
                cli::warn "Recover $path from $stage"
                continue
            fi
        fi
        rm -rf -- "$stage" || cli::warn "Check temporary files in $stage"
    done
    if [[ -n "$RECOVERY" ]]; then cli::detail "Backup: $RECOVERY"; fi
}

change::commit() {
    local i
    for i in "${!CHANGE_FILES[@]}"; do
        [[ "$(state::fingerprint "${CHANGE_FILES[i]}")" == "${CHANGE_AFTER[i]}" ]] ||
            cli::die "File changed during setup: ${CHANGE_FILES[i]}"
    done
    COMMITTED=true
}
