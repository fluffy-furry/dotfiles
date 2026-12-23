#!/usr/bin/env bash
set -euo pipefail

source "$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/../lib/setup.sh"
source "$LIB_DIR/download.sh"
source "$LIB_DIR/starship.sh"
source "$LIB_DIR/starship_status.sh"
source "$LIB_DIR/starship_remove.sh"

FLAVORS=(frappe latte macchiato mocha keep)
PRESETS=(Frappe Latte Macchiato Mocha 'Keep my Starship config')
cli::utf8 && PRESETS[0]='Frappé'

FLAVOR=''
STARSHIP_BIN=''
STAGES=()

starship::review_key() {
    printf '%s\n' "$STARSHIP_BIN" "$LOADER_BIN" "$SHELL_STATE" "$SHELL_KIND" \
        "$CONFIG_STATE" "$CONFIG_FINGERPRINT" "$BINARY_FINGERPRINT" "$SHELL_FINGERPRINT"
}

starship::lock() {
    starship::check_state
    (umask 077; mkdir -p "$STATE_DIR")
    common::lock "$STATE_DIR/lock"
    starship::scan
    [[ "$(starship::review_key)" == "$APPROVED" ]] || cli::die 'Starship settings changed after review.'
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
    APPROVED="$(starship::review_key)"
    menu::review 'Starship prompt' Preset "$preset" "${fields[@]}"
}

starship::remove_page() {
    local -a fields=()
    if [[ "$SHELL_STATE" == managed ]]; then
        fields+=('Undo loader' "$ZSHRC")
    elif [[ "$SHELL_STATE" != absent ]]; then
        fields+=('Keep loader' "$ZSHRC")
    fi
    if [[ "$CONFIG_STATE" == managed ]]; then
        fields+=(Trash "$CONFIG_PATH")
    elif [[ "$CONFIG_STATE" != absent ]]; then
        fields+=('Keep config' "$CONFIG_PATH ($CONFIG_STATE)")
    fi
    if [[ -n "$BINARY_FINGERPRINT" ]]; then fields+=(Trash "$LOCAL_BIN"); fi
    if [[ -n "$STARSHIP_BIN" && ( -z "$BINARY_FINGERPRINT" || "$STARSHIP_BIN" != "$LOCAL_BIN" ) ]]; then
        fields+=('Keep binary' "$STARSHIP_BIN")
    fi
    APPROVED="$(starship::review_key)"
    menu::review 'Remove Starship setup' "${fields[@]}"
}

starship::cleanup() {
    local i
    for i in "${!STAGES[@]}"; do rm -rf "${STAGES[i]}"; done
    common::unlock
}

starship::stage() {
    local directory="$1"
    mkdir -p "$directory"
    STAGE="$(mktemp -d "$directory/.dotfiles-starship.XXXXXXXX")"
    STAGES+=("$STAGE")
}

starship::install_binary() {
    local arch hash archive binary
    local release='https://github.com/starship/starship/releases/download/v1.28.1'

    case "$(uname -m)" in
        arm64|aarch64)
            arch=aarch64
            hash=96fa6d873e164a4a426bdf4189858c6b8ccf7d29375ca2f5b2e6f8082509c8e5
        ;;
        x86_64)
            arch=x86_64
            hash=d889ede64e6adfc030c3c096ba876f36ac2f9ccbf65e77a97541720ebb300f7e
        ;;
        *) cli::die 'Install Starship for this architecture first.' ;;
    esac

    STARSHIP_BIN="$LOCAL_BIN"
    [[ ! -L "$HOME/.local" && ! -L "$HOME/.local/bin" ]] || cli::die 'Refusing a symlinked install directory.'
    [[ ! -e "$STARSHIP_BIN" && ! -L "$STARSHIP_BIN" ]] || cli::die "Refusing to replace $STARSHIP_BIN."

    starship::stage "${STARSHIP_BIN%/*}"
    mkdir "$STAGE/download" "$STAGE/bin"
    archive="$STAGE/download/starship.tar.gz"
    binary="$STAGE/bin/new"

    cli::step 'Fetching Starship'
    download::verified "$release/starship-$arch-apple-darwin.tar.gz" "$archive" "$hash"
    tar -xOf "$archive" starship > "$binary" || cli::die 'Could not extract Starship.'
    [[ -s "$binary" ]] || cli::die 'Missing Starship executable.'
    local fingerprint
    fingerprint="$(remove::fingerprint "$binary")"
    starship::publish "$STARSHIP_BIN" "$STAGE/bin" "$BIN_RECORD" "$fingerprint"
    cli::success 'Install Starship'
}

starship::prepare_file() {
    local file="$1" expected="$2"

    [[ "$file" == /* && "$file" != */ && ! -L "$file" ]] || cli::die "Expected an absolute, non-symlink path: $file"
    starship::stage "${file%/*}"
    if [[ -e "$file" ]]; then
        remove::regular "$file" && [[ -n "$expected" ]] || cli::die "Unexpected file: $file"
        cp -p "$file" "$STAGE/original"
        [[ "$(stat -f '%d:%i' "$file")" == "${expected% *}" &&
           "$(remove::digest < "$STAGE/original")" == "${expected#* }" ]] || cli::die "File changed: $file"
    elif [[ -n "$expected" ]]; then
        cli::die "File disappeared: $file"
    fi
}

starship::publish() {
    local file="$1" stage="$2" record="${3:-}" mode=0644
    local -a publish=(link)

    if [[ -f "$stage/original" ]]; then
        remove::regular "$file" && cmp -s "$file" "$stage/original" || cli::die "File changed during setup: $file"
        mode="$(stat -f '%Lp' "$file")"
        publish=(mv -f)
    elif [[ "$file" == "$LOCAL_BIN" ]]; then
        mode=0755
    fi
    chmod "$mode" "$stage/new"

    # A receipt names the staged inode. Until publication succeeds it cannot match the live file.
    if [[ -n "$record" ]]; then
        shift 3
        starship::check_state
        starship::stage "$STATE_DIR"
        if [[ -f "$record" ]]; then link "$record" "$STAGE/previous"; fi
        (umask 077; printf '%s\n' "$@" > "$STAGE/value")
        common::defer_signals
        common::atomic mv -f "$STAGE/value" "$record" || cli::die "Cannot write setup record: $record"
    else
        common::defer_signals
    fi

    if ! common::atomic "${publish[@]}" "$stage/new" "$file"; then
        if [[ -n "$record" ]]; then
            if [[ -f "$STAGE/previous" ]]; then
                common::atomic mv -f "$STAGE/previous" "$record"
            else
                common::atomic mv -n "$record" "$STAGE/value"
            fi
        fi
        cli::die "Cannot publish $file."
    fi
    if [[ "$OPERATION" == install ]]; then common::signals; fi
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
    local shell_stage config_stage kind='' source=/dev/null fingerprint shell_id

    trap starship::cleanup EXIT
    common::signals
    starship::lock

    starship::prepare_file "$ZSHRC" "$SHELL_FINGERPRINT"
    shell_stage="$STAGE"
    if [[ -f "$shell_stage/original" ]]; then source="$shell_stage/original"; fi

    if [[ "$FLAVOR" != keep ]]; then
        case "$CONFIG_STATE" in
            personal|modified) cli::die "Personal or edited Starship config: $CONFIG_PATH. Use --keep-config." ;;
        esac
        starship::prepare_file "$CONFIG_PATH" "$CONFIG_FINGERPRINT"
        config_stage="$STAGE"
        if [[ "$CONFIG_PATH" -ef "$ZSHRC" || ( "${CONFIG_PATH%/*}" -ef "${ZSHRC%/*}" &&
              "${CONFIG_PATH##*/}" == .[zZ][sS][hH][rR][cC] ) ]]; then
            cli::die 'STARSHIP_CONFIG cannot be .zshrc.'
        fi
    fi

    if [[ -z "$STARSHIP_BIN" ]]; then starship::install_binary; fi

    # Do not take ownership of an existing personal loader.
    if [[ "$SHELL_STATE" == absent ]]; then
        kind=created
        if [[ -f "$shell_stage/original" ]]; then
            if [[ ! -s "$source" ]]; then
                kind=empty
            elif [[ -n "$(tail -c 1 "$source")" ]]; then
                kind=joined
            else
                kind=appended
            fi
        fi
        /bin/zsh -f "$LIB_DIR/starship_init.zsh" "$STARSHIP_BIN" install < "$source" > "$shell_stage/new"
    elif [[ "$SHELL_STATE" == managed && "$LOADER_BIN" != "$STARSHIP_BIN" ]]; then
        kind="$SHELL_KIND"
        /bin/zsh -f "$LIB_DIR/starship_init.zsh" "$LOADER_BIN" replace "$STARSHIP_BIN" < "$source" > "$shell_stage/new"
    fi
    if [[ -n "$kind" ]]; then source="$shell_stage/new"; fi
    /bin/zsh -fn "$source" || cli::die 'Invalid .zshrc syntax. No settings changed.'

    if [[ "$FLAVOR" != keep ]]; then
        starship::generate "$config_stage"
        if [[ ! -f "$config_stage/original" ]] || ! cmp -s "$config_stage/original" "$config_stage/new"; then
            fingerprint="$(remove::fingerprint "$config_stage/new")"
            starship::publish "$CONFIG_PATH" "$config_stage" "$CONFIG_RECORD" "$fingerprint"
        fi
        cli::success "Configure ${CONFIG_PATH##*/}"
    fi
    if [[ -n "$kind" ]]; then
        shell_id="$(stat -f '%d:%i' "$shell_stage/new")"
        starship::publish "$ZSHRC" "$shell_stage" "$SHELL_RECORD" "$kind" "$STARSHIP_BIN" "$shell_id"
    fi
    cli::summary 'Starship enabled in Zsh'
}

main() {
    local mode=menu
    if [[ $# == 1 && "$1" == --status ]]; then
        common::require_mac
        starship::paths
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
                    '    --remove' 'undo the shell setup and trash managed files' \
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
    common::require_mac
    FLAVOR="${FLAVOR:-frappe}"
    starship::paths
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
