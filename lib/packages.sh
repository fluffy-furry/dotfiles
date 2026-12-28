#!/usr/bin/env bash

# Scripts ask for packages by a shared name. Each file in lib/distros turns it into real ones.

DISTRO_INSTALL_HINT=''

# Ask for the password up front, because a spinner would hide sudo's prompt.
packages::sudo() {
    if (( EUID != 0 )) && ! sudo -n true 2>/dev/null; then
        sudo -v || cli::die 'sudo failed.'
    fi
}

# Set PACKAGES to the real names.
packages::resolve() {
    local name
    local -a names=()

    PACKAGES=()

    for name in "$@"; do
        read -r -a names <<< "$(distro::package_names "$name")"
        PACKAGES+=("${names[@]}")
    done
}

packages::find_missing() {
    local package

    packages::resolve "$@"
    MISSING=()

    for package in "${PACKAGES[@]}"; do
        distro::installed "$package" || MISSING+=("$package")
    done
}

# These two take real names.
packages::install() {
    local label="$*"

    if (( $# > 3 )); then
        label="$# packages"
    fi

    distro::before_install
    packages::sudo

    if ! cli::run "$label" distro::install "$@"; then
        [[ -z "$DISTRO_INSTALL_HINT" ]] || cli::detail "$DISTRO_INSTALL_HINT"

        exit 1
    fi
}

packages::remove() {
    packages::sudo
    cli::run "removed $*" distro::remove "$@" || exit 1
}

packages::require() {
    packages::find_missing "$@"

    if (( ${#MISSING[@]} )); then
        packages::install "${MISSING[@]}"
    fi
}
