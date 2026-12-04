#!/usr/bin/env bash
set -euo pipefail

source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/common.sh"

CONFIGURE_ALL_SHELLS=false

for argument in "$@"; do
    case "$argument" in
        --all-shells) CONFIGURE_ALL_SHELLS=true ;;

        -h|--help)
            common::usage './install_pyenv.sh [options]' 'Install or update pyenv and initialize the login shell.' \
                '    --all-shells' 'initialize both Bash and Zsh'

            exit 0
        ;;

        *) common::die "Unknown option: $argument" ;;
    esac
done

common::require_target_user

common::step "Preparing pyenv installer..."
common::detail "Target user: ${TARGET_USER}"
common::detail "Target home: ${TARGET_HOME}"

DEPS=(
    make build-essential libssl-dev zlib1g-dev libbz2-dev libreadline-dev
    libsqlite3-dev curl git libncurses-dev xz-utils tk-dev
    libxml2-dev libxmlsec1-dev libffi-dev liblzma-dev libzstd-dev
    pkg-config libgdbm-dev libgdbm-compat-dev uuid-dev
)

common::step "Checking for missing apt packages..."
TO_INSTALL=()

for pkg in "${DEPS[@]}"; do
    [[ "$(dpkg-query -W -f='${db:Status-Status}' "$pkg" 2>/dev/null)" == installed ]] || TO_INSTALL+=("$pkg")
done

if (( ${#TO_INSTALL[@]} )); then
    common::step "Installing packages: ${TO_INSTALL[*]}"
    common::run_privileged apt-get update
    common::run_privileged env DEBIAN_FRONTEND=noninteractive apt-get install -y "${TO_INSTALL[@]}"
    common::detail "Packages installed"
else
    common::detail "All build dependencies already present"
fi

PYENV_DIR="$TARGET_HOME/.pyenv"
PYENV_BIN="$PYENV_DIR/bin/pyenv"

if [[ -e "$PYENV_DIR" ]]; then
    FOREIGN_OWNER="$(find "$PYENV_DIR" ! -user "$TARGET_USER" -print -quit 2>/dev/null || true)"

    if [[ -n "$FOREIGN_OWNER" ]]; then
        TARGET_GROUP="$(id -gn "$TARGET_USER")"
        common::error "${PYENV_DIR} contains files not owned by ${TARGET_USER}."
        common::detail "Review them, then repair ownership once with:" >&2
        common::detail "sudo chown -R '${TARGET_USER}:${TARGET_GROUP}' -- '${PYENV_DIR}'" >&2

        exit 1
    fi

    [[ -x "$PYENV_BIN" ]] ||
        common::die "$PYENV_DIR exists without an executable pyenv. Review its installed versions before moving it aside."

    common::step "Updating the existing pyenv installation for ${TARGET_USER}"

    if [[ -x "$PYENV_DIR/plugins/pyenv-update/bin/pyenv-update" ]]; then
        common::exec_as_target env PYENV_ROOT="$PYENV_DIR" "$PYENV_BIN" update
    else
        common::exec_as_target git -C "$PYENV_DIR" pull --ff-only
    fi

    common::detail "pyenv update finished"
else
    common::step "Installing pyenv via https://pyenv.run for ${TARGET_USER}"
    common::exec_as_target env PYENV_ROOT="$PYENV_DIR" bash -o pipefail -c 'curl -fsSL https://pyenv.run | bash'
    common::detail "pyenv installer finished"
fi

[[ -x "$PYENV_BIN" ]] || common::die "pyenv installation verification failed: $PYENV_BIN is not executable."

PYENV_VERSION="$(common::exec_as_target "$PYENV_BIN" --version)"
common::detail "Verified ${PYENV_VERSION}"

configure_shell_file() {
    local file="$1" shell_name="$2" interactive="$3" enable_virtualenv="${4:-false}"
    local begin='# >>> pyenv (managed by install_pyenv.sh) >>>'
    local end='# <<< pyenv (managed by install_pyenv.sh) <<<'
    local root_line='export PYENV_ROOT="$HOME/.pyenv"'
    local path_line='[ -d "$PYENV_ROOT/bin" ] && export PATH="$PYENV_ROOT/bin:$PATH"'
    local old_path_line='[[ -d $PYENV_ROOT/bin ]] && export PATH="$PYENV_ROOT/bin:$PATH"'
    local shell_init="eval \"\$(pyenv init - $shell_name)\""
    local login_init='eval "$(pyenv init --path)"'
    local old_export='export PATH="$PYENV_ROOT/bin:$PATH"'
    local old_init='eval "$(pyenv init -)"'
    local bash_login_init='if [ -n "${BASH_VERSION:-}" ] && [ "${-#*i}" != "$-" ]; then
    if ! declare -F pyenv >/dev/null; then
        eval "$(pyenv init - bash)"
    fi
else
    eval "$(pyenv init --path)"
fi'
    local profile_init='if [ -n "${BASH_VERSION:-}" ]; then eval "$(pyenv init - bash)"; else eval "$(pyenv init --path)"; fi'
    local virtualenv_init='eval "$(pyenv virtualenv-init -)"'
    local settings legacy with_old_path
    local -a variants=()

    printf -v legacy '%s\n%s\n%s' "$root_line" "$path_line" "$shell_init"
    printf -v with_old_path '%s\n%s\n%s' "$root_line" "$old_path_line" "$shell_init"
    variants+=("$legacy" "$legacy"$'\n'"$virtualenv_init"
        "$with_old_path" "$with_old_path"$'\n'"$virtualenv_init"
        "$root_line"$'\n'"$old_export"$'\n'"$old_init"
        "$root_line"$'\n'"$old_export"$'\n'"$login_init"$'\n'"$old_init")

    if [[ "$file" == */.profile ]]; then
        variants+=("$root_line"$'\n'"$path_line"$'\n'"$profile_init")
    fi

    if [[ "$interactive" == true ]]; then
        settings="$legacy"
        [[ "$enable_virtualenv" == false ]] || settings+=$'\n'"$virtualenv_init"
    elif [[ "$shell_name" == bash ]]; then
        printf -v settings '%s\n%s\n%s' "$root_line" "$path_line" "$bash_login_init"
    else
        printf -v settings '%s\n%s\n%s' "$root_line" "$path_line" "$login_init"
    fi

    common::update_shell_config "$file" "$begin" "$end" "$settings" '' "${variants[@]}"
}

TARGET_SHELL="$(getent passwd "$TARGET_USER" | cut -d: -f7)"
SHELL_NAME="${TARGET_SHELL##*/}"
ENABLE_VIRTUALENV=false

[[ ! -x "$PYENV_DIR/plugins/pyenv-virtualenv/bin/pyenv-virtualenv" ]] || ENABLE_VIRTUALENV=true

if [[ "$CONFIGURE_ALL_SHELLS" == true || "$SHELL_NAME" == bash ]]; then
    for BASH_PROFILE in "$TARGET_HOME"/.{bash_profile,bash_login,profile}; do
        [[ ! -f "$BASH_PROFILE" ]] || break
    done

    configure_shell_file "$TARGET_HOME/.bashrc" bash true "$ENABLE_VIRTUALENV"
    configure_shell_file "$BASH_PROFILE" bash false
fi

if [[ "$CONFIGURE_ALL_SHELLS" == true || "$SHELL_NAME" == zsh ]]; then
    ZSH_CONFIG_DIR="$(common::zsh_config_dir)"
    common::exec_as_target mkdir -p -- "$ZSH_CONFIG_DIR"

    configure_shell_file "$ZSH_CONFIG_DIR/.zshrc" zsh true "$ENABLE_VIRTUALENV"
    configure_shell_file "$ZSH_CONFIG_DIR/.zprofile" zsh false
fi

if [[ "$CONFIGURE_ALL_SHELLS" == false && "$SHELL_NAME" != bash && "$SHELL_NAME" != zsh ]]; then
    common::warn "Unsupported login shell '${SHELL_NAME:-unknown}'; shell startup files were not changed."
    common::detail "Configure it with: ${PYENV_BIN} init --install" >&2
fi

common::step 'Caveats'
common::detail "Restart with: exec \"\$SHELL\""
common::summary "pyenv setup complete for ${TARGET_USER}"
