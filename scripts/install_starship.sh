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

    if ! awk -v marker="$CONFIG_MARKER" '
        BEGIN {
            print marker
        }

        /^palette[[:space:]]*=/ {
            $0 = "palette = \047catppuccin_frappe\047"
            palette_count++
        }

        /^\[palettes\.catppuccin_frappe\]$/ { frappe = 1 }

        {
            rounded += gsub(/\[\]/, "[]")
            print
        }

        END {
            if (palette_count != 1 || !frappe || !rounded) {
                exit 1
            }
        }
    ' <<< "$preset" | common::exec_as_target tee -- "$TEMP_CONFIG" >/dev/null; then
        cli::die "Could not generate the Catppuccin Frappé config."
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
    cli::parse_no_options './scripts/install_starship.sh [options]' \
        'Set up Starship with the Catppuccin Frappé prompt.' "$@"

    common::require_linux
    common::require_target_user

    trap starship::cleanup EXIT
    CONFIG_PATH="${STARSHIP_CONFIG:-$TARGET_HOME/.config/starship.toml}"

    cli::start 'Starship prompt'
    cli::field 'Preset' 'Catppuccin Frappé, rounded separators'
    cli::field 'Config' "$CONFIG_PATH"
    cli::field 'Shell' "Zsh for $TARGET_USER"

    starship::prepare_config_target
    starship::ensure_dependencies zsh
    cli::success 'Check Zsh'

    starship::install_binary
    starship::generate_config
    cli::success 'Generate prompt'

    starship::configure_zsh
    cli::success 'Configure Zsh'

    common::exec_as_target mv -fT -- "$TEMP_CONFIG" "$CONFIG_PATH"
    cli::success "Write ${CONFIG_PATH##*/}"

    cli::summary 'Starship configured'
    cli::detail 'Start a new shell with: exec zsh'
}

main "$@"
