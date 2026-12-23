#!/usr/bin/env bash
set -euo pipefail

source "$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/../lib/setup.sh"
source "$LIB_DIR/download.sh"
source "$LIB_DIR/starship_status.sh"

FLAVORS=(frappe latte macchiato mocha keep)
PRESETS=(Frappe Latte Macchiato Mocha 'Keep my Starship config')
cli::utf8 && PRESETS[0]='Frappé'

FLAVOR=''
STARSHIP_BIN=''

starship::lock() {
    local reviewed="$STARSHIP_PLAN"
    change::begin
    starship::scan
    [[ "$reviewed" == "$STARSHIP_PLAN" ]] || cli::die 'Starship settings changed after review.'
}

starship::page() {
    local i preset='Keep current settings'
    local -a fields=()

    if (( $1 == 0 )); then
        menu::page select 'Starship prompt' "$MENU_INDEX" "${PRESETS[@]}"
        FLAVOR="${FLAVORS[MENU_INDEX]}"
        return
    fi

    if [[ "$FLAVOR" != keep ]]; then
        for i in "${!FLAVORS[@]}"; do
            [[ "${FLAVORS[i]}" != "$FLAVOR" ]] || preset="Catppuccin ${PRESETS[i]}"
        done
        fields+=(Config "$CONFIG_PATH")
    fi
    if [[ "$SHELL_STATE" == external ]]; then
        fields+=('Keep loader' "$ZSHRC")
    elif [[ "$SHELL_STATE" == managed && "$LOADER_BIN" != "${STARSHIP_BIN:-$LOCAL_BIN}" ]]; then
        fields+=('Fix loader' "$ZSHRC")
    else
        fields+=(Zsh "$ZSHRC")
    fi
    if [[ -n "$STARSHIP_BIN" ]]; then
        fields+=(Use "$STARSHIP_BIN")
    else
        fields+=(Install "$LOCAL_BIN")
    fi
    menu::review 'Starship prompt' Preset "$preset" "${fields[@]}"
}

starship::remove_page() {
    local -a fields=()
    if [[ "$SHELL_STATE" == managed ]]; then
        fields+=('Undo loader' "$ZSHRC")
    elif [[ "$SHELL_STATE" != absent ]]; then
        fields+=('Keep loader' "$ZSHRC")
    fi
    if [[ "$CONFIG_STATE" == managed && "$SHARED" == false ]]; then
        fields+=(Remove "$CONFIG_PATH")
    elif [[ "$CONFIG_STATE" != absent ]]; then
        fields+=('Keep config' "$CONFIG_PATH ($CONFIG_STATE)")
    fi
    if [[ "$REMOVE_BIN" == true ]]; then fields+=(Remove "$LOCAL_BIN"); fi
    if [[ -n "$STARSHIP_BIN" && ( "$REMOVE_BIN" == false || "$STARSHIP_BIN" != "$LOCAL_BIN" ) ]]; then
        fields+=('Keep binary' "$STARSHIP_BIN")
    fi
    menu::review 'Remove Starship setup' "${fields[@]}" Backups "$STATE_DIR"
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

starship::install_binary() {
    local arch triplet hash archive fingerprint
    local release='https://github.com/starship/starship/releases/download/v1.28.1'
    arch="$(uname -m)"
    case "$arch" in
        x86_64)
            triplet=x86_64-unknown-linux-musl
            hash=e37c84a07c3ed34da273934c2474380ddac1f1c67a6593051e8a938b04e3e168
        ;;
        aarch64)
            triplet=aarch64-unknown-linux-musl
            hash=d75976c3c9dc52da148657e7615ac04f7aa93ae0c87e5c67cd938e252812bdb4
        ;;
        i?86)
            triplet=i686-unknown-linux-musl
            hash=6d219f2e561c58a455b8e95a11a05111bb09e582347f8e2e017cb28493450a12
        ;;
        armv7l)
            triplet=arm-unknown-linux-musleabihf
            hash=560a789306e9c4bd8846755c0e4f6a01b0aecfcf55026b1ccd17da1bdc30d5b1
        ;;
        riscv64)
            triplet=riscv64gc-unknown-linux-musl
            hash=bb6a98e15c68b4420d3b491a366e26e40d225ae027d6b98c563a745172ad4053
        ;;
        *) cli::die 'Install Starship with your package manager for this architecture.' ;;
    esac

    [[ "$BINARY_FINGERPRINT" == absent ]] || cli::die "Refusing to replace $LOCAL_BIN."
    STARSHIP_BIN="$LOCAL_BIN"
    starship::ensure_dependencies curl tar gzip
    change::stage "$LOCAL_BIN"
    archive="$STAGE/starship.tar.gz"
    cli::step 'Fetching Starship'
    common::curl_https "$release/starship-$triplet.tar.gz" > "$archive"
    [[ "$(state::hash < "$archive")" == "$hash" ]] || cli::die 'Starship checksum mismatch.'
    tar -xzOf "$archive" -- starship > "$STAGE/new"
    [[ -s "$STAGE/new" ]] || cli::die 'Missing Starship executable.'
    chmod 0755 "$STAGE/new"
    fingerprint="$(state::fingerprint "$STAGE/new")"
    change::publish "$LOCAL_BIN" absent
    change::record "$BIN_RECORD" "$BIN_KEY" "$fingerprint"
}

starship::generate() {
    "$STARSHIP_BIN" preset catppuccin-powerline > "$1/preset" ||
        cli::die 'Upgrade Starship for the Catppuccin Powerline preset.'

    awk -v palette="catppuccin_$FLAVOR" '
        /^palette[[:space:]]*=/ {
            $0 = "palette = \047" palette "\047"
            declarations++
        }

        $0 == "[palettes." palette "]" { found = 1 }
        $0 == "[hostname]" { exit 1 }

        {
            usernames += sub(/\$username/, "$username$hostname")
            rounded += gsub(/\[\]/, "[]")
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
    ' "$1/preset" > "$1/new" || cli::die 'Invalid Catppuccin preset. No settings changed.'
}

starship::configure() {
    local fingerprint
    starship::lock
    [[ "$SHELL_STATE" != protected && "$SHELL_STATE" != edited ]] || cli::die "Check your Zsh profile: $ZSHRC"
    if [[ "$FLAVOR" != keep ]]; then
        [[ "$CONFIG_STATE" == absent || "$CONFIG_STATE" == managed ]] ||
            cli::die "Personal or edited Starship config: $CONFIG_PATH. Use --keep-config."
        [[ "$CONFIG_PATH" != "$ZSHRC" && "$CONFIG_PATH" != "$LOCAL_BIN" && "$CONFIG_PATH" != "$STATE_DIR/"* ]] ||
            cli::die 'STARSHIP_CONFIG must be a separate file.'
    fi
    starship::ensure_dependencies zsh
    if [[ -z "$STARSHIP_BIN" ]]; then starship::install_binary; fi

    if [[ "$FLAVOR" != keep ]]; then
        change::stage "$CONFIG_PATH"
        starship::generate "$STAGE"
        if [[ "$CONFIG_STATE" == absent ]] || ! cmp -s -- "$CONFIG_PATH" "$STAGE/new"; then
            if [[ "$CONFIG_STATE" == managed ]]; then chmod --reference="$CONFIG_PATH" "$STAGE/new"; fi
            fingerprint="$(state::fingerprint "$STAGE/new")"
            change::publish "$CONFIG_PATH" "$CONFIG_FINGERPRINT"
            change::record "$CONFIG_RECORD" "$CONFIG_KEY" "$fingerprint"
        fi
    fi
    profile::apply 0 "$STARSHIP_BIN"
    change::commit
    cli::summary 'Starship enabled in Zsh'
}

starship::remove() {
    starship::lock
    if [[ "$SHELL_STATE" == managed ]]; then profile::apply 0; fi
    if [[ "$CONFIG_STATE" == managed && "$SHARED" == false ]]; then
        change::stage "$CONFIG_PATH"
        change::publish "$CONFIG_PATH" "$CONFIG_FINGERPRINT"
        change::record "$CONFIG_RECORD" "$CONFIG_KEY" ''
    fi
    if [[ "$REMOVE_BIN" == true ]]; then
        change::stage "$LOCAL_BIN"
        change::publish "$LOCAL_BIN" "$BINARY_FINGERPRINT"
        change::record "$BIN_RECORD" "$BIN_KEY" ''
    fi
    change::commit
    cli::summary 'Removed Starship setup'
}

main() {
    local mode=menu
    if [[ "${1:-}" != --help && "${1:-}" != -h ]]; then common::user_setup "$@"; fi
    if [[ $# == 1 && "$1" == --status ]]; then
        starship::scan
        starship::status
        return
    fi

    while (( $# )); do
        case "$1" in
            -h|--help)
                cli::usage './scripts/install_starship.sh [options]' 'Set up Starship in Zsh.' \
                    '    --flavor NAME' 'frappe (default), latte, macchiato or mocha' \
                    '    --keep-config' 'leave Starship settings alone' \
                    '    --status' 'show binary, Zsh and preset status' \
                    '    --remove' 'undo the shell setup and back up managed files' \
                    '    --yes' 'apply without confirmation'
                cli::detail 'Respects STARSHIP_CONFIG and exported ZDOTDIR.'
                return
            ;;
            --yes) mode=yes ;;
            --remove)
                OPERATION=remove
                [[ "$mode" == yes ]] || mode=review
            ;;
            --flavor|--keep-config)
                [[ -z "$FLAVOR" ]] || cli::die 'Choose one --flavor or --keep-config.'
                if [[ "$1" == --keep-config ]]; then
                    FLAVOR=keep
                else
                    case "${2:-}" in
                        frappe|latte|macchiato|mocha) FLAVOR="$2" ;;
                        *) cli::die 'Use --flavor frappe, latte, macchiato or mocha.' ;;
                    esac
                    shift
                fi
                [[ "$mode" == yes ]] || mode=review
            ;;
            *) cli::die "Unknown option: $1" ;;
        esac
        shift
    done

    [[ "$OPERATION" != remove || -z "$FLAVOR" ]] || cli::die 'Do not combine --remove with a preset or --keep-config.'
    FLAVOR="${FLAVOR:-frappe}"
    starship::scan
    if [[ "$OPERATION" == remove && "$CAN_REMOVE" == false ]]; then
        cli::summary 'No managed Starship setup to remove'
        return
    fi
    menu::wizard "$mode" 'Starship prompt' \
        'Configure Starship' starship::page 1 \
        'Remove Starship setup' starship::remove_page 0
    if [[ "$OPERATION" == remove ]]; then starship::remove; else starship::configure; fi
}

main "$@"
