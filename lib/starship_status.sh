#!/usr/bin/env bash

source "$LIB_DIR/profiles.sh"

PROFILE_TOOL=starship
LOCAL_BIN="$HOME/.local/bin/starship"
CONFIG_PATH="${STARSHIP_CONFIG:-$HOME/.config/starship.toml}"
BIN_RECORD="$STATE_DIR/starship-binary"
CONFIG_RECORD="$STATE_DIR/starship-$(printf '%s' "$CONFIG_PATH" | state::hash)"

profile::settings() {
    local quoted
    [[ "$1" == /*/starship && "$1" != *[[:cntrl:]]* ]] || cli::die 'Invalid Starship executable path.'
    printf -v quoted '%q' "$1"
    BLOCK="eval \"\$($quoted init zsh)\""

    # Starship 1.28 drops one level of quoting when Zsh expands the prompt.
    if [[ "$quoted" != "$1" ]]; then
        BLOCK='() {
    local bin=${1:A}
    eval "$("$bin" init zsh)"
    PROMPT=${PROMPT//"$bin"/${(q)bin}}
    RPROMPT=${RPROMPT//"$bin"/${(q)bin}}
} '"$quoted"
    fi
}

profile::external() {
    grep -Eq '^[^#]*(eval|source|\. <\().*(starship|"\$bin").*init.*zsh' <<< "$ORIGINAL"
}

starship::find_binary() {
    local candidate found
    found="$(type -P starship || true)"
    for candidate in "$found" "$LOCAL_BIN" /usr/local/bin/starship /usr/bin/starship; do
        if [[ "$candidate" == /*/starship && -f "$candidate" && -x "$candidate" ]]; then
            printf '%s\n' "$candidate"
            return
        fi
    done
}

starship::shared() {
    local other
    for other in "$STATE_DIR"/profile-*; do
        [[ "$other" != "$RECORD" && ( -e "$other" || -L "$other" ) ]] || continue
        if [[ -L "$other" || ! -f "$other" || ! -O "$other" || ! -r "$other" ]] ||
           grep -q '^starship ' "$other"; then return 0; fi
    done
    return 1
}

starship::scan() {
    STARSHIP_BIN="$(starship::find_binary)"
    PROFILES=()
    OPTIONS=()
    profile::add "$ZSHRC" "${STARSHIP_BIN:-$LOCAL_BIN}"
    profile::scan
    SHELL_STATE="$PROFILE_STATE"
    LOADER_BIN="$SAVED_OPTION"
    if [[ "$SHELL_STATE" == managed ]]; then
        if [[ -f "$LOADER_BIN" && -x "$LOADER_BIN" ]]; then STARSHIP_BIN="$LOADER_BIN"; fi
        ORIGINAL="$BEFORE$AFTER"
        if profile::external; then SHELL_STATE=edited; CAN_REMOVE=false; fi
    fi

    CONFIG_KEY="$(state::record "$CONFIG_RECORD")"
    CONFIG_FINGERPRINT="$(state::live "$CONFIG_PATH")"
    CONFIG_STATE=absent
    if [[ "$CONFIG_FINGERPRINT" != absent ]]; then
        CONFIG_STATE=personal
        if [[ "$CONFIG_KEY" != absent ]]; then
            CONFIG_STATE=edited
            if [[ "$CONFIG_FINGERPRINT" != protected ]] &&
               printf '%s\n' "$CONFIG_FINGERPRINT" | cmp -s - "$CONFIG_RECORD"; then
                CONFIG_STATE=managed
            fi
        fi
    fi

    BIN_KEY="$(state::record "$BIN_RECORD")"
    BINARY_FINGERPRINT="$(state::live "$LOCAL_BIN")"
    REMOVE_BIN=false
    SHARED=false
    if starship::shared; then SHARED=true; fi
    if [[ "$SHARED" == false && ( "$SHELL_STATE" == managed || "$SHELL_STATE" == absent ) &&
          "$BIN_KEY" != absent && "$BINARY_FINGERPRINT" != protected && "$BINARY_FINGERPRINT" != absent ]] &&
       printf '%s\n' "$BINARY_FINGERPRINT" | cmp -s - "$BIN_RECORD"; then
        REMOVE_BIN=true
    fi
    if [[ "$REMOVE_BIN" == true || ( "$CONFIG_STATE" == managed && "$SHARED" == false ) ]]; then CAN_REMOVE=true; fi

    STARSHIP_PLAN="$(printf '%s\n' "$PROFILE_PLAN" "$STARSHIP_BIN" "$SHELL_STATE" "$SHARED" \
        "$CONFIG_KEY" "$CONFIG_FINGERPRINT" "$CONFIG_STATE" "$BIN_KEY" "$BINARY_FINGERPRINT" "$REMOVE_BIN" | state::hash)"
}

starship::status() {
    local status='Not installed'
    case "$SHELL_STATE" in
        managed|external)
            status='Zsh enabled'
            if [[ "$SHELL_STATE" == external ]]; then status='Existing Zsh loader'; fi
            if [[ -z "$STARSHIP_BIN" || ( "$SHELL_STATE" == managed && "$STARSHIP_BIN" != "$LOADER_BIN" ) ]]; then
                status='Zsh loader, binary missing'
            fi
        ;;
        protected|edited) status='Check Zsh loader' ;;
        absent)
            if [[ -n "$STARSHIP_BIN" ]]; then status='Binary only'; fi
            if [[ "$CONFIG_STATE" != absent ]]; then status='Preset only'; fi
        ;;
    esac
    if [[ "$CONFIG_STATE" == edited ]]; then status+=', edited preset'; fi
    printf '%s\n  Binary: %s\n  Zsh: %s (%s)\n  Preset: %s (%s)\n' \
        "$status" "${STARSHIP_BIN:-not found}" "$ZSHRC" "$SHELL_STATE" "$CONFIG_PATH" "$CONFIG_STATE"
}
