#!/usr/bin/env bash
set -euo pipefail

source "$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/../lib/setup.sh"
source "$LIB_DIR/download.sh"
source "$LIB_DIR/state.sh"
source "$LIB_DIR/profiles.sh"

PROFILE_TOOL=starship
MODE=menu
FLAVOR=''
FLAVORS=(frappe latte macchiato mocha keep)
VERSION=1.28.1

profile::block() {
    local binary="$1"

    printf -v binary '%q' "$binary"
    BLOCK="eval \"\$($binary init zsh)\""
}

profile::is_personal() {
    grep -Eq '^[^#]*(eval|source|\. <\().*starship.*init.*zsh' <<< "$CONTENT"
}

starship::usage() {
    cli::usage './scripts/install_starship.sh [options]' 'Set up the Starship prompt in Zsh.' \
        '--flavor NAME' 'frappe (default), latte, macchiato or mocha' \
        '--keep-config' 'keep your current Starship config' \
        '--remove' 'remove what this script set up' \
        '--yes' 'do not ask' \
        '--status' 'check the current setup'
}

starship::find_binary() {
    local candidate

    for candidate in "$(type -P starship || true)" "$LOCAL_BINARY" /usr/local/bin/starship /usr/bin/starship; do
        if [[ -x "$candidate" ]]; then
            printf '%s\n' "$candidate"

            return
        fi
    done
}

starship::scan() {
    LOCAL_BINARY="$HOME/.local/bin/starship"
    CONFIG="${STARSHIP_CONFIG:-$HOME/.config/starship.toml}"
    CONFIG_RECORD="starship-$(printf '%s' "$CONFIG" | state::hash)"
    BINARY="$(starship::find_binary)"

    profile::add "$ZSHRC" "${BINARY:-$LOCAL_BINARY}"
    profile::scan

    OWNS_CONFIG=false
    OWNS_BINARY=false

    if state::created "$CONFIG_RECORD" "$CONFIG"; then
        OWNS_CONFIG=true
        CAN_REMOVE=true
    fi

    if state::created starship-binary "$LOCAL_BINARY"; then
        OWNS_BINARY=true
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

        keep) printf 'Current config' ;;
        *) printf '%s' "${1^}" ;;
    esac
}

starship::status() {
    local flavor=''

    if [[ -f "$CONFIG" ]]; then
        flavor="$(sed -nE "s/^palette *= *['\"]catppuccin_([a-z]+)['\"].*/\1/p" "$CONFIG" | head -n 1)"
    fi

    if [[ -z "$BINARY" ]] && profile::enabled; then
        printf 'Binary missing\n'
    elif [[ -z "$BINARY" ]]; then
        printf 'Not installed\n'
    elif ! profile::enabled; then
        printf 'Installed, not in .zshrc\n'
    elif [[ -n "$flavor" ]]; then
        printf '%s\n' "$(starship::flavor_label "$flavor")"
    else
        printf 'Installed\n'
    fi

    if [[ -n "$BINARY" ]]; then
        cli::detail "$BINARY"
    fi

    profile::print
}

starship::page() {
    local step="$1" flavor
    local -a fields=() labels=()

    if (( step == 0 )); then
        # There is nothing to keep on a fresh machine.
        if [[ ! -f "$CONFIG" ]]; then
            FLAVORS=(frappe latte macchiato mocha)
        fi

        for flavor in "${FLAVORS[@]}"; do
            labels+=("$(starship::flavor_label "$flavor")")
        done

        menu::page select 'Catppuccin flavor' "$MENU_INDEX" "${labels[@]}"
        FLAVOR="${FLAVORS[MENU_INDEX]}"

        return
    fi

    fields+=(Flavor "$(starship::flavor_label "$FLAVOR")")

    if [[ -z "$BINARY" ]]; then
        fields+=(Install "$LOCAL_BINARY")
    fi

    fields+=(Edit "$ZSHRC")

    if [[ "$FLAVOR" != keep ]]; then
        fields+=('' "$CONFIG")

        if [[ -f "$CONFIG" && "$OWNS_CONFIG" == false ]]; then
            fields+=(Backup "$CONFIG.dotfiles-backup")
        fi
    fi

    menu::confirm 'Starship prompt' "${fields[@]}"
}

starship::remove_page() {
    local -a FIELDS=()

    profile::add_fields Edit managed

    if [[ "$OWNS_CONFIG" == true && -f "$CONFIG.dotfiles-backup" ]]; then
        FIELDS+=(Restore "$CONFIG")
    elif [[ "$OWNS_CONFIG" == true ]]; then
        FIELDS+=(Delete "$CONFIG")
    fi

    if [[ "$OWNS_BINARY" == true ]]; then
        FIELDS+=(Delete "$LOCAL_BINARY")
    fi

    menu::confirm 'Remove Starship' "${FIELDS[@]}"
}

# Print the release target and its checksum.
starship::release() {
    case "$(uname -m)" in
        x86_64) echo x86_64-unknown-linux-musl e37c84a07c3ed34da273934c2474380ddac1f1c67a6593051e8a938b04e3e168 ;;
        aarch64) echo aarch64-unknown-linux-musl d75976c3c9dc52da148657e7615ac04f7aa93ae0c87e5c67cd938e252812bdb4 ;;
        i?86) echo i686-unknown-linux-musl 6d219f2e561c58a455b8e95a11a05111bb09e582347f8e2e017cb28493450a12 ;;
        armv7l) echo arm-unknown-linux-musleabihf 560a789306e9c4bd8846755c0e4f6a01b0aecfcf55026b1ccd17da1bdc30d5b1 ;;
        riscv64) echo riscv64gc-unknown-linux-musl bb6a98e15c68b4420d3b491a366e26e40d225ae027d6b98c563a745172ad4053 ;;
    esac
}

starship::install_binary() {
    local target='' checksum='' archive="$TEMP_DIR/starship.tar.gz"

    read -r target checksum < <(starship::release) || true
    [[ -n "$target" ]] || cli::die "No Starship build for $(uname -m)."

    common::download Starship \
        "https://github.com/starship/starship/releases/download/v$VERSION/starship-$target.tar.gz" "$archive" ||
        cli::die 'Starship download failed.'

    [[ "$(state::hash < "$archive")" == "$checksum" ]] || cli::die 'Starship checksum mismatch.'

    tar -xzf "$archive" -C "$TEMP_DIR" starship
    install -D -m 0755 -- "$TEMP_DIR/starship" "$LOCAL_BINARY"
    state::remember starship-binary "$LOCAL_BINARY"

    BINARY="$LOCAL_BINARY"
}

# Start from Starship's own preset, then switch the flavor, round the ends and add the hostname.
starship::generate_config() {
    "$BINARY" preset catppuccin-powerline > "$TEMP_DIR/preset" ||
        cli::die 'This Starship has no Catppuccin preset. Update it first.'

    awk -v palette="catppuccin_$FLAVOR" '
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
    ' "$TEMP_DIR/preset" > "$TEMP_DIR/config" || cli::die 'The Catppuccin preset changed, so this script needs an update.'
}

starship::install_config() {
    starship::generate_config

    if [[ -f "$CONFIG" && "$OWNS_CONFIG" == false ]]; then
        cp -p -- "$CONFIG" "$CONFIG.dotfiles-backup"
    fi

    mkdir -p -- "$(dirname -- "$CONFIG")"
    cat -- "$TEMP_DIR/config" > "$CONFIG"
    state::remember "$CONFIG_RECORD" "$CONFIG"

    cli::success "$CONFIG"
}

starship::install() {
    packages::require zsh curl tar gzip

    TEMP_DIR="$(mktemp -d)"
    trap 'rm -rf -- "$TEMP_DIR"' EXIT

    if [[ -z "$BINARY" ]]; then
        starship::install_binary
    fi

    if [[ "$FLAVOR" != keep ]]; then
        starship::install_config
    fi

    profile::install 0 "$BINARY"
    profile::finish
}

starship::remove() {
    profile::remove

    if [[ "$OWNS_CONFIG" == true ]]; then
        rm -f -- "$CONFIG"
        state::forget "$CONFIG_RECORD"

        if [[ -f "$CONFIG.dotfiles-backup" ]]; then
            mv -- "$CONFIG.dotfiles-backup" "$CONFIG"
            cli::success "restored $CONFIG"
        else
            cli::success "deleted $CONFIG"
        fi
    fi

    if [[ "$OWNS_BINARY" == true ]]; then
        rm -f -- "$LOCAL_BINARY"
        state::forget starship-binary
        cli::success "deleted $LOCAL_BINARY"
    fi
}

main() {
    if [[ "${1:-}" == --help || "${1:-}" == -h ]]; then
        starship::usage

        return
    fi

    common::user_setup "$@"
    starship::scan

    if (( $# )); then
        MODE=review
    fi

    while (( $# )); do
        case "$1" in
            --status)
                starship::status

                return
            ;;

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

    if [[ "$OPERATION" == remove && "$CAN_REMOVE" == false ]]; then
        printf 'Nothing to remove.\n'

        return
    fi

    menu::wizard "$MODE" 'Starship prompt' \
        'Change flavor' starship::page 1 \
        Remove starship::remove_page 0

    cli::start Starship

    if [[ "$OPERATION" == remove ]]; then
        starship::remove
    else
        starship::install
    fi
}

main "$@"
