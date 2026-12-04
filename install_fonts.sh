#!/usr/bin/env bash
set -euo pipefail

source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/common.sh"

(( BASH_VERSINFO[0] >= 4 )) || common::die 'install_fonts.sh requires Bash 4 or newer.'

SCOPE=""
EMOJI_CONFIG=true
TEMP_DIR=""
INSTALL_ROOT=""
FONTCONFIG_ROOT=""
APPLE_CONFIG_NAME="99-dotfiles-apple-color-emoji.conf"
APPLE_CONFIG_MARKER="Managed by install_fonts.sh; local changes will be replaced."

declare -a FONT_IDS=()
declare -a SELECTED_FONTS=()
declare -a COLLECTED_FILES=()
declare -a INSTALLED_DIRS=()

declare -A FONT_LABEL=()
declare -A FONT_REPOSITORY=()
declare -A FONT_ASSET=()
declare -A FONT_GLOB=()
declare -A FONT_DESTINATION=()
declare -A SELECTED_FONT_SET=()

fonts::register() {
    local id="$1"

    FONT_IDS+=("$id")
    FONT_LABEL["$id"]="$2"
    FONT_REPOSITORY["$id"]="$3"
    FONT_ASSET["$id"]="$4"
    FONT_GLOB["$id"]="$5"
    FONT_DESTINATION["$id"]="$6"
}

fonts::register_catalog() {
    fonts::register jetbrains-mono 'JetBrainsMono Nerd Font' 'ryanoasis/nerd-fonts' \
        'JetBrainsMono.tar.xz' 'JetBrainsMonoNerdFont-*.ttf' 'JetBrainsMonoNerd'

    fonts::register sf-mono 'SF Mono Nerd Font' 'fluffy-flufff/SF-Mono-Nerd-Font' \
        'SFMonoNerdFont.tar.xz' 'SFMonoNerdFont-*.otf' 'SFMonoNerdFont'

    fonts::register sf-mono-terminal 'SF Mono Terminal Nerd Font' 'fluffy-flufff/SF-Mono-Nerd-Font' \
        'SFMonoTerminalNerdFont.tar.xz' 'SFMonoTerminalNerdFont-*.ttf' 'SFMonoTerminalNerdFont'

    fonts::register apple-emoji 'Apple Color Emoji' 'samuelngs/apple-emoji-ttf' \
        'AppleColorEmoji-Linux.ttf' 'AppleColorEmoji-Linux.ttf' 'AppleColorEmoji'
}

fonts::list() {
    local id

    common::step 'Available fonts (latest stable release)'

    for id in "${FONT_IDS[@]}"; do
        printf '  %-18s %-30s %s\n' \
            "$id" \
            "${FONT_LABEL[$id]}" \
            "${FONT_REPOSITORY[$id]}"
    done
}

fonts::usage() {
    common::usage './install_fonts.sh [options] FONT...' \
        $'Install fonts from the catalog.\nUse all for every family or sf-mono for both SF Mono families.' \
        '    --user'           'install for the current user (default)' \
        '    --system'         'install system-wide' \
        '    --set-default'    'prefer Apple Color Emoji (default)' \
        '    --no-set-default' 'skip Apple Color Emoji fontconfig changes' \
        '    --list'           'list available fonts'
}

fonts::usage_error() {
    common::error "$*"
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

    case "$1" in
        all) set -- "${FONT_IDS[@]}" ;;
        sf-mono) set -- sf-mono sf-mono-terminal ;;
    esac

    for id in "$@"; do
        [[ -n "$id" ]] || fonts::usage_error "Font names cannot be empty."
        [[ -n "${FONT_LABEL[$id]+registered}" ]] || fonts::usage_error "Unknown font: $id"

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
            --set-default|--emoji-config) EMOJI_CONFIG=true ;;
            --no-set-default|--no-emoji-config) EMOJI_CONFIG=false ;;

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

    if [[ "${#SELECTED_FONTS[@]}" -eq 0 ]]; then
        fonts::usage_error "Choose at least one font."
    fi

    SCOPE="${SCOPE:-user}"
    [[ -n "${SELECTED_FONT_SET[apple-emoji]+selected}" ]] || EMOJI_CONFIG=false
}

fonts::check_requirements() {
    local command_name id
    local -a commands=(curl fc-cache fc-scan find install mkdir mktemp rm)

    for id in "${SELECTED_FONTS[@]}"; do
        if [[ "${FONT_ASSET[$id]}" == *.tar.xz ]]; then
            commands+=(tar xz)

            break
        fi
    done

    [[ "$EMOJI_CONFIG" == false ]] || commands+=(cat grep)
    [[ "$SCOPE" != system || "$EUID" -eq 0 ]] || commands+=(sudo)

    for command_name in "${commands[@]}"; do
        command -v "$command_name" >/dev/null 2>&1 ||
            common::die "Missing required command: $command_name"
    done
}

fonts::run_for_scope() {
    if [[ "$SCOPE" == "system" ]]; then
        common::run_privileged "$@"
    else
        "$@"
    fi
}

fonts::xdg_home() {
    local variable="$1" fallback="$2"
    local directory="${!variable:-}"

    if [[ "$directory" == /* ]]; then
        printf '%s\n' "$directory"

        return
    fi

    [[ -z "$directory" ]] || common::warn "Ignoring relative $variable: $directory"
    [[ "${HOME:-}" == /* ]] || common::die "HOME must be absolute when $variable is not set."

    printf '%s/%s\n' "$HOME" "$fallback"
}

fonts::resolve_paths() {
    if [[ "$SCOPE" == "system" ]]; then
        INSTALL_ROOT="/usr/local/share/fonts"
        FONTCONFIG_ROOT="/etc/fonts/conf.d"
        common::step "System-wide install selected. Privileged writes will use sudo when needed."

        return
    fi

    if [[ "$EUID" -eq 0 ]]; then
        common::die "Refusing a user install as root. Use --system for a system install."
    fi

    INSTALL_ROOT="$(fonts::xdg_home XDG_DATA_HOME '.local/share')/fonts"

    if [[ "$EMOJI_CONFIG" == true ]]; then
        FONTCONFIG_ROOT="$(fonts::xdg_home XDG_CONFIG_HOME '.config')/fontconfig/conf.d"
    fi

    common::step "User install selected."
}

fonts::create_temp_dir() {
    local temp_root="${TMPDIR:-/tmp}"

    if [[ "$temp_root" != /* || ! -d "$temp_root" ]]; then
        common::warn "Ignoring unusable TMPDIR: $temp_root"
        temp_root="/tmp"
    fi

    temp_root="${temp_root%/}"
    temp_root="${temp_root:-/tmp}"

    TEMP_DIR="$(mktemp -d "$temp_root/dotfiles-fonts.XXXXXXXX")" ||
        common::die "Could not create a temporary directory under $temp_root."
    [[ "$TEMP_DIR" == "$temp_root"/dotfiles-fonts.* ]] ||
        common::die "Unexpected temporary directory: $TEMP_DIR"

    trap 'rm -rf -- "$TEMP_DIR"' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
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

    [[ -s "$font_file" ]] || common::die "Downloaded font is empty: ${font_file##*/}"

    reported_families="$(fc-scan --format='%{family}\n' "$font_file")" ||
        common::die "Could not read font metadata from ${font_file##*/}."

    reported_families="${reported_families//$'\n'/,}"

    [[ ",$reported_families," == *",$expected_family,"* ]] ||
        common::die "Unexpected family in ${font_file##*/}: ${reported_families:-unknown}"
}

fonts::prepare() {
    local id="$1"
    local stage_dir="$TEMP_DIR/stage-$id"
    local asset="${FONT_ASSET[$id]}"
    local download_url="https://github.com/${FONT_REPOSITORY[$id]}/releases/latest/download/$asset"
    local payload="$stage_dir/$asset"
    local font_file basename
    local -A basenames=()

    mkdir -p -- "$stage_dir"

    if [[ "$asset" == *.tar.xz ]]; then
        payload="$TEMP_DIR/$id-$asset"
    fi

    common::step "Downloading the latest ${FONT_LABEL[$id]} release asset..."
    common::curl_https "$download_url" --output "$payload" ||
        common::die "Download failed: $asset"

    if [[ "$asset" == *.tar.xz ]]; then
        tar --extract --xz --file="$payload" --directory="$stage_dir" \
            --no-same-owner --no-same-permissions ||
            common::die "Could not extract the ${FONT_LABEL[$id]} archive."
    fi

    find "$stage_dir" -type f -name "${FONT_GLOB[$id]}" -print0 > "$TEMP_DIR/$id.files" ||
        common::die "Could not list the staged ${FONT_LABEL[$id]} files."

    fonts::collect_files "$id"

    if [[ "${#COLLECTED_FILES[@]}" -eq 0 ]]; then
        common::die "No matching font files were found for ${FONT_LABEL[$id]}."
    fi

    for font_file in "${COLLECTED_FILES[@]}"; do
        basename="${font_file##*/}"

        [[ -z "${basenames[$basename]+seen}" ]] ||
            common::die "Duplicate font filename in ${FONT_LABEL[$id]}: $basename"

        basenames["$basename"]=true
        fonts::verify_font_file "$id" "$font_file"
    done

    common::detail \
        "Validated ${#COLLECTED_FILES[@]} ${FONT_LABEL[$id]} font file(s)"
}

fonts::validate_install_target() {
    local id="$1"
    local destination="$INSTALL_ROOT/${FONT_DESTINATION[$id]}"

    if [[ -L "$destination" ]]; then
        common::die "Refusing to install through a symbolic link: $destination"
    fi

    if [[ -e "$destination" ]] && [[ ! -d "$destination" ]]; then
        common::die "Font destination exists but is not a directory: $destination"
    fi
}

fonts::install_font() {
    local id="$1"
    local destination="$INSTALL_ROOT/${FONT_DESTINATION[$id]}"

    fonts::collect_files "$id"
    fonts::validate_install_target "$id"

    common::step "Installing ${FONT_LABEL[$id]} to $destination..."
    fonts::run_for_scope install -d -m 0755 -- "$destination"
    fonts::run_for_scope install -m 0644 -- "${COLLECTED_FILES[@]}" "$destination/"

    INSTALLED_DIRS+=("$destination")
    common::detail \
        "Installed ${#COLLECTED_FILES[@]} ${FONT_LABEL[$id]} font file(s)"
}

fonts::validate_apple_config_target() {
    local target="$FONTCONFIG_ROOT/$APPLE_CONFIG_NAME"

    [[ ! -L "$target" ]] || common::die "Refusing to replace a symbolic-link fontconfig fragment: $target"
    [[ -e "$target" ]] || return 0
    [[ -f "$target" ]] || common::die "Fontconfig target exists but is not a file: $target"

    grep -Fq -- "$APPLE_CONFIG_MARKER" "$target" ||
        common::die "Refusing to replace an unmanaged fontconfig fragment: $target"
}

fonts::configure_apple_emoji() {
    local source_file="$TEMP_DIR/$APPLE_CONFIG_NAME"
    local target="$FONTCONFIG_ROOT/$APPLE_CONFIG_NAME"

    fonts::validate_apple_config_target

    cat > "$source_file" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE fontconfig SYSTEM "fonts.dtd">
<!-- $APPLE_CONFIG_MARKER -->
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

    common::step "Installing the Apple Color Emoji fontconfig fragment..."
    fonts::run_for_scope install -d -m 0755 -- "$FONTCONFIG_ROOT"
    fonts::run_for_scope install -m 0644 -- "$source_file" "$target"
    common::detail "Installed fontconfig fragment at $target"
}

main() {
    local id

    fonts::register_catalog
    fonts::parse_args "$@"

    common::require_linux
    fonts::resolve_paths
    fonts::check_requirements

    if [[ "$EMOJI_CONFIG" == true ]]; then
        fonts::validate_apple_config_target
    fi

    fonts::create_temp_dir

    for id in "${SELECTED_FONTS[@]}"; do
        fonts::prepare "$id"
        fonts::validate_install_target "$id"
    done

    for id in "${SELECTED_FONTS[@]}"; do
        fonts::install_font "$id"
    done

    if [[ "$EMOJI_CONFIG" == true ]]; then
        fonts::configure_apple_emoji
    fi

    common::step "Refreshing the font cache..."
    fonts::run_for_scope fc-cache -f "${INSTALLED_DIRS[@]}" >/dev/null ||
        common::die "Font cache refresh failed."

    common::detail "Font cache refreshed"
    common::summary "Installed ${#SELECTED_FONTS[@]} font family selection(s)"
}

main "$@"
