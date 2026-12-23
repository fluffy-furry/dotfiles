#!/usr/bin/env bash

starship::find_binary() {
    local found candidate
    found="$(type -P starship || true)"

    for candidate in "$found" "${HOME:+$HOME/.local/bin/starship}" /opt/homebrew/bin/starship /usr/local/bin/starship; do
        if [[ "$candidate" == /* && -f "$candidate" && -x "$candidate" ]]; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done
    return 1
}
