#!/usr/bin/env bash
set -euo pipefail

source "$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/../lib/setup.sh"

CONFIGURE_ALL_SHELLS=false

for argument in "$@"; do
    case "$argument" in
        --all-shells) CONFIGURE_ALL_SHELLS=true ;;

        -h|--help)
            cli::usage './scripts/install_pyenv.sh [options]' \
                'Install or update pyenv and initialize the login shell.' \
                '    --all-shells' 'initialize both Bash and Zsh'

            exit 0
        ;;

        *) cli::die "Unknown option: $argument" ;;
    esac
done

common::require_linux
common::require_target_user

PYENV_DIR="$TARGET_HOME/.pyenv"
PYENV_BIN="$PYENV_DIR/bin/pyenv"
TARGET_SHELL="$(getent passwd "$TARGET_USER" | cut -d: -f7)"
SHELL_NAME="${TARGET_SHELL##*/}"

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
        common::exec_as_target env PYENV_ROOT="$PYENV_DIR" "$PYENV_BIN" update
    else
        common::exec_as_target git -C "$PYENV_DIR" pull --ff-only
    fi
else
    cli::step 'Installing pyenv from https://pyenv.run'

    common::exec_as_target env PYENV_ROOT="$PYENV_DIR" \
        bash -o pipefail -c 'curl -fsSL https://pyenv.run | bash'
fi

[[ -x "$PYENV_BIN" ]] || cli::die "pyenv installation verification failed: $PYENV_BIN is not executable."

PYENV_VERSION="$(common::exec_as_target "$PYENV_BIN" --version)"
cli::success 'Check pyenv version' "$PYENV_VERSION"

cli::section 'Shell integration'

configure_shell_file() {
    local file="$1" shell_name="$2" interactive="$3" enable_virtualenv="${4:-false}"
    local settings shell_setup old_setup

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

    printf -v shell_setup '%s\n%s\n\n%s' "$root_line" "$path_line" "$shell_init"

    if [[ "$interactive" == true ]]; then
        settings="$shell_setup"

        if [[ "$enable_virtualenv" == true ]]; then
            settings+=$'\n'"$virtualenv_init"
        fi
    elif [[ "$shell_name" == bash ]]; then
        printf -v settings '%s\n%s\n\n%s' "$root_line" "$path_line" "$bash_login_init"
    else
        printf -v settings '%s\n%s\n\n%s' "$root_line" "$path_line" "$login_init"
    fi

    # Match complete older snippets, never a user's PATH or init line on its own.
    local old_path='[[ -d $PYENV_ROOT/bin ]] && export PATH="$PYENV_ROOT/bin:$PATH"'
    local old_export='export PATH="$PYENV_ROOT/bin:$PATH"'
    local old_init='eval "$(pyenv init -)"'

    printf -v old_setup '%s\n%s\n%s' "$root_line" "$old_path" "$shell_init"

    local -a variants=(
        "$shell_setup"
        "$shell_setup"$'\n'"$virtualenv_init"
        "$old_setup"
        "$old_setup"$'\n'"$virtualenv_init"
        "$root_line"$'\n'"$old_export"$'\n'"$old_init"
        "$root_line"$'\n'"$old_export"$'\n'"$login_init"$'\n'"$old_init"
    )

    if [[ "$file" == */.profile ]]; then
        local old_profile='if [ -n "${BASH_VERSION:-}" ]; then eval "$(pyenv init - bash)"; '
        old_profile+='else eval "$(pyenv init --path)"; fi'

        variants+=("$root_line"$'\n'"$path_line"$'\n'"$old_profile")
    fi

    common::update_shell_config pyenv "$file" "$settings" "${variants[@]}"
}

ENABLE_VIRTUALENV=false

[[ ! -x "$PYENV_DIR/plugins/pyenv-virtualenv/bin/pyenv-virtualenv" ]] || ENABLE_VIRTUALENV=true

if [[ "$CONFIGURE_ALL_SHELLS" == true || "$SHELL_NAME" == bash ]]; then
    for BASH_PROFILE in "$TARGET_HOME"/.{bash_profile,bash_login,profile}; do
        [[ ! -f "$BASH_PROFILE" ]] || break
    done

    configure_shell_file "$TARGET_HOME/.bashrc" bash true "$ENABLE_VIRTUALENV"
    configure_shell_file "$BASH_PROFILE" bash false
    cli::success 'Configure Bash'
fi

if [[ "$CONFIGURE_ALL_SHELLS" == true || "$SHELL_NAME" == zsh ]]; then
    ZSH_CONFIG_DIR="$(common::zsh_config_dir)"
    common::exec_as_target mkdir -p -- "$ZSH_CONFIG_DIR"

    configure_shell_file "$ZSH_CONFIG_DIR/.zshrc" zsh true "$ENABLE_VIRTUALENV"
    configure_shell_file "$ZSH_CONFIG_DIR/.zprofile" zsh false
    cli::success 'Configure Zsh'
fi

if [[ "$CONFIGURE_ALL_SHELLS" == false && "$SHELL_NAME" != bash && "$SHELL_NAME" != zsh ]]; then
    cli::warn "No startup files changed. The login shell is ${SHELL_NAME:-unknown}."
    cli::detail "Configure it with: ${PYENV_BIN} init --install" >&2
    cli::summary 'pyenv installed without shell integration'
else
    cli::summary "pyenv configured for $TARGET_USER"
    cli::detail 'Restart with: exec "$SHELL"'
fi
