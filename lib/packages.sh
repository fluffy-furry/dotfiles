#!/usr/bin/env bash

# Ask for the password up front, because a spinner would hide sudo's prompt.
packages::sudo() {
    if (( EUID != 0 )) && ! sudo -n true 2>/dev/null; then
        sudo -v || cli::die 'sudo failed.'
    fi
}

packages::apt_get() {
    # Unattended upgrades may hold the lock for a while.
    common::run_privileged env DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l \
        apt-get -o DPkg::Lock::Timeout=120 "$@"
}

packages::apt_install() {
    packages::apt_get update && packages::apt_get install -y "$@"
}

packages::install() {
    local label="$*"

    if (( $# > 3 )); then
        label="$# packages"
    fi

    packages::sudo

    if command -v apt-get >/dev/null 2>&1; then
        cli::run "$label" packages::apt_install "$@" || exit 1
    elif command -v dnf >/dev/null 2>&1; then
        cli::run "$label" common::run_privileged dnf install -y "$@" || exit 1
    else
        cli::die "Install these first: $*"
    fi
}

packages::installed() {
    local package="$1" state

    if command -v dpkg-query >/dev/null 2>&1; then
        state="$(dpkg-query -W -f='${db:Status-Status}' "$package" 2>/dev/null || true)"
        [[ "$state" == installed ]]
    else
        rpm -q --whatprovides "$package" >/dev/null 2>&1
    fi
}

packages::find_missing() {
    local package

    MISSING=()

    for package in "$@"; do
        packages::installed "$package" || MISSING+=("$package")
    done
}

packages::require() {
    packages::find_missing "$@"

    if (( ${#MISSING[@]} )); then
        packages::install "${MISSING[@]}"
    fi
}

packages::remove() {
    packages::sudo

    if command -v apt-get >/dev/null 2>&1; then
        cli::run "removed $*" packages::apt_get remove -y "$@" || exit 1
    else
        cli::run "removed $*" common::run_privileged dnf remove -y "$@" || exit 1
    fi
}
