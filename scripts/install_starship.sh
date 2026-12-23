#!/usr/bin/env bash
set -euo pipefail

source "$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/../lib/setup.sh"

source "$LIB_DIR/download.sh"

readonly CONFIG_MARKER="# Managed by install_starship.sh; local changes will be replaced."

CONFIG_PATH=""
CONFIG_MODE=""
STARSHIP_BIN=""
TEMP_BINARY_DIR=""
TEMP_CONFIG=""
FLAVOR=''

starship::parse_args() {
    while (( $# )); do
        case "$1" in
            --flavor|--keep-config)
                [[ -z "$FLAVOR" ]] || cli::die 'Choose one --flavor or --keep-config.'
                if [[ "$1" == --keep-config ]]; then
                    FLAVOR=keep
                else
                    case "${2:-}" in
                        frappe|latte|macchiato|mocha) FLAVOR="$2" ;;
                        *) cli::die 'Choose frappe, latte, macchiato or mocha with --flavor.' ;;
                    esac
                    shift
                fi
            ;;
            -h|--help)
                cli::usage './scripts/install_starship.sh [options]' \
                    'Set up Starship in Zsh with Catppuccin Powerline.' \
                    '    --flavor NAME' 'frappe (default), latte, macchiato or mocha' \
                    '    --keep-config' 'enable Starship without changing its configuration'
                exit 0
            ;;
            *) cli::die "Unknown option: $1" ;;
        esac
        shift
    done

    FLAVOR="${FLAVOR:-frappe}"
}

starship::cleanup() {
    [[ -z "$TEMP_BINARY_DIR" ]] || common::exec_as_target rm -rf -- "$TEMP_BINARY_DIR" || true
    [[ -z "$TEMP_CONFIG" ]] || common::exec_as_target rm -f -- "$TEMP_CONFIG" || true
}

starship::ensure_dependencies() {
    local command_name
    local -a packages=()

    for command_name in "$@"; do
        command -v "$command_name" >/dev/null 2>&1 || packages+=("$command_name")
    done

    (( ${#packages[@]} )) || return 0
    command -v apt-get >/dev/null 2>&1 ||
        cli::die "Missing ${packages[*]}. Install them with your package manager, then rerun."

    cli::step "Installing missing packages: ${packages[*]}"
    common::run_privileged apt-get update
    common::run_privileged apt-get install -y "${packages[@]}"
}

starship::find_binary() {
    local candidate found

    found="$(common::run_as_target 'command -v starship' 2>/dev/null || true)"
    found="${found##*$'\n'}"

    for candidate in "$found" "$TARGET_HOME/.local/bin/starship" /usr/local/bin/starship /usr/bin/starship; do
        if [[ -x "$candidate" ]]; then
            printf '%s\n' "$candidate"

            return 0
        fi
    done

    return 1
}

starship::install_binary() {
    local arch triplet directory binary

    if STARSHIP_BIN="$(starship::find_binary)"; then
        cli::success 'Use existing Starship'
        cli::detail "$STARSHIP_BIN"

        return
    fi

    arch="$(uname -m)"
    case "$arch" in
        x86_64|aarch64) triplet="$arch-unknown-linux-musl" ;;
        i?86) triplet=i686-unknown-linux-musl ;;
        armv7l) triplet=arm-unknown-linux-musleabihf ;;
        riscv64) triplet=riscv64gc-unknown-linux-musl ;;
        *) cli::die 'Install Starship with your package manager for this architecture, then rerun.' ;;
    esac

    cli::success 'Select Linux release' "$arch"

    starship::ensure_dependencies curl tar gzip
    cli::success 'Check download tools'

    directory="$TARGET_HOME/.local/bin"
    STARSHIP_BIN="$directory/starship"

    common::exec_as_target mkdir -p -- "$directory"
    TEMP_BINARY_DIR="$(common::exec_as_target mktemp -d "$directory/.starship.XXXXXXXX")"
    binary="$TEMP_BINARY_DIR/starship"

    cli::step 'Downloading the latest Starship release'

    common::curl_https "https://github.com/starship/starship/releases/latest/download/starship-$triplet.tar.gz" |
        common::exec_as_target tar -xzO -f - -- starship |
        common::exec_as_target tee -- "$binary" >/dev/null ||
        cli::die 'Could not download or extract Starship.'

    common::exec_as_target test -s "$binary" ||
        cli::die 'The Starship archive did not contain a usable binary.'

    common::exec_as_target chmod 0755 -- "$binary"
    common::exec_as_target mv -nT -- "$binary" "$STARSHIP_BIN"
    common::exec_as_target test ! -e "$binary" || cli::die "Refusing to replace $STARSHIP_BIN."

    cli::success 'Install Starship binary'
    cli::detail "$STARSHIP_BIN"
}

starship::prepare_config_target() {
    local directory

    CONFIG_MODE="$(common::config_mode "$CONFIG_PATH")"

    if common::target_path_exists "$CONFIG_PATH" &&
        ! common::exec_as_target grep -Fqx -- "$CONFIG_MARKER" "$CONFIG_PATH"; then
        cli::die "Refusing to replace unmanaged Starship config: $CONFIG_PATH"
    fi

    directory="$(dirname -- "$CONFIG_PATH")"
    common::exec_as_target mkdir -p -- "$directory"
    TEMP_CONFIG="$(common::exec_as_target mktemp "$directory/.starship-config.XXXXXXXX")"
}

starship::generate_config() {
    local preset

    preset="$(common::exec_as_target "$STARSHIP_BIN" preset catppuccin-powerline)" ||
        cli::die 'This Starship binary does not support the Catppuccin Powerline preset. Upgrade Starship, then rerun.'

    if ! awk -v marker="$CONFIG_MARKER" -v palette="catppuccin_$FLAVOR" '
        BEGIN {
            print marker
        }

        /^palette[[:space:]]*=/ {
            $0 = "palette = \047" palette "\047"
            palette_count++
        }

        $0 == "[palettes." palette "]" { found = 1 }

        {
            rounded += gsub(/\[\]/, "[]")
            print
        }

        END {
            if (palette_count != 1 || !found || !rounded) {
                exit 1
            }
        }
    ' <<< "$preset" | common::exec_as_target tee -- "$TEMP_CONFIG" >/dev/null; then
        cli::die "Could not generate the catppuccin_$FLAVOR preset."
    fi

    common::exec_as_target chmod "$CONFIG_MODE" -- "$TEMP_CONFIG"
}

starship::configure_zsh() {
    local init_line directory

    directory="$(common::zsh_config_dir)"
    printf -v init_line 'eval "$(%q init zsh)"' "$STARSHIP_BIN"

    common::update_shell_config starship "$directory/.zshrc" "$init_line"
}

main() {
    local display

    starship::parse_args "$@"
    common::require_linux
    common::require_target_user

    trap starship::cleanup EXIT
    CONFIG_PATH="${STARSHIP_CONFIG:-$TARGET_HOME/.config/starship.toml}"

    cli::start 'Starship prompt'
    if [[ "$FLAVOR" == keep ]]; then
        cli::field 'Preset' 'Keep current settings'
    else
        case "$FLAVOR" in
            frappe)    display='Frappé' ;;
            latte)     display=Latte ;;
            macchiato) display=Macchiato ;;
            mocha)     display=Mocha ;;
        esac
        cli::field 'Preset' "Catppuccin $display"
    fi
    cli::field 'Config' "$CONFIG_PATH"
    cli::field 'Shell' "Zsh for $TARGET_USER"

    if [[ "$FLAVOR" != keep ]]; then
        starship::prepare_config_target
    fi
    starship::ensure_dependencies zsh
    cli::success 'Check Zsh'

    starship::install_binary
    if [[ "$FLAVOR" != keep ]]; then
        starship::generate_config
        cli::success 'Generate prompt'
    fi

    starship::configure_zsh
    cli::success 'Configure Zsh'

    if [[ "$FLAVOR" != keep ]]; then
        common::exec_as_target mv -fT -- "$TEMP_CONFIG" "$CONFIG_PATH"
        cli::success "Write ${CONFIG_PATH##*/}"
    fi

    cli::summary 'Starship configured'
    cli::detail 'Start a new shell with: exec zsh'
}

main "$@"
