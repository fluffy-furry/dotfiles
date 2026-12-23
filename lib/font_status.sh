#!/usr/bin/env bash

declare -A FONT_COUNTS=() FONT_OWNED=() FONT_KEPT=()
declare -A FONT_MATCHES=() FONT_LIVE=() FONT_RECORD_ID=()

# Reject links in any component, not just the family directory. An unprivileged
# status check must enforce the same root trust boundary as a system removal.
fonts::safe_dir() {
    local path="$1" part dir='' rest="${1#/}" metadata uid mode

    [[ "$path" == /* && "$path/" != */../* && "$path" != *[[:cntrl:]]* ]] || return 1

    while [[ -n "$rest" ]]; do
        part="${rest%%/*}"
        rest="${rest#"$part"}"
        rest="${rest#/}"
        [[ -n "$part" && "$part" != . ]] || continue

        dir+="/$part"
        [[ ! -L "$dir" ]] || return 1
        [[ -e "$dir" ]] || return 0
        [[ -d "$dir" && -x "$dir" ]] || return 1

        if [[ "$SCOPE" == system ]]; then
            metadata="$(stat -c '%u %a' -- "$dir")" || return 1
            read -r uid mode <<< "$metadata"
            [[ "$uid" == 0 ]] && (( (8#$mode & 0022) == 0 )) || return 1
        fi
    done

    [[ -r "$path" && ( "$SCOPE" == system || -O "$path" ) ]]
}

# Device, inode and birth time distinguish replacements even when their bytes
# match. Modification time also covers filesystems without a birth timestamp.
fonts::fingerprint() {
    local path="$1" identity hash mode
    local format='%u:%h:%a:%d:%i:%w:%y'

    [[ -f "$path" && ! -L "$path" && -r "$path" && -s "$path" ]] || return 1
    identity="$(TZ=UTC0 stat -c "$format" -- "$path")" || return 1
    [[ "$identity" == "$FONT_UID:1:"* ]] || return 1

    mode="${identity#*:1:}"
    mode="${mode%%:*}"
    (( (8#$mode & 0022) == 0 )) || return 1

    hash="$(sha256sum < "$path")" || return 1
    [[ ! -L "$path" && "$identity" == "$(TZ=UTC0 stat -c "$format" -- "$path")" ]] || return 1
    FINGERPRINT="${identity// /_} ${hash%% *}"
}

fonts::read_record() {
    local line name

    FONT_RECEIPTS=''
    FONT_RECORD_ID[$SCOPE]=absent
    fonts::safe_dir "$FONT_STATE" || return 1
    [[ -e "$FONT_RECORD" || -L "$FONT_RECORD" ]] || return 0

    fonts::fingerprint "$FONT_RECORD" || return 1
    FONT_RECORD_ID[$SCOPE]="$FINGERPRINT"

    while IFS= read -r line; do
        [[ "$line" =~ ^[0-9:._+-]+\ [a-f0-9]{64}\ [a-zA-Z0-9_-]+\.(otf|ttf|conf)$ ]] || return 1
        name="${line##* }"
        [[ "$FONT_RECEIPTS" != *" $name"$'\n'* ]] || return 1
        FONT_RECEIPTS+="$line"$'\n'
    done < "$FONT_RECORD"

    printf '%s' "$FONT_RECEIPTS" | cmp -s - "$FONT_RECORD"
}

fonts::inspect() {
    local key="$1" path="$2" name="${2##*/}" entry

    [[ -e "$path" || -L "$path" ]] || return 0

    if [[ ! "$name" =~ ^[a-zA-Z0-9_-]+\.(otf|ttf|conf)$ ]] || ! fonts::fingerprint "$path"; then
        FONT_KEPT[$key]=$((FONT_KEPT[$key] + 1))
        FONT_LIVE[$key]+=$'protected\n'
        return 0
    fi

    entry="$FINGERPRINT $name"$'\n'
    FONT_LIVE[$key]+="$entry"

    if [[ $'\n'"$FONT_RECEIPTS" == *$'\n'"$entry"* ]]; then
        FONT_OWNED[$key]=$((FONT_OWNED[$key] + 1))
        FONT_MATCHES[$key]+="$entry"
    else
        FONT_KEPT[$key]=$((FONT_KEPT[$key] + 1))
        # Pre-existing styles count as present. A changed managed style does not.
        [[ "$FONT_RECEIPTS" != *" $name"$'\n'* ]] || return 0
    fi

    FONT_COUNTS[$key]=$((FONT_COUNTS[$key] + 1))
}

fonts::scan() {
    local id key dir path

    fonts::destinations "$1"
    if ! fonts::read_record; then
        FONT_RECEIPTS=''
        FONT_RECORD_ID[$SCOPE]=unsafe
    fi

    # The catalog and the live directory supply every candidate, never a path
    # from a receipt. Track the optional preference separately from font styles.
    for id in "${FONT_IDS[@]}" config; do
        key="$SCOPE:$id"
        FONT_OWNED[$key]=0
        FONT_COUNTS[$key]=0
        FONT_KEPT[$key]=0
        FONT_LIVE[$key]=''
        FONT_MATCHES[$key]=''

        if [[ "$id" == config ]]; then
            dir="$FONTCONFIG_ROOT"
        else
            dir="$INSTALL_ROOT/${FONT_DESTINATION[$id]}"
        fi

        if ! fonts::safe_dir "$dir"; then
            FONT_KEPT[$key]=1
            FONT_LIVE[$key]=unsafe
        elif [[ "$id" == config ]]; then
            fonts::inspect "$key" "$dir/$APPLE_CONFIG_NAME"
        else
            for path in "$dir"/*; do
                # Match the same catalog glob used to select files from the archive.
                # shellcheck disable=SC2053
                [[ "${path##*/}" == ${FONT_GLOB[$id]} ]] || continue
                fonts::inspect "$key" "$path"
            done
        fi
    done
}

fonts::removable() {
    [[ "${FONT_OWNED[$1:$2]}" != 0 ]] ||
        [[ "$2" == apple-emoji && "$EMOJI_CONFIG" == true && "${FONT_OWNED[$1:config]}" != 0 ]]
}

fonts::plan() {
    local id key

    FONT_PLAN="${FONT_RECORD_ID[$SCOPE]}"$'\n'
    for id in "${SELECTED_FONTS[@]}"; do
        key="$SCOPE:$id"
        FONT_PLAN+="${FONT_LIVE[$key]}"$'\n'
        if [[ "$id" == apple-emoji && "$EMOJI_CONFIG" == true ]]; then
            FONT_PLAN+="${FONT_LIVE[$SCOPE:config]}"$'\n'
        fi
    done
}

fonts::status() {
    local scope id key count expected total kept=0 partial=0 detail config summary='' lines=''

    for scope in user system; do
        fonts::scan "$scope"
        total=0
        lines+="  ${scope^} ($INSTALL_ROOT)"$'\n'

        for id in "${FONT_IDS[@]}"; do
            key="$scope:$id"
            count="${FONT_COUNTS[$key]}"
            expected="${FONT_STYLES[$id]}"
            if (( count >= expected )); then
                total=$((total + 1))
            elif (( count )); then
                partial=$((partial + 1))
            fi

            printf -v detail '    %-27s %2s/%s styles' "${FONT_LABEL[$id]}" "$count" "$expected"
            if (( FONT_KEPT[$key] )); then
                detail+="  (${FONT_KEPT[$key]} protected)"
                kept=$((kept + FONT_KEPT[$key]))
            fi
            lines+="$detail"$'\n'
        done

        config='not set'
        if [[ "${FONT_OWNED[$scope:config]}" == 1 ]]; then
            config=managed
        elif [[ "${FONT_KEPT[$scope:config]}" == 1 ]]; then
            config=protected
            kept=$((kept + 1))
        fi
        lines+="    Apple emoji preference       $config"$'\n'
        if [[ "${FONT_RECORD_ID[$scope]}" == unsafe ]]; then
            lines+="    Unsafe font record: $FONT_RECORD"$'\n'
        fi
        summary+="${summary:+  }$total/${#FONT_IDS[@]} $scope"
    done

    if (( partial )); then summary+=", $partial partial"; fi
    if (( kept )); then summary+=", $kept protected"; fi
    printf '%s\n%s' "$summary" "$lines"
}
