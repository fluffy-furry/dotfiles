#!/usr/bin/env bash
set -euo pipefail

source "$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/../lib/setup.sh"
source "$LIB_DIR/download.sh"
source "$LIB_DIR/state.sh"
source "$LIB_DIR/zshrc.sh"

VERSION=1.28.1
FLAVOR=''
FLAVORS=(frappe latte macchiato mocha keep)

starship::usage() {
    cli::usage './scripts/install_starship.sh [options]' 'Set up Starship in Zsh.' \
        '--flavor NAME' 'frappe (default), latte, macchiato or mocha' \
        '--keep-config' 'keep your current Starship config' \
        '--remove' 'remove what this script set up' \
        '--yes' 'do not ask' \
        '--status' 'check the current setup'
}

starship::find_binary() {
    local candidate

    for candidate in "$(type -P starship || true)" "$LOCAL_BINARY" /opt/homebrew/bin/starship /usr/local/bin/starship; do
        if [[ -x "$candidate" ]]; then
            printf '%s\n' "$candidate"

            return
        fi
    done
}

starship::scan() {
    LOCAL_BINARY="$HOME/.local/bin/starship"
    CONFIG="${STARSHIP_CONFIG:-$HOME/.config/starship.toml}"
    CONFIG_RECORD="starship/config-$(printf '%s' "$CONFIG" | state::hash)"
    BINARY="$(starship::find_binary)"

    OWNS_CONFIG=false
    OWNS_BINARY=false

    zshrc::scan

    if state::created "$CONFIG_RECORD" "$CONFIG"; then
        OWNS_CONFIG=true
    fi

    if state::created starship/binary "$LOCAL_BINARY"; then
        OWNS_BINARY=true
    fi

    if [[ "$ZSHRC_STATE" == managed || "$OWNS_CONFIG" == true || "$OWNS_BINARY" == true ]]; then
        CAN_REMOVE=true
    fi
}

starship::flavor_label() {
    case "$1" in
        frappe)
            if cli::utf8; then
                printf 'Frappé'
            else
                printf 'Frappe'
            fi
        ;;

        latte) printf 'Latte' ;;
        macchiato) printf 'Macchiato' ;;
        mocha) printf 'Mocha' ;;
        keep) printf 'Current config' ;;
    esac
}

# The background and text color of each flavor.
starship::flavor_bytes() {
    case "$1" in
        frappe) printf '30 34 46 c6 d0 f5' ;;
        latte) printf 'ef f1 f5 4c 4f 69' ;;
        macchiato) printf '24 27 3a ca d3 f5' ;;
        mocha) printf '1e 1e 2e cd d6 f4' ;;
    esac
}

starship::status() {
    local flavor=''

    if [[ -f "$CONFIG" ]]; then
        flavor="$(sed -nE "s/^palette *= *['\"]catppuccin_([a-z]+)['\"].*/\1/p" "$CONFIG" | head -n 1)"
    fi

    if [[ -z "$BINARY" && "$ZSHRC_STATE" == absent ]]; then
        printf 'Not installed\n'

        return
    fi

    if [[ -z "$BINARY" ]]; then
        printf 'Program missing\n'
    elif [[ "$ZSHRC_STATE" == absent ]]; then
        printf 'Not in .zshrc\n'
    else
        printf 'Installed\n'
    fi

    if [[ -n "$flavor" ]]; then
        cli::detail flavor "$(starship::flavor_label "$flavor")"
    fi

    if [[ -n "$BINARY" ]]; then
        cli::detail program "$BINARY"
    fi

    if [[ "$ZSHRC_STATE" != absent ]]; then
        cli::detail zsh "$ZSHRC"
    fi
}

starship::page() {
    local step="$1" flavor
    local -a fields=() labels=() MENU_BYTES=()

    if (( step == 0 )); then
        # There is nothing to keep on a fresh machine.
        if [[ ! -f "$CONFIG" ]]; then
            FLAVORS=(frappe latte macchiato mocha)
        fi

        for flavor in "${FLAVORS[@]}"; do
            labels+=("$(starship::flavor_label "$flavor")")
            MENU_BYTES+=("$(starship::flavor_bytes "$flavor")")
        done

        menu::page select 'Catppuccin flavor' "$MENU_INDEX" "${labels[@]}"
        FLAVOR="${FLAVORS[MENU_INDEX]}"

        return
    fi

    fields+=(flavor "$(starship::flavor_label "$FLAVOR")")

    if [[ -z "$BINARY" ]]; then
        fields+=(install "$LOCAL_BINARY")
    fi

    fields+=(edit "$ZSHRC")

    if [[ "$FLAVOR" != keep ]]; then
        fields+=('' "$CONFIG")

        if [[ -f "$CONFIG" && "$OWNS_CONFIG" == false ]]; then
            fields+=(backup "$CONFIG.dotfiles-backup")
        fi
    fi

    menu::confirm Starship "${fields[@]}"
}

starship::remove_page() {
    local -a fields=()

    if [[ "$ZSHRC_STATE" == managed ]]; then
        fields+=(edit "$ZSHRC")
    fi

    if [[ "$OWNS_CONFIG" == true && -f "$CONFIG.dotfiles-backup" ]]; then
        fields+=(restore "$CONFIG")
    elif [[ "$OWNS_CONFIG" == true ]]; then
        fields+=(delete "$CONFIG")
    fi

    if [[ "$OWNS_BINARY" == true ]]; then
        fields+=(delete "$LOCAL_BINARY")
    fi

    menu::confirm 'Remove Starship' "${fields[@]}"
}

starship::install_binary() {
    local target checksum archive="$TEMP_DIR/starship.tar.gz"

    case "$(uname -m)" in
        arm64)
            target=aarch64
            checksum=96fa6d873e164a4a426bdf4189858c6b8ccf7d29375ca2f5b2e6f8082509c8e5
        ;;

        x86_64)
            target=x86_64
            checksum=d889ede64e6adfc030c3c096ba876f36ac2f9ccbf65e77a97541720ebb300f7e
        ;;

        *) cli::die "No Starship build for $(uname -m)." ;;
    esac

    download::verified Starship \
        "https://github.com/starship/starship/releases/download/v$VERSION/starship-$target-apple-darwin.tar.gz" \
        "$archive" "$checksum"

    tar -xzf "$archive" -C "$TEMP_DIR" starship || cli::die 'Could not unpack Starship.'

    mkdir -p -- "$(dirname -- "$LOCAL_BINARY")"
    chmod 755 "$TEMP_DIR/starship"
    mv -f -- "$TEMP_DIR/starship" "$LOCAL_BINARY"

    state::remember starship/binary "$LOCAL_BINARY"
    BINARY="$LOCAL_BINARY"
}

# Start from Starship's own preset, then switch the flavor, round the ends and add the hostname.
starship::generate_config() {
    "$BINARY" preset catppuccin-powerline > "$TEMP_DIR/preset" ||
        cli::die 'This Starship has no Catppuccin preset. Update it first.'

    LC_ALL=C awk -v palette="catppuccin_$FLAVOR" '
        /^palette[[:space:]]*=/ {
            $0 = "palette = \047" palette "\047"
            declarations++
        }

        $0 == "[palettes." palette "]" { found = 1 }
        $0 == "[hostname]" { exit 1 }

        {
            usernames += sub(/\$username/, "$username$hostname")

            # Swap the Powerline arrow U+E0B0 for the half circle U+E0B4.
            rounded += gsub(/\[\356\202\260\]/, "[\356\202\264]")

            print
        }

        END {
            if (declarations != 1 || usernames != 1 || !found || !rounded) exit 1

            print ""
            print "[hostname]"
            print "ssh_only = false"
            print "trim_at = \".\""
            print "style = \"bg:red fg:crust\""
            print "format = \"[@$hostname]($style)\""
        }
    ' "$TEMP_DIR/preset" > "$TEMP_DIR/config" ||
        cli::die 'The Catppuccin preset changed, so this script needs an update.'
}

starship::install_config() {
    starship::generate_config

    if [[ -f "$CONFIG" && "$OWNS_CONFIG" == false ]]; then
        cp -p -- "$CONFIG" "$CONFIG.dotfiles-backup"
    fi

    mkdir -p -- "$(dirname -- "$CONFIG")"
    cat -- "$TEMP_DIR/config" > "$CONFIG"

    state::remember "$CONFIG_RECORD" "$CONFIG"
    cli::step "$CONFIG" ok
}

starship::install() {
    zshrc::check_syntax

    TEMP_DIR="$(mktemp -d)"
    trap 'rm -rf -- "${TEMP_DIR:?}"' EXIT

    if [[ -z "$BINARY" ]]; then
        starship::install_binary
    fi

    if [[ "$FLAVOR" != keep ]]; then
        starship::install_config
    fi

    zshrc::install "$BINARY"
    cli::finish 'Open a new tab to see it.'
}

starship::remove() {
    zshrc::remove

    if [[ "$OWNS_CONFIG" == true ]]; then
        rm -f -- "$CONFIG"
        state::forget "$CONFIG_RECORD"

        if [[ -f "$CONFIG.dotfiles-backup" ]]; then
            mv -- "$CONFIG.dotfiles-backup" "$CONFIG"
            cli::step "$CONFIG" restored
        else
            cli::step "$CONFIG" deleted
        fi
    fi

    if [[ "$OWNS_BINARY" == true ]]; then
        rm -f -- "$LOCAL_BINARY"
        state::forget starship/binary
        cli::step "$LOCAL_BINARY" deleted
    fi

    cli::finish
}

starship::parse_args() {
    if (( $# )); then
        MODE=review
    fi

    while (( $# )); do
        case "$1" in
            --flavor)
                [[ "${2:-}" =~ ^(frappe|latte|macchiato|mocha)$ ]] ||
                    cli::die 'Use --flavor frappe, latte, macchiato or mocha.'

                FLAVOR="$2"
                shift
            ;;

            --keep-config) FLAVOR=keep ;;
            --remove) OPERATION=remove ;;
            --yes) MODE=yes ;;
            *) cli::die "Unknown option: $1" ;;
        esac

        shift
    done

    FLAVOR="${FLAVOR:-frappe}"
}

main() {
    if [[ "${1:-}" == --help || "${1:-}" == -h ]]; then
        starship::usage

        return
    fi

    common::require_mac
    starship::scan

    if [[ "${1:-}" == --status ]]; then
        starship::status

        return
    fi

    starship::parse_args "$@"

    if [[ "$OPERATION" == remove && "$CAN_REMOVE" == false ]]; then
        printf 'Nothing to remove.\n'

        return
    fi

    menu::wizard "$MODE" Starship \
        'Change flavor' starship::page 1 \
        Remove starship::remove_page 0

    if [[ "$OPERATION" == remove ]]; then
        cli::start 'Remove Starship'
        starship::remove
    else
        cli::start Starship
        starship::install
    fi
}

main "$@"
