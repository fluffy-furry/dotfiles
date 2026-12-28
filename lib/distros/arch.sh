#!/usr/bin/env bash

ARCH_DOCKER_URL=https://download.docker.com/linux/static/stable/x86_64
ARCH_DOCKER_CLIENT=/usr/local/bin/docker
ARCH_ASKED=false

DISTRO_INSTALL_HINT='If a package was not found, run sudo pacman -Syu and try again.'

arch::pacman() {
    common::run_privileged pacman --noconfirm "$@"
}

distro::install() {
    arch::pacman -S --needed "$@"
}

distro::install_file() {
    arch::pacman -U "$1"
}

distro::remove() {
    arch::pacman -Rs "$@"
}

distro::installed() {
    pacman -T "$1" >/dev/null 2>&1
}

distro::has() {
    [[ "$(pacman -Qq "$1" 2>/dev/null)" == "$1" ]]
}

distro::package_names() {
    case "$1" in
        gpg) printf 'gnupg' ;;
        fingerprint) printf 'fprintd' ;;
        ida) printf 'xcb-util-cursor qt5-wayland' ;;
        tpm) printf 'tpm2-tools cryptsetup tpm2-tss' ;;
        python-build) printf 'base-devel curl git openssl zlib xz tk zstd' ;;
        *) printf '%s' "$1" ;;
    esac
}

arch::ask_upgrade() {
    local UI_EMBEDDED=false
    local -a MENU_DETAILS=('pacman -Syu' 'may fail if outdated')

    screen::open
    menu::page select 'Upgrade the system first?' 0 Upgrade Skip
    screen::close
}

# Arch does not support refreshing the package list without upgrading everything.
distro::before_install() {
    local modules had_modules=false

    modules="/usr/lib/modules/$(uname -r)"

    if [[ "$ARCH_ASKED" == true || "$MODE" == yes || ! -t 0 || ! -t 2 ]]; then
        return
    fi

    ARCH_ASKED=true
    arch::ask_upgrade

    if [[ "$MENU_ACTION" != next ]]; then
        cli::detail 'Cancelled'

        exit 0
    fi

    if (( MENU_INDEX == 1 )); then
        return
    fi

    [[ ! -d "$modules" ]] || had_modules=true

    packages::sudo
    cli::run 'system upgrade' arch::pacman -Syu || exit 1

    # An upgrade deletes the running kernel's modules, which Docker still needs to load.
    if [[ "$had_modules" == true && ! -d "$modules" ]]; then
        cli::warn 'The kernel was upgraded. Reboot, then run this again.'

        exit 0
    fi
}

distro::docker() {
    # Docker has no Engine packages for Arch, so these come from Arch itself.
    DOCKER_ORIGIN='the Arch repositories'
    DOCKER_ENGINE=(docker docker-buildx docker-compose)
    DOCKER_ENGINE_ONLY=("${DOCKER_ENGINE[@]}")
    DOCKER_CONFLICTS=(podman-docker)
    DOCKER_DESKTOP_FILE=docker-desktop-x86_64.pkg.tar.zst
}

arch::remove_docker_client() {
    if state::created docker-static-client "$ARCH_DOCKER_CLIENT"; then
        docker::delete_file "$ARCH_DOCKER_CLIENT"
        state::forget docker-static-client
    fi
}

distro::docker_before_engine() {
    arch::remove_docker_client
}

# Desktop brings no docker command on Arch. Docker's guide adds it from the static build.
distro::docker_before_desktop() {
    local archive checksum

    ! command -v docker >/dev/null 2>&1 || return 0

    archive="$(docker::fetch "$ARCH_DOCKER_URL/" | grep -Eo 'docker-[0-9]+(\.[0-9]+)+\.tgz' | sort -V | tail -n 1)" ||
        cli::die 'Could not find the docker command to download.'

    checksum="$(docker::fetch "$ARCH_DOCKER_URL/$archive.sha256")" || cli::die "No checksum for $archive."

    docker::download 'docker command' "$ARCH_DOCKER_URL/$archive" "$TEMP_DIR/client.tgz" "${checksum%% *}"
    tar -xzf "$TEMP_DIR/client.tgz" -C "$TEMP_DIR" --strip-components=1 docker/docker

    packages::sudo
    common::run_privileged install -D -m 0755 -- "$TEMP_DIR/docker" "$ARCH_DOCKER_CLIENT"
    state::remember docker-static-client "$ARCH_DOCKER_CLIENT"
}

distro::docker_after_remove() {
    if [[ "$PRODUCT" != engine ]]; then
        arch::remove_docker_client
    fi
}
