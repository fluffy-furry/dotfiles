#!/usr/bin/env bash

starship::trash_file() {
    local file="$1" expected="$2"
    remove::regular "$file" || cli::die "Cannot verify $file."
    remove::move "$file"
    [[ "$(remove::fingerprint "$REMOVE_DIR/${file##*/}")" == "$expected" ]] || cli::die "Changed during removal: $file"
}

starship::remove() {
    local shell_stage
    remove::begin
    trap 'remove::cleanup; starship::cleanup' EXIT
    starship::lock

    if [[ "$SHELL_STATE" == managed ]]; then
        starship::prepare_file "$ZSHRC" "$SHELL_FINGERPRINT"
        shell_stage="$STAGE"
        /bin/zsh -f "$LIB_DIR/starship_init.zsh" "$LOADER_BIN" remove "$SHELL_KIND" \
            < "$shell_stage/original" > "$shell_stage/new" || cli::die 'Zsh loader changed.'
        /bin/zsh -fn "$shell_stage/new" || cli::die 'Removal would break .zshrc.'
    fi
    if [[ "$CONFIG_STATE" == managed ]]; then
        starship::trash_file "$CONFIG_PATH" "$CONFIG_FINGERPRINT"
        remove::move "$CONFIG_RECORD"
    fi
    if [[ -n "$BINARY_FINGERPRINT" ]]; then
        starship::trash_file "$LOCAL_BIN" "$BINARY_FINGERPRINT"
        remove::move "$BIN_RECORD"
    fi
    if [[ "$SHELL_STATE" == managed ]]; then
        remove::move "$SHELL_RECORD"
        if [[ "$SHELL_KIND" == created && ! -s "$shell_stage/new" ]]; then
            starship::trash_file "$ZSHRC" "$SHELL_FINGERPRINT"
        else
            starship::publish "$ZSHRC" "$shell_stage"
        fi
    fi
    remove::commit
    cli::summary 'Removed Starship setup'
}
