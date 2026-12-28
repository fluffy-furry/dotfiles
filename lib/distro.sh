#!/usr/bin/env bash

# To support another distro, add lib/distros/NAME.sh and list it in distro::find_family.
# These are the functions it can define. The ones that call distro::unsupported are required.

distro::unsupported() {
    cli::die "This script does not support ${DISTRO_NAME:-this distro} yet."
}

distro::install() { distro::unsupported; }
distro::install_file() { distro::unsupported; }
distro::remove() { distro::unsupported; }

# True if the package, or another one that provides it, is installed.
distro::installed() { return 1; }

# True only for the exact package name.
distro::has() { distro::installed "$1"; }

# Print the real package names for one of the names the scripts use.
distro::package_names() { printf '%s' "$1"; }

# Runs before packages are installed, outside of any spinner.
distro::before_install() { :; }

# Set the DOCKER_ variables that install_docker.sh starts out with.
distro::docker() { :; }
distro::docker_add_repository() { :; }
distro::docker_remove_repository() { :; }
distro::docker_before_engine() { :; }
distro::docker_before_desktop() { :; }
distro::docker_after_remove() { :; }

distro::find_family() {
    local id

    # ID_LIKE lists the closest relative first.
    for id in "$@"; do
        case "$id" in
            debian|ubuntu) DISTRO_FAMILY=debian ;;
            fedora|rhel|centos) DISTRO_FAMILY=fedora ;;
            arch) DISTRO_FAMILY=arch ;;
            *) continue ;;
        esac

        return
    done
}

distro::load() {
    local ID='' ID_LIKE='' PRETTY_NAME='' VERSION_CODENAME='' UBUNTU_CODENAME='' DEBIAN_CODENAME=''
    local -a names=()

    if [[ -r /etc/os-release ]]; then
        # shellcheck disable=SC1091
        source /etc/os-release
    fi

    DISTRO_ID="$ID"
    DISTRO_NAME="$PRETTY_NAME"
    DISTRO_FAMILY=''

    # Mint and similar systems name the Ubuntu or Debian release they are built on.
    DISTRO_CODENAME="${UBUNTU_CODENAME:-${DEBIAN_CODENAME:-$VERSION_CODENAME}}"
    DISTRO_IS_UBUNTU=false

    if [[ "$ID" == ubuntu || -n "$UBUNTU_CODENAME" ]]; then
        DISTRO_IS_UBUNTU=true
    fi

    read -r -a names <<< "$ID $ID_LIKE"
    distro::find_family "${names[@]}"

    if [[ -n "$DISTRO_FAMILY" ]]; then
        source "$LIB_DIR/distros/$DISTRO_FAMILY.sh"
    fi
}

distro::load
