#!/usr/bin/env bash

TEMP_DIR=''
FONT_CHANGES=''
FONT_COMMITTED=false
declare -a FONT_PENDING=() FONT_SOURCES=() FONT_TARGETS=()
declare -A FONT_WORK=() FONT_STAGED=() FONT_EXPECTED=()

fonts::run_for_scope() {
    if [[ "$SCOPE" == system ]]; then
        common::run_privileged "$@"
    else
        "$@"
    fi
}

fonts::make_dir() {
    local dir="$1" mode="${2:-0755}"

    fonts::safe_dir "$dir" || cli::die "Unsafe directory: $dir"
    if [[ ! -d "$dir" ]]; then
        # mkdir -p applies the caller's umask to intermediate directories. A
        # private root umask must not hide system fonts or their public record.
        if [[ "$SCOPE" == system && ! -d "${dir%/*}" ]]; then
            fonts::make_dir "${dir%/*}"
        fi
        fonts::run_for_scope mkdir -p -m "$mode" -- "$dir"
        fonts::safe_dir "$dir" || cli::die "Directory changed: $dir"
    fi
}

fonts::lock() {
    local approved="$FONT_PLAN" mode=0700

    if [[ "$SCOPE" == system ]]; then mode=0755; fi
    fonts::make_dir "$FONT_STATE" "$mode"

    # Lock the directory, not the receipt inode that the commit replaces.
    exec 8< "$FONT_STATE"
    flock -n 8 || cli::die "Another font setup is running for $SCOPE."
    [[ /proc/self/fd/8 -ef "$FONT_STATE" ]] || cli::die 'The font state directory changed.'

    fonts::scan "$SCOPE"
    fonts::plan
    [[ "$FONT_PLAN" == "$approved" ]] || cli::die 'The selected fonts changed after review.'
    [[ "${FONT_RECORD_ID[$SCOPE]}" != unsafe ]] || cli::die "Unsafe font record: $FONT_RECORD"

    FONT_DEVICE="$(stat -c %d -- "$FONT_STATE")"
}

# Stage and recover on the same filesystem as the original. XDG data, config
# and state can be three different mounts. Never let mv fall back to a copy.
fonts::workspace() {
    local dir="$1" base="$FONT_STATE" device

    device="$(stat -c %d -- "$dir")"
    if [[ "$device" != "$FONT_DEVICE" ]]; then base="$dir"; fi

    if [[ -z "${FONT_WORK[$base]:-}" ]]; then
        WORK_DIR="$(fonts::run_for_scope mktemp -d -- "$base/.dotfiles-$OPERATION.XXXXXXXX")"
        FONT_WORK[$base]="$WORK_DIR"
        if [[ "$SCOPE" == system ]]; then
            fonts::run_for_scope chmod 0755 -- "$WORK_DIR"
        fi
    fi
    WORK_DIR="${FONT_WORK[$base]}"
}

fonts::same() {
    fonts::fingerprint "$1" && [[ "$FINGERPRINT" == "$2" ]]
}

fonts::move() {
    local from="$1" to="$2" expected="$3"

    [[ ! -e "$to" && ! -L "$to" ]] || cli::die "Refusing to replace $to."
    # The exit trap only sees a move once both rollback inputs are ready.
    FONT_EXPECTED[$to]="$expected"
    FONT_SOURCES+=("$from")
    FONT_TARGETS+=("$to")

    fonts::run_for_scope mv -nT -- "$from" "$to" || cli::die "Could not move $from."
    [[ ! -e "$from" && ! -L "$from" ]] || cli::die "Destination changed: $to"
    FONT_CHANGES+="$expected ${to##*/}"$'\n'
}

fonts::stage_file() {
    local source="$1" target="$2" dir="${2%/*}" temp

    fonts::make_dir "$dir"
    if [[ -e "$target" || -L "$target" ]]; then
        if ! fonts::fingerprint "$target" || ! cmp -s -- "$source" "$target"; then
            cli::die "Refusing to replace $target."
        fi
        FONT_EXPECTED[$target]="$FINGERPRINT"
        return 0
    fi

    fonts::workspace "$dir"
    temp="$WORK_DIR/${target##*/}"
    fonts::run_for_scope install -m 0644 -T -- /dev/stdin "$temp" < "$source"
    fonts::fingerprint "$temp" || cli::die "Cannot verify staged file: $temp"
    FONT_STAGED[$temp]="$FINGERPRINT"
    cmp -s -- "$source" "$temp" || cli::die "Staged file changed: $temp"

    FONT_PENDING+=("$temp" "$target")
}

# Preflight every destination before publishing any of the selected families.
# Only files we actually publish can create or replace receipts.
fonts::publish() {
    while (( $# )); do
        fonts::move "$1" "$2" "${FONT_STAGED[$1]}"
        shift 2
    done
}

fonts::take() {
    local key="$SCOPE:$1" dir="$2" entry path

    [[ -n "${FONT_MATCHES[$key]}" ]] || return 0
    fonts::safe_dir "$dir" || cli::die "Unsafe font directory: $dir"
    fonts::workspace "$dir"

    while IFS= read -r entry; do
        [[ -n "$entry" ]] || continue
        path="$dir/${entry##* }"
        fonts::same "$path" "${entry% *}" || cli::die "Changed before removal: $path"
        fonts::move "$path" "$WORK_DIR/${path##*/}" "${entry% *}"
    done <<< "${FONT_MATCHES[$key]}"
}

fonts::cache() {
    local -a paths=()
    if [[ -d "$INSTALL_ROOT" && ! -L "$INSTALL_ROOT" ]]; then paths+=("$INSTALL_ROOT"); fi
    fonts::run_for_scope fc-cache -f "${paths[@]}" >/dev/null
}

fonts::verify() {
    local path

    # This includes matching files we skipped, not just newly moved files.
    for path in "${!FONT_EXPECTED[@]}"; do
        fonts::same "$path" "${FONT_EXPECTED[$path]}" || cli::die "File changed during setup: $path"
    done
}

fonts::save() {
    local previous="${FONT_RECORD_ID[$SCOPE]}" entry remaining='' temp mode=0600

    while IFS= read -r entry; do
        [[ -n "$entry" ]] || continue
        if [[ "$FONT_CHANGES" != *" ${entry##* }"$'\n'* ]]; then
            remaining+="$entry"$'\n'
        fi
    done <<< "$FONT_RECEIPTS"
    if [[ "$OPERATION" == install ]]; then remaining+="$FONT_CHANGES"; fi

    fonts::workspace "$FONT_STATE"
    if [[ -n "$remaining" ]]; then
        temp="$WORK_DIR/styles.new"
        if [[ "$SCOPE" == system ]]; then mode=0644; fi
        printf '%s' "$remaining" | fonts::run_for_scope install -m "$mode" -T -- /dev/stdin "$temp"
        fonts::fingerprint "$temp" || cli::die 'Cannot verify the new font record.'
        FONT_STAGED[$temp]="$FINGERPRINT"
        printf '%s' "$remaining" | cmp -s - "$temp" || cli::die 'The new font record changed.'
    fi

    fonts::verify
    if ! fonts::read_record || [[ "${FONT_RECORD_ID[$SCOPE]}" != "$previous" ]]; then
        cli::die 'The font record changed during setup.'
    fi

    # The receipt rename is the commit point. Do not roll back a committed move
    # if an interrupt arrives between the rename and updating the shell flag.
    trap '' HUP INT QUIT TERM
    if [[ -z "$remaining" ]]; then
        fonts::run_for_scope mv -nT -- "$FONT_RECORD" "$WORK_DIR/styles"
        [[ ! -e "$FONT_RECORD" ]] || cli::die 'Could not retire the font record.'
    elif [[ "$previous" == absent ]]; then
        fonts::run_for_scope mv -nT -- "$temp" "$FONT_RECORD"
        [[ ! -e "$temp" ]] || cli::die 'The font record appeared during setup.'
    else
        fonts::run_for_scope mv -fT -- "$temp" "$FONT_RECORD"
    fi
    FONT_COMMITTED=true
}

fonts::commit() {
    local dir count="${#FONT_TARGETS[@]}" unit=files

    if (( ! count )); then
        fonts::verify
        cli::summary 'Fonts already installed'
        return 0
    fi

    cli::step 'Refreshing the font cache'
    fonts::cache || cli::die 'Font cache refresh failed.'
    fonts::save
    cli::success 'Refresh font cache'

    if (( count == 1 )); then unit='file'; fi
    if [[ "$OPERATION" == remove ]]; then
        for dir in "${FONT_WORK[@]}"; do
            # The receipt workspace may be empty on a separate mount.
            if [[ "$dir" == "$WORK_DIR" ]] && fonts::run_for_scope rmdir -- "$dir" 2>/dev/null; then
                continue
            fi
            cli::detail "Recovery: $dir"
        done
        cli::summary "Removed $count managed $unit"
    else
        cli::summary "Installed $count $unit"
    fi
}

fonts::rollback() {
    local i from to

    for (( i=${#FONT_TARGETS[@]}-1; i>=0; i-- )); do
        from="${FONT_SOURCES[i]}"
        to="${FONT_TARGETS[i]}"
        [[ -e "$to" || -L "$to" ]] || continue

        if [[ "$OPERATION" == install ]] && ! fonts::same "$to" "${FONT_EXPECTED[$to]}"; then
            cli::warn "Preserving changed file: $to"
            continue
        fi

        if [[ ! -e "$from" && ! -L "$from" ]] && fonts::safe_dir "${from%/*}" && fonts::safe_dir "${to%/*}"; then
            fonts::run_for_scope mv -nT -- "$to" "$from"
        fi
        if [[ -e "$to" || -L "$to" ]]; then cli::warn "Preserved file: $to"; fi
    done
    fonts::cache || cli::warn 'Refresh the font cache with fc-cache -f.'
}

fonts::cleanup() {
    local path dir
    trap '' HUP INT QUIT TERM
    set +e

    if [[ "$FONT_COMMITTED" == false ]] && (( ${#FONT_TARGETS[@]} )); then
        fonts::rollback
    fi

    for path in "${!FONT_STAGED[@]}"; do
        if fonts::same "$path" "${FONT_STAGED[$path]}"; then
            fonts::run_for_scope rm -f -- "$path"
        fi
    done
    if [[ "$FONT_COMMITTED" == false || "$OPERATION" == install ]]; then
        for dir in "${FONT_WORK[@]}"; do
            fonts::run_for_scope rmdir -- "$dir" 2>/dev/null || cli::warn "Check preserved files in $dir."
        done
    fi

    if [[ -n "$TEMP_DIR" ]]; then rm -rf -- "$TEMP_DIR"; fi
}
