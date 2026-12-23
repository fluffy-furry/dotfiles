#!/usr/bin/env bash
set -euo pipefail

source "$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/../lib/setup.sh"

CONFIGURE_ALL_SHELLS=false

PROFILE_TOOL=pyenv
REMOVE_TITLE='Remove pyenv initialization'
KEEP='pyenv, Python versions, environments and packages'

source "$LIB_DIR/profiles.sh"
source "$LIB_DIR/tool_menu.sh"
if [[ "${1:-}" == --help || "${1:-}" == -h ]]; then
    profile::usage 'Install or update pyenv and initialize the login shell.' \
        '    --all-shells' 'initialize both Bash and Zsh'
fi
common::user_setup "$@"
TARGET_USER="$(id -un)"
PYENV_DIR="$HOME/.pyenv"
PYENV_BIN="$PYENV_DIR/bin/pyenv"
TARGET_SHELL="$(getent passwd "$TARGET_USER" | cut -d: -f7)"
SHELL_NAME="${TARGET_SHELL##*/}"

profile::settings() {
    local kind="$1" shell_name="${1%%-*}"
    [[ "$kind" =~ ^(bash|zsh)(-login|-venv)?$ ]] || cli::die 'Invalid pyenv record.'
    local root_line='export PYENV_ROOT="$HOME/.pyenv"'
    local path_line='[ -d "$PYENV_ROOT/bin" ] && export PATH="$PYENV_ROOT/bin:$PATH"'
    local shell_init="eval \"\$(pyenv init - $shell_name)\""
    local login_init='eval "$(pyenv init --path)"'
    local virtualenv_init='eval "$(pyenv virtualenv-init -)"'

    local bash_login_init='if [ -n "${BASH_VERSION:-}" ] && [ "${-#*i}" != "$-" ]; then
    if ! declare -F pyenv >/dev/null; then
        eval "$(pyenv init - bash)"
    fi
else
    eval "$(pyenv init --path)"
fi'

    printf -v BLOCK '%s\n%s\n\n' "$root_line" "$path_line"
    case "$kind" in
        bash-login) BLOCK+="$bash_login_init" ;;
        zsh-login) BLOCK+="$login_init" ;;
        *-venv) BLOCK+="$shell_init"$'\n'"$virtualenv_init" ;;
        *) BLOCK+="$shell_init" ;;
    esac
}

profile::external() {
    grep -Eq '^[[:blank:]]*eval[[:blank:]].*pyenv (init|virtualenv-init)' <<< "$ORIGINAL"
}

profile::status() {
    local summary='Not installed'
    if [[ -x "$PYENV_BIN" ]] || type -P pyenv >/dev/null; then summary='Installed'; fi
    if (( PROFILE_COUNT )); then
        if [[ "$summary" == Installed ]]; then summary='Shell enabled'; else summary='Shell setup, pyenv missing'; fi
    fi
    if (( PROFILE_KEPT )); then summary+=", $PROFILE_KEPT protected"; fi
    printf '%s\n' "$summary"
}

profile::add "$HOME/.bashrc" bash
profile::add "$ZSHRC" zsh
profile::add "${ZSH_DIR%/}/.zprofile" zsh-login
BASH_LOGIN=''
for file in "$HOME"/.{bash_profile,bash_login,profile}; do
    if [[ -f "$file" || -L "$file" || "$file" == "$HOME/.profile" ]]; then
        if [[ -z "$BASH_LOGIN" ]]; then BASH_LOGIN="$file"; fi
        profile::add "$file" bash-login
    fi
done
profile::run pyenv tools::pyenv 1 'Install or update pyenv' "$@"
[[ ! -L "$PYENV_DIR" ]] || cli::die 'Refusing to update a linked pyenv installation.'
profile::lock

cli::start 'pyenv'
cli::field 'Root' "$PYENV_DIR"

if [[ -e "$PYENV_DIR" ]]; then
    cli::field 'Action' Update
else
    cli::field 'Action' Install
fi

if [[ "$CONFIGURE_ALL_SHELLS" == true ]]; then
    cli::field 'Shells' 'Bash and Zsh'
else
    cli::field 'Login shell' "${TARGET_SHELL:-unknown}"
fi

DEPS=(
    make build-essential libssl-dev zlib1g-dev libbz2-dev libreadline-dev
    libsqlite3-dev curl git libncurses-dev xz-utils tk-dev
    libxml2-dev libxmlsec1-dev libffi-dev liblzma-dev libzstd-dev
    pkg-config libgdbm-dev libgdbm-compat-dev uuid-dev
)

cli::step 'Checking build dependencies'
TO_INSTALL=()

for pkg in "${DEPS[@]}"; do
    [[ "$(dpkg-query -W -f='${db:Status-Status}' "$pkg" 2>/dev/null)" == installed ]] || TO_INSTALL+=("$pkg")
done

if (( ${#TO_INSTALL[@]} )); then
    cli::step "Installing packages: ${TO_INSTALL[*]}"

    common::run_privileged apt-get update
    common::run_privileged env DEBIAN_FRONTEND=noninteractive apt-get install -y "${TO_INSTALL[@]}"

    cli::success 'Install build dependencies' "${#TO_INSTALL[@]} installed"
else
    cli::success 'Build dependencies' 'Already installed'
fi

if [[ -e "$PYENV_DIR" ]]; then
    FOREIGN_OWNER="$(find "$PYENV_DIR" ! -user "$TARGET_USER" -print -quit 2>/dev/null || true)"

    if [[ -n "$FOREIGN_OWNER" ]]; then
        TARGET_GROUP="$(id -gn "$TARGET_USER")"
        cli::error "${PYENV_DIR} contains files not owned by ${TARGET_USER}."
        cli::detail "Review them, then repair ownership once with:" >&2
        cli::detail "sudo chown -R '${TARGET_USER}:${TARGET_GROUP}' -- '${PYENV_DIR}'" >&2

        exit 1
    fi

    [[ -x "$PYENV_BIN" ]] ||
        cli::die "$PYENV_DIR exists without an executable pyenv. Review its installed versions before moving it aside."

    cli::step 'Updating pyenv'

    if [[ -x "$PYENV_DIR/plugins/pyenv-update/bin/pyenv-update" ]]; then
        env PYENV_ROOT="$PYENV_DIR" "$PYENV_BIN" update
    else
        git -C "$PYENV_DIR" pull --ff-only
    fi
else
    cli::step 'Installing pyenv from https://pyenv.run'

    env PYENV_ROOT="$PYENV_DIR" \
        bash -o pipefail -c 'curl -qfsSL --proto "=https" --proto-redir "=https" https://pyenv.run | bash'
fi

[[ -x "$PYENV_BIN" ]] || cli::die "pyenv installation verification failed: $PYENV_BIN is not executable."

PYENV_VERSION="$("$PYENV_BIN" --version)"
cli::success 'Check pyenv version' "$PYENV_VERSION"

cli::section 'Shell integration'

for i in "${!PROFILES[@]}"; do
    kind="${OPTIONS[i]}"
    if [[ "$CONFIGURE_ALL_SHELLS" == false && "${kind%%-*}" != "$SHELL_NAME" ]]; then continue; fi
    if [[ "$kind" == bash-login && "${PROFILES[i]}" != "$BASH_LOGIN" ]]; then continue; fi
    if [[ "$kind" != *-login && -x "$PYENV_DIR/plugins/pyenv-virtualenv/bin/pyenv-virtualenv" ]]; then
        kind+=-venv
    fi
    profile::apply "$i" "$kind"
done
change::commit

if [[ "$CONFIGURE_ALL_SHELLS" == false && "$SHELL_NAME" != bash && "$SHELL_NAME" != zsh ]]; then
    cli::warn "No startup files changed. The login shell is ${SHELL_NAME:-unknown}."
    cli::detail "Configure it with: ${PYENV_BIN} init --install" >&2
    cli::summary 'pyenv installed without shell integration'
else
    cli::summary "pyenv configured for $TARGET_USER"
    cli::detail 'Restart with: exec "$SHELL"'
fi
