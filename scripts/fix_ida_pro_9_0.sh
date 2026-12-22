#!/usr/bin/env bash
set -euo pipefail

source "$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/../lib/setup.sh"

ADD_PATH=false
DEPS=(libxcb-cursor0 qtwayland5)

for argument in "$@"; do
    case "$argument" in
        -h|--help)
            cli::usage './scripts/fix_ida_pro_9_0.sh [options]' \
                'Install the Linux dependencies for IDA Pro 9.0.' \
                '    --path' 'add ~/idapro-9.0 to PATH'

            exit 0
        ;;

        --path) ADD_PATH=true ;;
        *) cli::die "Unknown option: $argument" ;;
    esac
done

common::require_linux

cli::start 'IDA Pro 9.0 dependencies'
cli::field 'Apt packages' "${DEPS[*]}"

if [[ "$ADD_PATH" == true ]]; then
    if ! common::resolve_target_user; then
        cli::warn 'No sudo user. Using the root account.'
        TARGET_HOME="$HOME"
        AS_ROOT=false
    fi

    cli::field 'Add to PATH' "$TARGET_HOME/idapro-9.0"
else
    cli::field 'PATH' 'Leave unchanged'
fi

cli::step 'Updating package index'
common::run_privileged apt-get update

cli::step "Installing ${DEPS[*]}"
common::run_privileged apt-get install -y "${DEPS[@]}"
cli::success 'Install dependencies'

if [[ "$ADD_PATH" == false ]]; then
    cli::summary 'IDA Pro dependencies installed'
    exit 0
fi

LINE='export PATH="$PATH:$HOME/idapro-9.0"'
ZSH_CONFIG_DIR="$(common::zsh_config_dir)"
added=0

for rc in "$ZSH_CONFIG_DIR/.zshrc" "$TARGET_HOME/.bashrc" "$TARGET_HOME/.profile"; do
    if [[ ! -f "$rc" ]]; then
        cli::detail "Skipping $rc. It does not exist."

        continue
    fi

    if common::exec_as_target grep -Fxq -- "$LINE" "$rc"; then
        cli::detail "PATH already present in $rc"

        continue
    fi

    printf '\n%s\n' "$LINE" | common::exec_as_target tee -a -- "$rc" >/dev/null
    cli::detail "Appended PATH to $rc"
    added=1
done

if [[ $added -eq 0 ]]; then
    cli::summary 'IDA Pro dependencies installed; no shell startup files changed'
else
    cli::summary 'IDA Pro dependencies and shell PATH configured'
    cli::detail 'Restart your shell to apply the PATH changes.'
fi
