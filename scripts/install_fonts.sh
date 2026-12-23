#!/usr/bin/env bash
set -euo pipefail

source "$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/../lib/setup.sh"
source "$LIB_DIR/font_catalog.sh"
source "$LIB_DIR/font_status.sh"
source "$LIB_DIR/download.sh"

SELECTED=()
FILES=()
WORK=''
EXPECTED=()

fonts::list() {
    local i
    for i in "${!FONT_IDS[@]}"; do
        printf '  %-18s %s\n' "${FONT_IDS[i]}" "${FONT_LABELS[i]}"
    done
}

fonts::select() {
    local i index

    for i in "${!FONT_IDS[@]}"; do
        [[ "${FONT_IDS[i]}" == "$1" ]] || continue
        for index in "${!SELECTED[@]}"; do
            [[ "${SELECTED[index]}" != "$i" ]] || return 0
        done
        SELECTED+=("$i")
        return 0
    done
    cli::die "Unknown font: $1. Use --list for font IDs."
}

fonts::page() {
    local i j format detail
    local -a MENU_DETAILS=() fields=() visible=() labels=()

    if (( $1 == 0 )); then
        for i in "${!FONT_IDS[@]}"; do
            if [[ "$OPERATION" == remove && "${FONT_OWNED[i]}" == 0 ]]; then continue; fi
            visible+=("$i")
            labels+=("${FONT_LABELS[i]}")
            case "${FONT_PATTERNS[i]}" in
                *.otf) format=OTF ;;
                *.ttf) format=TTF ;;
            esac
            detail="${FONT_COUNTS[i]}/${FONT_STYLES[i]} styles   $format"
            if [[ "$OPERATION" == remove ]]; then detail="${FONT_OWNED[i]} removable"; fi
            if (( FONT_KEPT[i] )); then detail+="   ${FONT_KEPT[i]} protected"; fi
            MENU_DETAILS+=("$detail")
        done
        local title='Nerd Fonts'
        if [[ "$OPERATION" == remove ]]; then title='Remove Nerd Fonts'; fi
        menu::page multi "$title" "$MENU_INDEX" "${labels[@]}"

        SELECTED=()
        for j in "${!visible[@]}"; do
            [[ "${MENU_CHECKED[j]:-0}" == 1 ]] && SELECTED+=("${visible[j]}")
        done
        return 0
    fi

    if [[ "$OPERATION" == remove ]]; then
        FONT_PLAN=''
        for i in "${SELECTED[@]}"; do
            fields+=(Trash "${FONT_LABELS[i]} (${FONT_OWNED[i]} styles)")
            FONT_PLAN+="${FONT_MATCHES[i]}"
        done
        menu::review 'Remove Nerd Fonts' "${fields[@]}" From "$DESTINATION" Keep 'Existing, changed or linked files'
    else
        for i in "${SELECTED[@]}"; do fields+=(Family "${FONT_LABELS[i]}"); done
        menu::review 'Nerd Fonts' "${fields[@]}" 'Install to' "$DESTINATION"
    fi
}

fonts::stage() {
    local i="$1" archive="$WORK/$1-download/fonts.tar.xz" stage="$WORK/$1-stage"
    local pattern="${FONT_PATTERNS[i]}" file face

    mkdir "$WORK/$i-download" "$stage"
    cli::step "Fetching ${FONT_LABELS[i]}"
    download::verified "${FONT_URLS[i]}" "$archive" "${FONT_HASHES[i]}"
    tar -xf "$archive" -C "$stage" "$pattern" || cli::die "Could not extract ${FONT_LABELS[i]}."

    for face in ${FONT_FACES[i]}; do
        file="$stage/${pattern/\*/$face}"
        [[ -f "$file" && ! -L "$file" && -s "$file" ]] || cli::die "Missing or invalid style: ${file##*/}."
        chmod 0644 "$file"
        FILES+=("$file")
    done
}

fonts::cleanup() {
    local i file target saved keep=false

    if [[ -n "$SETUP_LOCK" && "$COMMITTED" == false ]]; then
        for i in "${!FILES[@]}"; do
            file="${FILES[i]}"
            target="$DESTINATION/${file##*/}"
            [[ ! -L "$target" && "$target" -ef "$file" ]] || continue

            # The source is a hard link, so an in-place edit also changes the staged bytes.
            saved="$WORK/${file##*/}"
            mv "$target" "$saved" || continue
            if [[ ! -L "$saved" && "$saved" -ef "$file" &&
                  "$(remove::fingerprint "$saved")" == "${EXPECTED[i]% *}" ]]; then continue; fi
            if [[ ! -e "$target" && ! -L "$target" ]]; then mv -n "$saved" "$target" || true; fi
            if [[ -e "$saved" || -L "$saved" ]]; then
                keep=true
                cli::warn "Font changed during rollback. Preserved its replacement at $saved."
            fi
        done
    fi
    common::unlock
    if [[ "$keep" == false ]]; then rm -rf "$WORK"; fi
}

fonts::install() {
    local file target i installed=0 changes=''
    local -a live=()

    [[ ! -L "$HOME/Library" && ! -L "$DESTINATION" ]] || cli::die 'Refusing a symlinked font directory.'
    mkdir -p "$HOME/Library"
    WORK="$(mktemp -d "$HOME/Library/.dotfiles-fonts.XXXXXXXX")"
    COMMITTED=false
    trap fonts::cleanup EXIT
    common::signals

    for i in "${SELECTED[@]}"; do fonts::stage "$i"; done
    fonts::fingerprints "${FILES[@]}"
    EXPECTED=("${FINGERPRINTS[@]}")

    # A second installer must not count a style that this run might still roll back.
    common::lock "$HOME/Library/.dotfiles-fonts.lock"
    [[ ! -L "$HOME/Library" && ! -L "$DESTINATION" ]] || cli::die 'The font directory changed during setup.'
    fonts::scan

    # Check every family before publishing the first style in the live Fonts folder.
    for file in "${FILES[@]}"; do
        target="$DESTINATION/${file##*/}"
        [[ ! -L "$target" ]] || cli::die "Refusing a symbolic link: $target"
        if [[ -e "$target" ]]; then
            [[ -f "$target" ]] && cmp -s "$file" "$target" || cli::die "Refusing to replace $target."
        fi
    done

    mkdir -p "$DESTINATION"
    [[ ! -L "$DESTINATION" ]] || cli::die 'The font directory changed during setup.'
    for i in "${!FILES[@]}"; do
        file="${FILES[i]}"
        target="$DESTINATION/${file##*/}"
        live+=("$target")
        if [[ -f "$target" && ! -L "$target" ]] && cmp -s "$file" "$target"; then continue; fi
        link "$file" "$target" || cli::die "Could not install ${file##*/}."
        changes+="${EXPECTED[i]}"$'\n'
        installed=$((installed + 1))
    done

    fonts::fingerprints "${live[@]}"
    for i in "${!live[@]}"; do
        [[ ! -L "${live[i]}" && "${FINGERPRINTS[i]#* }" == "${EXPECTED[i]#* }" ]] ||
            cli::die "Font changed during setup: ${live[i]}"
    done
    if (( installed )); then fonts::save "$changes" "$WORK"; fi
    COMMITTED=true
    common::signals

    if (( installed )); then
        cli::summary "Installed $installed font styles"
    else
        cli::summary 'Fonts already installed'
    fi
}

main() {
    local mode=menu all=false i
    local -a available=()
    if [[ $# == 1 && "$1" == --status ]]; then
        common::require_mac
        DESTINATION="$HOME/Library/Fonts"
        fonts::scan
        fonts::status
        return
    fi

    while (( $# )); do
        case "$1" in
            -h|--help)
                cli::usage './scripts/install_fonts.sh [options] [FONT...]' \
                    'Choose Nerd Fonts with Space, pass individual IDs, or use all.' \
                    '    --list' 'list font IDs' \
                    '    --status' 'check installed styles' \
                    '    --remove' 'move managed styles to Trash' \
                    '    --yes' 'apply explicit selections without confirmation'
                return
            ;;
            --list) fonts::list; return ;;
            --remove) OPERATION=remove ;;
            --yes) mode=yes ;;
            -*) cli::die "Unknown option: $1" ;;
            all) all=true ;;
            *) fonts::select "$1" ;;
        esac
        shift
    done

    if [[ "$all" == true ]]; then
        (( ${#SELECTED[@]} == 0 )) || cli::die 'Use all or individual font IDs.'
        SELECTED=("${!FONT_IDS[@]}")
    fi
    if (( ${#SELECTED[@]} )); then
        [[ "$mode" == yes ]] || mode=review
    elif [[ "$mode" == yes ]]; then
        cli::die 'Supply font IDs or all with --yes.'
    fi

    common::require_mac
    DESTINATION="$HOME/Library/Fonts"
    fonts::scan
    if [[ "$OPERATION" == remove ]]; then
        local j
        for j in "${!SELECTED[@]}"; do
            i="${SELECTED[j]}"
            if (( FONT_OWNED[i] )); then available+=("$i"); fi
        done
        if [[ "$CAN_REMOVE" == false ]] || [[ "$mode" != menu && "${#available[@]}" == 0 ]]; then
            cli::summary 'No matching font styles to remove'
            return
        fi
        if (( ${#available[@]} )); then SELECTED=("${available[@]}"); fi
    fi

    menu::wizard "$mode" 'Nerd Fonts' \
        'Install or repair' fonts::page 1 \
        'Remove families' fonts::page 1
    if [[ "$OPERATION" == remove ]]; then fonts::remove; else fonts::install; fi
}

main "$@"
