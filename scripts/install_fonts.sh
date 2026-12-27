#!/usr/bin/env bash
set -euo pipefail

source "$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/../lib/setup.sh"
source "$LIB_DIR/download.sh"
source "$LIB_DIR/font_catalog.sh"
source "$LIB_DIR/font_status.sh"
source "$LIB_DIR/font_menu.sh"

MODE=menu
SCOPE=''
TEMP_DIR=''
SET_DEFAULT_EMOJI=true

declare -a SELECTED_FONTS=()
declare -a FONT_SCOPES=()

fonts::usage() {
    cli::usage './scripts/install_fonts.sh [options] [FONT...]' \
        'Install or remove fonts. Name fonts by ID, or use "all".' \
        '--user' 'install for the current user (default)' \
        '--system' 'install for all users' \
        '--no-set-default' 'keep the current emoji font as the default' \
        '--remove' 'remove the named fonts' \
        '--yes' 'do not ask' \
        '--status' 'check installed fonts' \
        '--list' 'show font IDs'
}

fonts::list() {
    local id

    for id in "${FONT_IDS[@]}"; do
        printf '%-18s %s\n' "$id" "${FONT_LABEL[$id]}"
    done
}

fonts::selected() {
    [[ " ${SELECTED_FONTS[*]} " == *" $1 "* ]]
}

fonts::select() {
    local id="$1"

    if [[ "$id" == all ]]; then
        SELECTED_FONTS=("${FONT_IDS[@]}")

        return
    fi

    [[ " ${FONT_IDS[*]} " == *" $id "* ]] || cli::die "Unknown font: $id. See --list."

    if ! fonts::selected "$id"; then
        SELECTED_FONTS+=("$id")
    fi
}

fonts::parse_args() {
    while (( $# )); do
        case "$1" in
            --remove) OPERATION=remove ;;
            --yes) MODE=yes ;;

            --user|--system)
                [[ -z "$SCOPE" || "$SCOPE" == "${1#--}" ]] || cli::die 'Use either --user or --system.'
                SCOPE="${1#--}"
            ;;

            --set-default|--emoji-config) SET_DEFAULT_EMOJI=true ;;
            --no-set-default|--no-emoji-config) SET_DEFAULT_EMOJI=false ;;

            -*) cli::die "Unknown option: $1" ;;
            *) fonts::select "$1" ;;
        esac

        shift
    done

    if (( ${#SELECTED_FONTS[@]} )); then
        SCOPE="${SCOPE:-user}"

        if [[ "$MODE" == menu ]]; then
            MODE=review
        fi
    elif [[ "$MODE" == yes ]]; then
        cli::die '--yes needs font names, or "all".'
    fi

    if [[ -n "$SCOPE" ]]; then
        FONT_SCOPES=("$SCOPE")
    elif (( EUID == 0 )); then
        FONT_SCOPES=(system)
    else
        FONT_SCOPES=(user system)
    fi
}

fonts::choose() {
    local scope id
    local -a installed=()

    for scope in "${FONT_SCOPES[@]}"; do
        if [[ "$scope" == user ]] && (( EUID == 0 )); then
            cli::die 'Run without sudo, or use --system.'
        fi

        fonts::scan "$scope"

        if fonts::any_installed "$scope"; then
            CAN_REMOVE=true
        fi
    done

    if [[ "$OPERATION" == remove ]]; then
        for id in "${SELECTED_FONTS[@]}"; do
            if (( ${FONT_COUNTS[$SCOPE:$id]} > 0 )); then
                installed+=("$id")
            fi
        done

        SELECTED_FONTS=("${installed[@]}")

        if [[ "$CAN_REMOVE" == false || ( "$MODE" != menu && ${#installed[@]} == 0 ) ]]; then
            printf 'Nothing to remove.\n'

            exit 0
        fi
    fi

    fonts::use_scope "${FONT_SCOPES[0]}"

    menu::wizard "$MODE" Fonts \
        Install fonts::page 1 \
        Remove fonts::page 1
}

fonts::run_for_scope() {
    if [[ "$SCOPE" == system ]]; then
        common::run_privileged "$@"
    else
        "$@"
    fi
}

fonts::require_tools() {
    local xz=xz

    if command -v apt-get >/dev/null 2>&1; then
        xz=xz-utils
    fi

    packages::require curl fontconfig tar "$xz"
}

# Check the family name, so a changed archive cannot install some other font.
fonts::verify() {
    local id="$1" file="$2" families

    families="$(fc-scan --format='%{family}\n' "$file")" || cli::die "Not a font: ${file##*/}"
    families=",${families//$'\n'/,},"

    [[ "$families" == *",${FONT_LABEL[$id]},"* ]] || cli::die "${file##*/} is not ${FONT_LABEL[$id]}."
}

# Download and check one family. Nothing is installed until every family has passed.
fonts::prepare() {
    local id="$1" file
    local asset="${FONT_ASSET[$id]}" stage="$TEMP_DIR/$id" archive
    local url="https://github.com/${FONT_REPOSITORY[$id]}/releases/latest/download/$asset"
    local -a files=()

    mkdir -- "$stage" "$stage/unpacked"
    archive="$stage/$asset"

    common::download "${FONT_LABEL[$id]}" "$url" "$archive" || cli::die "$asset download failed."

    if [[ "$asset" == *.tar.xz ]]; then
        tar --extract --xz --file="$archive" --directory="$stage/unpacked" --no-same-owner ||
            cli::die "Could not unpack $asset."
    else
        mv -- "$archive" "$stage/unpacked/"
    fi

    mkdir -- "$stage/files"
    mapfile -d '' -t files < <(find "$stage/unpacked" -type f -name "${FONT_GLOB[$id]}" -print0)
    (( ${#files[@]} )) || cli::die "No fonts found in $asset."

    for file in "${files[@]}"; do
        fonts::verify "$id" "$file"
        mv -- "$file" "$stage/files/"
    done
}

fonts::write_emoji_config() {
    cat <<'XML'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE fontconfig SYSTEM "fonts.dtd">
<fontconfig>
  <alias>
    <family>serif</family>
    <prefer><family>Apple Color Emoji</family></prefer>
  </alias>
  <alias>
    <family>sans-serif</family>
    <prefer><family>Apple Color Emoji</family></prefer>
  </alias>
  <alias>
    <family>monospace</family>
    <prefer><family>Apple Color Emoji</family></prefer>
  </alias>
  <match target="pattern">
    <test qual="any" name="family"><string>emoji</string></test>
    <edit name="family" mode="assign" binding="strong">
      <string>Apple Color Emoji</string>
    </edit>
  </match>
  <match target="pattern">
    <test qual="any" name="family"><string>Noto Color Emoji</string></test>
    <edit name="family" mode="assign" binding="same">
      <string>Apple Color Emoji</string>
    </edit>
  </match>
</fontconfig>
XML
}

fonts::install_emoji_config() {
    local new="$TEMP_DIR/$EMOJI_CONFIG_NAME"

    fonts::write_emoji_config > "$new"

    if cmp -s -- "$new" "$EMOJI_CONFIG"; then
        return 0
    fi

    # Keep a copy of a config that was edited by hand.
    fonts::run_for_scope install -D -m 0644 --backup=simple --suffix=.bak -- "$new" "$EMOJI_CONFIG"
}

fonts::copy_files() {
    local id directory

    for id in "${SELECTED_FONTS[@]}"; do
        directory="$INSTALL_ROOT/${FONT_DESTINATION[$id]}"

        fonts::run_for_scope install -d -m 0755 -- "$directory" || return 1
        fonts::run_for_scope install -m 0644 -t "$directory" -- "$TEMP_DIR/$id/files"/* || return 1
    done

    if fonts::selected apple-emoji && [[ "$SET_DEFAULT_EMOJI" == true ]]; then
        fonts::install_emoji_config || return 1
    fi

    fonts::run_for_scope fc-cache -f "$INSTALL_ROOT"
}

fonts::install() {
    local id

    fonts::require_tools

    TEMP_DIR="$(mktemp -d)"
    trap 'rm -rf -- "$TEMP_DIR"' EXIT

    for id in "${SELECTED_FONTS[@]}"; do
        fonts::prepare "$id"
    done

    cli::run "$INSTALL_ROOT" fonts::copy_files || exit 1
}

fonts::remove() {
    local id

    for id in "${SELECTED_FONTS[@]}"; do
        fonts::find_installed "$id"

        fonts::run_for_scope rm -f -- "${FONT_FILES[@]}"
        fonts::run_for_scope rmdir --ignore-fail-on-non-empty -- "$INSTALL_ROOT/${FONT_DESTINATION[$id]}"

        if [[ "$id" == apple-emoji && "$SET_DEFAULT_EMOJI" == true && -f "$EMOJI_CONFIG" ]]; then
            fonts::run_for_scope rm -f -- "$EMOJI_CONFIG"
        fi

        cli::success "removed ${FONT_LABEL[$id]}"
    done

    if [[ -d "$INSTALL_ROOT" ]]; then
        cli::run 'font cache' fonts::run_for_scope fc-cache -f "$INSTALL_ROOT" || exit 1
    fi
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

    common::require_linux

    if [[ "${1:-}" == --status ]]; then
        fonts::status

        return
    fi

    fonts::parse_args "$@"
    fonts::choose

    cli::start Fonts

    if [[ "$SCOPE" == system ]]; then
        packages::sudo
    fi

    if [[ "$OPERATION" == remove ]]; then
        fonts::remove
    else
        fonts::install
    fi
}

main "$@"
