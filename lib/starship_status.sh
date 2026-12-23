#!/usr/bin/env bash

# Receipts hold paths and fingerprints, never a copy of the user's shell profile.
starship::paths() {
    CONFIG_PATH="${STARSHIP_CONFIG:-$HOME/.config/starship.toml}"
    ZSHRC="${ZDOTDIR:-$HOME}/.zshrc"
    LOCAL_BIN="$HOME/.local/bin/starship"
    STATE_DIR="$HOME/Library/Application Support/dotfiles/starship"
    SHELL_RECORD="$STATE_DIR/zsh-$(printf '%s' "$ZSHRC" | remove::digest)"
    CONFIG_RECORD="$STATE_DIR/config-$(printf '%s' "$CONFIG_PATH" | remove::digest)"
    BIN_RECORD="$STATE_DIR/binary"
}

starship::check_state() {
    local record
    common::check_state "$STATE_DIR"
    for record in "$SHELL_RECORD" "$CONFIG_RECORD" "$BIN_RECORD"; do
        [[ ! -e "$record" && ! -L "$record" ]] || remove::regular "$record" || cli::die "Unsafe setup record: $record"
    done
}

starship::config_state() {
    CONFIG_STATE=absent
    CONFIG_FINGERPRINT=''
    if [[ ! -e "$CONFIG_PATH" && ! -L "$CONFIG_PATH" ]]; then return; fi

    CONFIG_STATE=personal
    [[ -f "$CONFIG_RECORD" ]] && remove::regular "$CONFIG_PATH" || return 0
    CONFIG_FINGERPRINT="$(remove::fingerprint "$CONFIG_PATH")"
    CONFIG_STATE=modified
    if printf '%s\n' "$CONFIG_FINGERPRINT" | cmp -s - "$CONFIG_RECORD"; then
        CONFIG_STATE=managed
    fi
}

starship::scan() {
    local record fingerprint
    CAN_REMOVE=false
    STARSHIP_BIN="$(starship::find_binary || true)"
    LOADER_BIN="${STARSHIP_BIN:-$LOCAL_BIN}"
    SHELL_KIND=''
    SHELL_STATE=absent
    BINARY_FINGERPRINT=''
    starship::check_state
    starship::config_state

    if [[ -f "$SHELL_RECORD" ]]; then
        {
            IFS= read -r SHELL_KIND && IFS= read -r LOADER_BIN
        } < "$SHELL_RECORD" || cli::die 'Invalid Starship profile record.'
        [[ "$LOADER_BIN" == /*/starship && "$SHELL_KIND" =~ ^(created|empty|appended|joined)$ ]] ||
            cli::die 'Invalid Starship profile record.'
    fi

    SHELL_FINGERPRINT=''
    if remove::regular "$ZSHRC"; then
        SHELL_FINGERPRINT="$(remove::fingerprint "$ZSHRC")"
        SHELL_STATE="$(/bin/zsh -f "$LIB_DIR/starship_init.zsh" "$LOADER_BIN" inspect < "$ZSHRC")"
        if [[ "$SHELL_STATE" == matched ]]; then
            SHELL_STATE=external
            if [[ -n "$SHELL_KIND" ]] &&
               printf '%s\n' "$SHELL_KIND" "$LOADER_BIN" "${SHELL_FINGERPRINT% *}" | cmp -s - "$SHELL_RECORD"; then
                SHELL_STATE=managed
                if [[ -f "$LOADER_BIN" && -x "$LOADER_BIN" ]]; then STARSHIP_BIN="$LOADER_BIN"; fi
            fi
        fi
    elif [[ -L "$ZSHRC" || -e "$ZSHRC" ]]; then
        SHELL_STATE=protected
    fi

    if [[ -f "$BIN_RECORD" && ! -L "$HOME/.local" && ! -L "$HOME/.local/bin" &&
          ( "$SHELL_STATE" == managed || "$SHELL_STATE" == absent ) ]] && remove::regular "$LOCAL_BIN"; then
        fingerprint="$(remove::fingerprint "$LOCAL_BIN")"
        if printf '%s\n' "$fingerprint" | cmp -s - "$BIN_RECORD"; then BINARY_FINGERPRINT="$fingerprint"; fi
        for record in "$STATE_DIR"/zsh-*; do
            if [[ -e "$record" && "$record" != "$SHELL_RECORD" ]]; then BINARY_FINGERPRINT=''; fi
        done
    fi

    if [[ "$CONFIG_STATE" == managed || "$SHELL_STATE" == managed || -n "$BINARY_FINGERPRINT" ]]; then
        CAN_REMOVE=true
    fi
    case "$SHELL_STATE" in
        managed|external)
            STARSHIP_STATUS='Zsh enabled'
            if [[ "$SHELL_STATE" == external ]]; then STARSHIP_STATUS='Existing Zsh loader'; fi
            if [[ -z "$STARSHIP_BIN" || ( "$SHELL_STATE" == managed && "$LOADER_BIN" != "$STARSHIP_BIN" ) ]]; then
                STARSHIP_STATUS='Zsh loader, binary missing'
            fi
        ;;
        protected) STARSHIP_STATUS='Protected Zsh profile' ;;
        absent)
            STARSHIP_STATUS='Not installed'
            if [[ -n "$STARSHIP_BIN" ]]; then STARSHIP_STATUS='Binary only'; fi
            if [[ "$CONFIG_STATE" == managed ]]; then STARSHIP_STATUS='Preset only'; fi
        ;;
    esac
    if [[ "$CONFIG_STATE" == modified ]]; then STARSHIP_STATUS+=', edited preset'; fi
}

starship::status() {
    printf '%s\n' "$STARSHIP_STATUS"
    printf '  Binary:  %s\n' "${STARSHIP_BIN:-not found}"
    printf '  Zsh:     %s (%s)\n' "$ZSHRC" "$SHELL_STATE"
    printf '  Preset:  %s (%s)\n' "$CONFIG_PATH" "$CONFIG_STATE"
}
