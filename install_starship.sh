#!/usr/bin/env bash
set -euo pipefail

source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/common.sh"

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
        common::die "Missing ${packages[*]}. Install them with your package manager, then rerun."

    common::step "Installing missing packages: ${packages[*]}"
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
    local triplet directory binary

    if STARSHIP_BIN="$(starship::find_binary)"; then
        common::detail "Starship is already installed: $STARSHIP_BIN"

        return
    fi

    case "$(uname -m)" in
        x86_64|aarch64) triplet="$(uname -m)-unknown-linux-musl" ;;
        i?86) triplet=i686-unknown-linux-musl ;;
        armv7l) triplet=arm-unknown-linux-musleabihf ;;
        riscv64) triplet=riscv64gc-unknown-linux-musl ;;
        *) common::die 'Install Starship with your package manager for this architecture, then rerun.' ;;
    esac

    starship::ensure_dependencies curl tar gzip
    directory="$TARGET_HOME/.local/bin"
    STARSHIP_BIN="$directory/starship"
    common::exec_as_target mkdir -p -- "$directory"
    TEMP_BINARY_DIR="$(common::exec_as_target mktemp -d "$directory/.starship.XXXXXXXX")"
    binary="$TEMP_BINARY_DIR/starship"

    common::step 'Downloading the latest Starship release...'
    common::curl_https "https://github.com/starship/starship/releases/latest/download/starship-$triplet.tar.gz" |
        common::exec_as_target tar -xzO -f - -- starship |
        common::exec_as_target tee -- "$binary" >/dev/null ||
        common::die 'Could not download or extract Starship.'
    common::exec_as_target test -s "$binary" || common::die 'The Starship archive did not contain a usable binary.'

    common::exec_as_target chmod 0755 -- "$binary"
    common::exec_as_target mv -nT -- "$binary" "$STARSHIP_BIN"
    common::exec_as_target test ! -e "$binary" || common::die "Refusing to replace $STARSHIP_BIN."
    common::detail "Installed Starship for $TARGET_USER: $STARSHIP_BIN"
}

starship::prepare_config_target() {
    local directory

    CONFIG_PATH="${STARSHIP_CONFIG:-$TARGET_HOME/.config/starship.toml}"
    CONFIG_MODE="$(common::config_mode "$CONFIG_PATH")"

    if common::target_path_exists "$CONFIG_PATH" && ! common::exec_as_target grep -Fqx -- "$CONFIG_MARKER" "$CONFIG_PATH"; then
        common::die "Refusing to replace unmanaged Starship config: $CONFIG_PATH"
    fi

    directory="$(dirname -- "$CONFIG_PATH")"
    common::exec_as_target mkdir -p -- "$directory"
    TEMP_CONFIG="$(common::exec_as_target mktemp "$directory/.starship-config.XXXXXXXX")"
}

starship::generate_config() {
    local preset

    common::step "Generating the Catppuccin Frappé preset with rounded separators..."

    preset="$(common::exec_as_target "$STARSHIP_BIN" preset catppuccin-powerline)" ||
        common::die 'This Starship binary does not support the Catppuccin Powerline preset. Upgrade Starship, then rerun.'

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
        common::die "Could not generate the Catppuccin Frappé config."
    fi

    common::exec_as_target chmod "$CONFIG_MODE" -- "$TEMP_CONFIG"
}

starship::configure_zsh() {
    local init_line directory
    local init_pattern='^eval "\$\((starship|/(\\.|[^[:space:]"\\])*starship|"/[^"\\]*starship") init zsh\)"$'

    printf -v init_line 'eval "$(%q init zsh)"' "$STARSHIP_BIN"
    directory="$(common::zsh_config_dir)"

    common::update_shell_config "$directory/.zshrc" \
        '# >>> Starship prompt (managed by install_starship.sh) >>>' \
        '# <<< Starship prompt (managed by install_starship.sh) <<<' "$init_line" "$init_pattern"
}

main() {
    common::parse_no_options './install_starship.sh [options]' 'Set up Starship with the Catppuccin Frappé prompt.' "$@"
    common::require_target_user

    trap starship::cleanup EXIT

    common::step 'Setting up Starship'
    common::detail "Target user: $TARGET_USER"

    common::require_linux
    starship::ensure_dependencies zsh
    starship::prepare_config_target
    starship::install_binary

    starship::generate_config
    starship::configure_zsh
    common::exec_as_target mv -fT -- "$TEMP_CONFIG" "$CONFIG_PATH"

    common::detail "Installed Catppuccin Frappé config: $CONFIG_PATH"
    common::detail 'Start Zsh with: exec zsh'
    common::summary 'Starship configured with Catppuccin Frappé and rounded separators'
}

main "$@"
