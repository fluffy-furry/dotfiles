#!/usr/bin/env bash
set -euo pipefail

source "$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/../lib/setup.sh"

(( BASH_VERSINFO[0] >= 4 )) || cli::die 'install_fonts.sh requires Bash 4 or newer.'

source "$LIB_DIR/font_catalog.sh"
source "$LIB_DIR/font_status.sh"
source "$LIB_DIR/font_transaction.sh"
source "$LIB_DIR/font_menu.sh"
source "$LIB_DIR/download.sh"

MODE=menu
SCOPE=''
EMOJI_PREFERENCE=''
EMOJI_CONFIG=true

declare -a SELECTED_FONTS=() FONT_SCOPES=() COLLECTED_FILES=()
declare -A SELECTED_FONT_SET=() REMOVABLE=()

fonts::list() {
    local id label

    cli::start 'Available fonts'
    cli::detail 'Latest stable releases'

    for id in "${FONT_IDS[@]}"; do
        if cli::terminal && (( UI_WIDTH < 56 )); then
            cli::paint '1;36' "  $id"
            printf '\n    %s\n    %s\n' "${FONT_LABEL[$id]}" "${FONT_REPOSITORY[$id]}"
        else
            printf -v label '  %-16s' "$id"
            cli::paint '1;36' "$label"
            printf '  %s\n%20s%s\n' "${FONT_LABEL[$id]}" '' "${FONT_REPOSITORY[$id]}"
        fi
    done
}

fonts::usage() {
    cli::usage './scripts/install_fonts.sh [options] [FONT...]' \
        $'With no arguments, use Space to check families and Enter to continue.\nSpecify sf-mono and sf-mono-terminal separately, or use all for every family.' \
        '    --user'           'manage fonts for the current user (default)' \
        '    --system'         'manage fonts system-wide' \
        '    --set-default'    'prefer Apple Color Emoji (command-line default)' \
        '    --no-set-default' 'leave Apple Color Emoji fontconfig unchanged' \
        '    --remove'         'move managed files to a recovery folder' \
        '    --yes'            'apply explicit selections without confirmation' \
        '    --status'         'check user and system fonts' \
        '    --list'           'list available fonts'
}

fonts::usage_error() {
    cli::error "$*"
    printf '\n' >&2
    fonts::usage >&2

    exit 2
}

fonts::set_scope() {
    local requested_scope="$1"

    if [[ -n "$SCOPE" && "$SCOPE" != "$requested_scope" ]]; then
        fonts::usage_error "Choose either --user or --system, not both."
    fi

    SCOPE="$requested_scope"
}

fonts::select() {
    local id

    if [[ "$1" == all ]]; then
        set -- "${FONT_IDS[@]}"
    fi

    for id in "$@"; do
        [[ "$id" =~ ^[a-z-]+$ && -n "${FONT_LABEL[$id]+registered}" ]] || fonts::usage_error "Unknown font: $id"

        if [[ -z "${SELECTED_FONT_SET[$id]+selected}" ]]; then
            SELECTED_FONT_SET["$id"]=true
            SELECTED_FONTS+=("$id")
        fi
    done
}

fonts::parse_args() {
    local argument

    while (( $# )); do
        case "$1" in
            --user|--system) fonts::set_scope "${1#--}" ;;
            --set-default|--emoji-config) EMOJI_PREFERENCE=true ;;
            --no-set-default|--no-emoji-config) EMOJI_PREFERENCE=false ;;
            --remove) OPERATION=remove ;;
            --yes) MODE=yes ;;

            --list)
                fonts::list

                exit 0
            ;;

            -h|--help)
                fonts::usage

                exit 0
            ;;

            --)
                shift

                for argument in "$@"; do
                    fonts::select "$argument"
                done

                break
            ;;

            -*) fonts::usage_error "Unknown option: $1" ;;
            *) fonts::select "$1" ;;
        esac

        shift
    done

    if (( ${#SELECTED_FONTS[@]} )); then
        [[ "$MODE" == yes ]] || MODE=review
        SCOPE="${SCOPE:-user}"
    elif [[ "$MODE" == yes || ! -t 0 || ! -t 1 || ! -t 2 ]]; then
        fonts::usage_error 'Specify font IDs or all. Use --yes for unattended setup.'
    fi

    EMOJI_CONFIG="${EMOJI_PREFERENCE:-true}"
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
    local -a available=()

    for scope in "${FONT_SCOPES[@]}"; do
        if [[ "$scope" == user ]]; then
            (( EUID != 0 )) || cli::die 'Run as your user to manage personal fonts, or specify --system.'
            [[ "${HOME:-}" == /* && "$HOME" != / ]] || cli::die 'Expected an absolute home directory.'
        fi

        fonts::scan "$scope"
        REMOVABLE[$scope]=false
        for id in "${FONT_IDS[@]}"; do
            if fonts::removable "$scope" "$id"; then
                REMOVABLE[$scope]=true
                CAN_REMOVE=true
            fi
        done
    done

    if [[ "$OPERATION" == remove ]]; then
        if [[ "$MODE" != menu ]]; then
            [[ "${FONT_RECORD_ID[$SCOPE]}" != unsafe ]] || cli::die "Unsafe font record: $FONT_RECORD"
            for id in "${SELECTED_FONTS[@]}"; do
                if fonts::removable "$SCOPE" "$id"; then available+=("$id"); fi
            done
            SELECTED_FONTS=()
            SELECTED_FONT_SET=()
            for id in "${available[@]}"; do fonts::select "$id"; done
        fi

        if [[ "$CAN_REMOVE" == false || ( "$MODE" != menu && "${#available[@]}" == 0 ) ]]; then
            cli::summary 'No matching managed font files to remove'
            exit 0
        fi
    fi

    menu::wizard "$MODE" Fonts \
        'Install or repair' fonts::page 3 \
        'Remove families' fonts::page 3
}

fonts::check_requirements() {
    local command_name id
    local -a commands=(cmp fc-cache flock install mkdir mktemp mv rm rmdir sha256sum stat)

    if [[ "$OPERATION" == install ]]; then
        commands+=(curl fc-scan find)
        for id in "${SELECTED_FONTS[@]}"; do
            if [[ "${FONT_ASSET[$id]}" == *.tar.xz ]]; then
                commands+=(tar xz)
                break
            fi
        done
    fi

    [[ "$SCOPE" != system || "$EUID" -eq 0 ]] || commands+=(sudo)

    for command_name in "${commands[@]}"; do
        command -v "$command_name" >/dev/null 2>&1 ||
            cli::die "Missing required command: $command_name"
    done
}

fonts::create_temp_dir() {
    local temp_root="${TMPDIR:-/tmp}" directory

    if (( EUID == 0 )); then temp_root=/tmp; fi
    if [[ "$temp_root" != /* || ! -d "$temp_root" ]]; then
        cli::warn "Ignoring unusable TMPDIR: $temp_root"
        temp_root="/tmp"
    fi

    temp_root="${temp_root%/}"
    temp_root="${temp_root:-/tmp}"

    directory="$(mktemp -d "$temp_root/dotfiles-fonts.XXXXXXXX")" ||
        cli::die "Could not create a temporary directory under $temp_root."
    [[ "${directory%/*}" == "$temp_root" && "${directory##*/}" == dotfiles-fonts.???????? &&
       -d "$directory" && ! -L "$directory" && -O "$directory" ]] ||
        cli::die "Unexpected temporary directory: $directory"
    TEMP_DIR="$directory"
}

fonts::collect_files() {
    local font_file

    COLLECTED_FILES=()

    while IFS= read -r -d '' font_file; do
        COLLECTED_FILES+=("$font_file")
    done < "$TEMP_DIR/$1.files"
}

fonts::verify_font_file() {
    local id="$1"
    local font_file="$2"
    local expected_family="${FONT_LABEL[$id]}"
    local reported_families

    [[ -f "$font_file" && ! -L "$font_file" && -s "$font_file" && "$(stat -c %h -- "$font_file")" == 1 ]] ||
        cli::die "Invalid downloaded font: ${font_file##*/}"

    reported_families="$(fc-scan --format='%{family}\n' "$font_file")" ||
        cli::die "Could not read font metadata from ${font_file##*/}."

    reported_families="${reported_families//$'\n'/,}"

    [[ ",$reported_families," == *",$expected_family,"* ]] ||
        cli::die "Unexpected family in ${font_file##*/}: ${reported_families:-unknown}"
}

fonts::prepare() {
    local id="$1"
    local stage_dir="$TEMP_DIR/stage-$id"
    local asset="${FONT_ASSET[$id]}"
    local download_url="https://github.com/${FONT_REPOSITORY[$id]}/releases/latest/download/$asset"
    local payload="$stage_dir/$asset"
    local font_file basename
    local -A basenames=()

    mkdir -- "$stage_dir"
    if [[ "$asset" == *.tar.xz ]]; then
        mkdir -- "$TEMP_DIR/download-$id"
        payload="$TEMP_DIR/download-$id/$asset"
    fi

    cli::step "Downloading ${FONT_LABEL[$id]}"
    common::curl_https "$download_url" --output "$payload" ||
        cli::die "Download failed: $asset"

    if [[ "$asset" == *.tar.xz ]]; then
        tar --extract --xz --file="$payload" --directory="$stage_dir" \
            --no-same-owner --no-same-permissions ||
            cli::die "Could not extract the ${FONT_LABEL[$id]} archive."
    fi

    find "$stage_dir" -type f -name "${FONT_GLOB[$id]}" -print0 > "$TEMP_DIR/$id.files" ||
        cli::die "Could not list the staged ${FONT_LABEL[$id]} files."

    fonts::collect_files "$id"

    if [[ "${#COLLECTED_FILES[@]}" -eq 0 ]]; then
        cli::die "No matching font files were found for ${FONT_LABEL[$id]}."
    fi

    for font_file in "${COLLECTED_FILES[@]}"; do
        basename="${font_file##*/}"
        [[ "$basename" =~ ^[a-zA-Z0-9_-]+\.(otf|ttf)$ ]] || cli::die 'Unexpected font filename.'

        [[ -z "${basenames[$basename]+seen}" ]] ||
            cli::die "Duplicate font filename in ${FONT_LABEL[$id]}: $basename"

        basenames["$basename"]=true
        fonts::verify_font_file "$id" "$font_file"
    done

    cli::success "Validate ${FONT_LABEL[$id]}"
}

fonts::prepare_apple_config() {
    cat > "$TEMP_DIR/$APPLE_CONFIG_NAME" <<'EOF'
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
EOF
}

fonts::install() {
    local id file destination

    fonts::create_temp_dir
    for id in "${SELECTED_FONTS[@]}"; do fonts::prepare "$id"; done
    if [[ "$EMOJI_CONFIG" == true ]]; then fonts::prepare_apple_config; fi

    fonts::lock
    for id in "${SELECTED_FONTS[@]}"; do
        destination="$INSTALL_ROOT/${FONT_DESTINATION[$id]}"
        fonts::collect_files "$id"
        for file in "${COLLECTED_FILES[@]}"; do
            fonts::stage_file "$file" "$destination/${file##*/}"
        done
    done

    if [[ "$EMOJI_CONFIG" == true ]]; then
        fonts::stage_file "$TEMP_DIR/$APPLE_CONFIG_NAME" "$FONTCONFIG_ROOT/$APPLE_CONFIG_NAME"
    fi
    fonts::publish "${FONT_PENDING[@]}"
}

fonts::remove() {
    local id

    fonts::lock
    for id in "${SELECTED_FONTS[@]}"; do
        fonts::take "$id" "$INSTALL_ROOT/${FONT_DESTINATION[$id]}"
    done
    if [[ "$EMOJI_CONFIG" == true ]]; then fonts::take config "$FONTCONFIG_ROOT"; fi
    (( ${#FONT_TARGETS[@]} )) || cli::die 'No verified font files selected.'
}

main() {
    if [[ $# == 1 && "$1" == --status ]]; then
        common::require_linux
        fonts::status
        return
    fi

    fonts::parse_args "$@"
    common::require_linux
    fonts::choose

    cli::start 'Font setup'
    fonts::check_requirements
    cli::success 'Check dependencies'

    trap fonts::cleanup EXIT
    trap 'exit 129' HUP
    trap 'exit 130' INT
    trap 'exit 131' QUIT
    trap 'exit 143' TERM

    if [[ "$OPERATION" == remove ]]; then
        fonts::remove
    else
        fonts::install
    fi
    fonts::commit
}

main "$@"
