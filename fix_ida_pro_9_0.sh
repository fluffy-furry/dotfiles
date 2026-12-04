#!/usr/bin/env bash
set -euo pipefail

source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/common.sh"

case "${1:-}" in
    -h|--help)
        common::usage './fix_ida_pro_9_0.sh [options]' 'Install the Linux dependencies for IDA Pro 9.0.' \
            '    --path' 'add ~/idapro-9.0 to PATH'

        exit 0
    ;;

    ''|--path) ;;
    *) common::die "Unknown option: $1" ;;
esac

DEPS=(libxcb-cursor0 qtwayland5)

common::step 'Installing IDA Pro 9.0 dependencies'
common::run_privileged apt-get update
common::run_privileged apt-get install -y "${DEPS[@]}"
common::detail "Installed dependencies: ${DEPS[*]}"

if [[ "${1:-}" != "--path" ]]; then
    common::summary 'IDA Pro dependencies installed'

    exit 0
fi

if ! common::resolve_target_user; then
    common::warn "Running as root without sudo user context."
    TARGET_HOME="$HOME"
    AS_ROOT=false
fi

LINE='export PATH="$PATH:$HOME/idapro-9.0"'
ZSH_CONFIG_DIR="$(common::zsh_config_dir)"
added=0

for rc in "$ZSH_CONFIG_DIR/.zshrc" "$TARGET_HOME/.bashrc" "$TARGET_HOME/.profile"; do
    if [[ ! -f "$rc" ]]; then
        common::detail "$rc does not exist — skipping."

        continue
    fi

    if common::exec_as_target grep -Fxq -- "$LINE" "$rc"; then
        common::detail "PATH already present in $rc"

        continue
    fi

    printf '\n%s\n' "$LINE" | common::exec_as_target tee -a -- "$rc" >/dev/null
    common::detail "Appended PATH to $rc"
    added=1
done

if [[ $added -eq 0 ]]; then
    common::summary 'IDA Pro dependencies installed; no shell startup files changed'
else
    common::step 'Caveats'
    common::detail 'Restart your shell to apply the PATH changes.'
    common::summary 'IDA Pro dependencies and shell PATH configured'
fi
