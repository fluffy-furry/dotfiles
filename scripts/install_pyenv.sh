#!/usr/bin/env bash
set -euo pipefail

source "$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/../lib/setup.sh"
source "$LIB_DIR/profiles.sh"

PROFILE_TOOL=pyenv
REMOVE_TITLE='Remove pyenv from your shell'
MODE=menu
ALL_SHELLS=false
BASH_LOGIN_FILE=''

# https://github.com/pyenv/pyenv/wiki#suggested-build-environment
PACKAGES=(
    make build-essential libssl-dev zlib1g-dev libbz2-dev libreadline-dev
    libsqlite3-dev curl git libncurses-dev xz-utils tk-dev
    libxml2-dev libxmlsec1-dev libffi-dev liblzma-dev libzstd-dev
    pkg-config libgdbm-dev libgdbm-compat-dev uuid-dev
)

# Options are a shell name, plus "-login" for login files or "-venv" for pyenv-virtualenv.
profile::block() {
    local option="$1" shell="${1%%-*}"
    local bash_login='if [ -n "${BASH_VERSION:-}" ] && [ "${-#*i}" != "$-" ]; then
    if ! declare -F pyenv >/dev/null; then
        eval "$(pyenv init - bash)"
    fi
else
    eval "$(pyenv init --path)"
fi'

    BLOCK='export PYENV_ROOT="$HOME/.pyenv"'$'\n'
    BLOCK+='[ -d "$PYENV_ROOT/bin" ] && export PATH="$PYENV_ROOT/bin:$PATH"'$'\n\n'

    case "$option" in
        bash-login*) BLOCK+="$bash_login" ;;
        zsh-login*) BLOCK+='eval "$(pyenv init --path)"' ;;

        *-venv)
            BLOCK+="eval \"\$(pyenv init - $shell)\""$'\n'
            BLOCK+='eval "$(pyenv virtualenv-init -)"'
        ;;

        *) BLOCK+="eval \"\$(pyenv init - $shell)\"" ;;
    esac
}

profile::is_personal() {
    grep -Eq '^[[:blank:]]*eval[[:blank:]].*pyenv (init|virtualenv-init)' <<< "$CONTENT"
}

pyenv::usage() {
    cli::usage './scripts/install_pyenv.sh [options]' 'Install or update pyenv.' \
        '--all-shells' 'set up Bash and Zsh even if you only use one' \
        '--remove' 'remove pyenv from your shell files' \
        '--yes' 'do not ask' \
        '--status' 'check the current setup'
}

pyenv::find_profiles() {
    local file

    profile::add "$HOME/.bashrc" bash
    profile::add "$ZSHRC" zsh
    profile::add "${ZSH_DIR%/}/.zprofile" zsh-login

    # Bash reads only the first login file that exists.
    for file in "$HOME/.bash_profile" "$HOME/.bash_login" "$HOME/.profile"; do
        if [[ -f "$file" || "$file" == "$HOME/.profile" ]]; then
            BASH_LOGIN_FILE="${BASH_LOGIN_FILE:-$file}"
            profile::add "$file" bash-login
        fi
    done
}

pyenv::status() {
    if [[ ! -x "$PYENV_DIR/bin/pyenv" ]] && ! type -P pyenv >/dev/null; then
        printf 'Not installed\n'
    elif profile::enabled; then
        printf 'Installed\n'
    else
        printf 'Installed, not in your shell\n'
    fi

    profile::print
}

# A startup file means the shell is in use, even if it is not the login shell.
pyenv::uses_shell() {
    case "$1" in
        "$LOGIN_SHELL") return 0 ;;
        bash) [[ "$ALL_SHELLS" == true || -f "$HOME/.bashrc" ]] ;;
        zsh) [[ "$ALL_SHELLS" == true || -f "$ZSHRC" ]] ;;
    esac
}

# Set SHELL_FILES to the indexes of the startup files to edit.
pyenv::find_shell_files() {
    local index option

    SHELL_FILES=()

    for index in "${!PROFILE_FILES[@]}"; do
        option="${PROFILE_OPTIONS[index]}"
        pyenv::uses_shell "${option%%-*}" || continue

        if [[ "$option" == bash-login && "${PROFILE_FILES[index]}" != "$BASH_LOGIN_FILE" ]]; then
            continue
        fi

        SHELL_FILES+=("$index")
    done
}

pyenv::page() {
    local index label=Edit
    local -a fields=(Folder "$PYENV_DIR")

    pyenv::find_shell_files
    packages::find_missing "${PACKAGES[@]}"

    if (( ${#MISSING[@]} )); then
        fields+=(Packages "${#MISSING[@]} to install")
    fi

    for index in "${SHELL_FILES[@]}"; do
        fields+=("$label" "${PROFILE_FILES[index]}")
        label=''
    done

    menu::confirm pyenv "${fields[@]}"
}

pyenv::download() {
    curl -qfsSL --proto '=https' --proto-redir '=https' https://pyenv.run | PYENV_ROOT="$PYENV_DIR" bash
}

pyenv::update() {
    if [[ -x "$PYENV_DIR/plugins/pyenv-update/bin/pyenv-update" ]]; then
        PYENV_ROOT="$PYENV_DIR" "$PYENV_DIR/bin/pyenv" update
    else
        git -C "$PYENV_DIR" pull --ff-only
    fi
}

pyenv::install() {
    local foreign

    packages::require "${PACKAGES[@]}"

    if [[ ! -e "$PYENV_DIR" ]]; then
        cli::run pyenv pyenv::download || exit 1

        return
    fi

    [[ -x "$PYENV_DIR/bin/pyenv" ]] || cli::die "$PYENV_DIR is not a pyenv install. Move it away first."

    foreign="$(find "$PYENV_DIR" ! -user "$(id -un)" -print -quit 2>/dev/null || true)"

    if [[ -n "$foreign" ]]; then
        cli::die "Some files in $PYENV_DIR are not yours. Run: sudo chown -R $(id -un): '$PYENV_DIR'"
    fi

    cli::run 'pyenv update' pyenv::update || exit 1
}

pyenv::set_up_shells() {
    local index option

    pyenv::find_shell_files

    for index in "${SHELL_FILES[@]}"; do
        option="${PROFILE_OPTIONS[index]}"

        if [[ "$option" != *-login && -x "$PYENV_DIR/plugins/pyenv-virtualenv/bin/pyenv-virtualenv" ]]; then
            option+=-venv
        fi

        profile::install "$index" "$option"
    done
}

main() {
    if [[ "${1:-}" == --help || "${1:-}" == -h ]]; then
        pyenv::usage

        return
    fi

    common::user_setup "$@"

    PYENV_DIR="$HOME/.pyenv"
    LOGIN_SHELL="$(getent passwd "$(id -un)" | cut -d: -f7)"
    LOGIN_SHELL="${LOGIN_SHELL##*/}"

    pyenv::find_profiles
    profile::scan

    if (( $# )); then
        MODE=review
    fi

    while (( $# )); do
        case "$1" in
            --status)
                pyenv::status

                return
            ;;

            --all-shells) ALL_SHELLS=true ;;
            --remove) OPERATION=remove ;;
            --yes) MODE=yes ;;
            *) cli::die "Unknown option: $1" ;;
        esac

        shift
    done

    if [[ "$OPERATION" == remove && "$CAN_REMOVE" == false ]]; then
        printf 'Nothing to remove.\n'

        return
    fi

    menu::wizard "$MODE" pyenv \
        Update pyenv::page 0 \
        "$REMOVE_TITLE" profile::remove_page 0

    cli::start pyenv

    if [[ "$OPERATION" == remove ]]; then
        profile::remove

        return
    fi

    pyenv::install
    pyenv::set_up_shells

    if [[ "$LOGIN_SHELL" == bash || "$LOGIN_SHELL" == zsh ]]; then
        cli::detail 'Restart your shell.'
    else
        cli::warn "For $LOGIN_SHELL, run: $PYENV_DIR/bin/pyenv init"
    fi
}

main "$@"
