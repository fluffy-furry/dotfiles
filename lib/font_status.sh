#!/usr/bin/env bash

# Hash the entire set in one pass. An identical replacement has a different inode.
fonts::fingerprints() {
    local ids hashes id hash rest
    ids="$(stat -f '%d:%i' "$@")" || cli::die 'Cannot identify font files.'
    hashes="$(shasum -a 256 "$@")" || cli::die 'Cannot verify font contents.'

    FINGERPRINTS=()
    while read -r id hash rest; do
        hash="${hash#\\}"
        [[ "$id" =~ ^[0-9]+:[0-9]+$ && "$hash" =~ ^[a-f0-9]{64}$ ]] || cli::die 'Invalid font fingerprint.'
        FINGERPRINTS+=("$id $hash ${1##*/}")
        shift
    done < <(paste -d ' ' <(printf '%s\n' "$ids") <(printf '%s\n' "$hashes"))
    (( $# == 0 )) || cli::die 'Incomplete font fingerprints.'
}

fonts::scan() {
    local i j face path entry name total=0 partial=0 kept=0
    local -a paths=() families=()
    FONT_COUNTS=()
    FONT_OWNED=()
    FONT_KEPT=()
    FONT_MATCHES=()
    CAN_REMOVE=false

    for i in "${!FONT_IDS[@]}"; do
        FONT_COUNTS+=(0)
        FONT_OWNED+=(0)
        FONT_KEPT+=(0)
        FONT_MATCHES+=('')
    done
    if [[ -L "$HOME/Library" || -L "$DESTINATION" ]]; then
        FONT_STATUS='Linked font directory'
        return
    fi

    STATE_DIR="$HOME/Library/Application Support/dotfiles/fonts"
    FONT_RECORD="$STATE_DIR/styles"
    common::check_state "$STATE_DIR"
    FONT_RECEIPTS=''
    if [[ -e "$FONT_RECORD" || -L "$FONT_RECORD" ]]; then
        remove::regular "$FONT_RECORD" || cli::die "Unsafe font record: $FONT_RECORD"
        while IFS= read -r entry || [[ -n "$entry" ]]; do
            [[ "$entry" =~ ^[0-9]+:[0-9]+\ [a-f0-9]{64}\ [a-zA-Z0-9-]+\.(otf|ttf)$ ]] ||
                cli::die 'Invalid font record.'
            FONT_RECEIPTS+="$entry"$'\n'
        done < "$FONT_RECORD"
    fi

    # Paths come only from the catalog. The receipt never supplies a removal target.
    for i in "${!FONT_IDS[@]}"; do
        for face in ${FONT_FACES[i]}; do
            path="$DESTINATION/${FONT_PATTERNS[i]/\*/$face}"
            [[ -e "$path" || -L "$path" ]] || continue
            if remove::regular "$path" && [[ -s "$path" ]]; then
                paths+=("$path")
                families+=("$i")
            else
                FONT_KEPT[i]=$((FONT_KEPT[i] + 1))
            fi
        done
    done

    if (( ${#paths[@]} )); then fonts::fingerprints "${paths[@]}"; fi
    for j in "${!paths[@]}"; do
        i="${families[j]}"
        entry="${FINGERPRINTS[j]}"
        name="${paths[j]##*/}"
        if [[ $'\n'"$FONT_RECEIPTS" == *$'\n'"$entry"$'\n'* ]]; then
            FONT_MATCHES[i]+="$entry"$'\n'
            FONT_OWNED[i]=$((FONT_OWNED[i] + 1))
            CAN_REMOVE=true
        else
            FONT_KEPT[i]=$((FONT_KEPT[i] + 1))
            if [[ "$FONT_RECEIPTS" == *" $name"$'\n'* ]]; then continue; fi
        fi
        FONT_COUNTS[i]=$((FONT_COUNTS[i] + 1))
    done

    for i in "${!FONT_IDS[@]}"; do
        if (( FONT_COUNTS[i] == FONT_STYLES[i] )); then
            total=$((total + 1))
        elif (( FONT_COUNTS[i] > 0 )); then
            partial=$((partial + 1))
        fi
        kept=$((kept + FONT_KEPT[i]))
    done
    FONT_STATUS="$total/${#FONT_IDS[@]} installed"
    if (( partial )); then FONT_STATUS+=", $partial partial"; fi
    if (( kept )); then FONT_STATUS+=", $kept protected"; fi
}

fonts::status() {
    local i
    printf '%s\n' "$FONT_STATUS"
    for i in "${!FONT_IDS[@]}"; do
        printf '  %-27s %2s/%s styles' "${FONT_LABELS[i]}" "${FONT_COUNTS[i]}" "${FONT_STYLES[i]}"
        if (( FONT_KEPT[i] )); then printf '  (%s protected)' "${FONT_KEPT[i]}"; fi
        printf '\n'
    done
}

fonts::save() {
    local changes="$1" temp="$2/styles.new" entry remaining=''
    common::check_state "$STATE_DIR"
    if [[ -e "$FONT_RECORD" || -L "$FONT_RECORD" ]]; then
        remove::regular "$FONT_RECORD" && printf '%s' "$FONT_RECEIPTS" | cmp -s - "$FONT_RECORD" ||
            cli::die 'The font record changed.'
    elif [[ -n "$FONT_RECEIPTS" ]]; then
        cli::die 'The font record disappeared.'
    fi

    while IFS= read -r entry; do
        if [[ "$changes" != *" ${entry##* }"$'\n'* ]]; then remaining+="$entry"$'\n'; fi
    done < <(printf '%s' "$FONT_RECEIPTS")
    if [[ "$OPERATION" == install ]]; then remaining+="$changes"; fi

    if [[ -z "$remaining" ]]; then
        remove::move "$FONT_RECORD"
    else
        (umask 077; mkdir -p "$STATE_DIR" && printf '%s' "$remaining" > "$temp")
        common::defer_signals
        if ! common::atomic mv -f "$temp" "$FONT_RECORD"; then
            rm -f "$temp"
            cli::die 'Cannot update the font record.'
        fi
    fi
}

fonts::remove() {
    local i entry path current='' moved=''
    local -a saved=()
    [[ -n "$FONT_PLAN" ]] || cli::die 'No verified font styles selected.'
    remove::begin
    common::lock "$HOME/Library/.dotfiles-fonts.lock"
    fonts::scan
    for i in "${SELECTED[@]}"; do current+="${FONT_MATCHES[i]}"; done
    [[ "$current" == "$FONT_PLAN" ]] || cli::die 'The selected fonts changed after review.'

    while IFS= read -r entry; do
        path="$DESTINATION/${entry##* }"
        remove::regular "$path" || cli::die "Changed font: $path"
        remove::move "$path"
        saved+=("$REMOVE_DIR/${path##*/}")
    done < <(printf '%s' "$FONT_PLAN")

    fonts::fingerprints "${saved[@]}"
    for entry in "${FINGERPRINTS[@]}"; do moved+="$entry"$'\n'; done
    [[ "$moved" == "$FONT_PLAN" ]] || cli::die 'Font files changed during removal.'
    fonts::save "$FONT_PLAN" "$REMOVE_DIR"
    remove::commit
    cli::summary "Removed ${#saved[@]} font styles"
}
