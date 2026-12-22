#!/usr/bin/env bash

LIB_DIR="$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
source "$LIB_DIR/cli.sh"

# The parent menu supplies the heading and records the child's result.
if [[ "${1:-}" == --from-menu ]]; then
    UI_EMBEDDED=true
    shift
fi

common::require_linux() {
    [[ "$(uname -s)" == Linux ]] || cli::die 'This script supports Linux only.'
}

common::resolve_target_user() {
    local account uid

    if [[ "$EUID" -eq 0 ]]; then
        TARGET_USER="${SUDO_USER:-}"
        [[ -n "$TARGET_USER" ]] || return 1

        account="$(getent passwd "$TARGET_USER")" || return 1
        IFS=: read -r TARGET_USER _ uid _ _ TARGET_HOME _ <<< "$account"
        [[ "$uid" =~ ^[1-9][0-9]*$ && "$TARGET_HOME" == /* ]] || return 1
        AS_ROOT=true
    else
        TARGET_USER="$(id -un)"
        TARGET_HOME="$HOME"
        AS_ROOT=false
    fi
}

common::require_target_user() {
    common::resolve_target_user ||
        cli::die 'Refusing to run as root without an invoking user. Run as your user or with sudo from your account.'
}

common::run_as_target() {
    common::exec_as_target bash -lc "$1"
}

common::exec_as_target() {
    if [[ "${AS_ROOT:-false}" == true ]]; then
        sudo -u "$TARGET_USER" env HOME="$TARGET_HOME" "$@"
    else
        HOME="$TARGET_HOME" "$@"
    fi
}

common::run_privileged() {
    if [[ "$EUID" -eq 0 ]]; then
        "$@"
    else
        sudo -- "$@"
    fi
}

common::zsh_config_dir() {
    local directory="${ZDOTDIR:-$TARGET_HOME}"

    if command -v zsh >/dev/null 2>&1; then
        directory="$(common::exec_as_target zsh -c 'builtin print -r -- "${ZDOTDIR:-$HOME}"')" || return

        directory="${directory##*$'\n'}"
    fi

    printf '%s\n' "${directory:-$TARGET_HOME}"
}

common::target_path_exists() {
    common::exec_as_target test -e "$1" || common::exec_as_target test -L "$1"
}

common::config_mode() {
    local path="$1" mode=0644 owner

    if common::exec_as_target test -L "$path"; then
        cli::die "Expected a regular config file: $path"
    fi

    if common::exec_as_target test -e "$path"; then
        common::exec_as_target test -f "$path" || cli::die "Expected a regular config file: $path"

        read -r owner mode < <(common::exec_as_target stat -c '%U %a' -- "$path") || return 1

        [[ "$owner" == "$TARGET_USER" ]] ||
            cli::die "$path is owned by $owner, not $TARGET_USER. Refusing to replace it."
    fi

    printf '%s\n' "$mode"
}

common::update_shell_config() (
    local tool="$1" file="$2" settings="$3"
    shift 3

    local directory="${file%/*}" source=/dev/null
    local mode temporary variant snippets="$settings"

    mode="$(common::config_mode "$file")" || return

    if common::exec_as_target test -e "$file"; then
        source="$file"
    fi

    # Keep literal backslashes in paths and shell commands out of awk's option parser.
    for variant in "$@"; do
        snippets+=$'\034'"$variant"
    done

    common::exec_as_target mkdir -p -- "$directory"
    temporary="$(common::exec_as_target mktemp "$directory/.${file##*/}.dotfiles.XXXXXXXX")"
    trap 'common::exec_as_target rm -f -- "$temporary" || true' EXIT

    if ! common::exec_as_target env DOTFILES_SNIPPETS="$snippets" \
        awk -v tool="$tool" -f - "$source" < "$LIB_DIR/shell_config.awk" |
        common::exec_as_target tee -- "$temporary" >/dev/null; then
        cli::die "Could not stage $file. Check for incomplete or nested shell settings."
    fi

    if ! common::exec_as_target cmp -s -- "$source" "$temporary"; then
        common::exec_as_target chmod "$mode" -- "$temporary"
        common::exec_as_target mv -fT -- "$temporary" "$file"
    fi
)
