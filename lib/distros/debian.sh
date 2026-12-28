#!/usr/bin/env bash

DEBIAN_DOCKER_KEY=/etc/apt/keyrings/docker.asc
DEBIAN_DOCKER_SOURCE=/etc/apt/sources.list.d/docker.sources

debian::apt_get() {
    # Unattended upgrades may hold the lock for a while.
    common::run_privileged env DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l \
        apt-get -o DPkg::Lock::Timeout=120 "$@"
}

distro::install() {
    debian::apt_get update && debian::apt_get install -y "$@"
}

distro::install_file() {
    distro::install "$1"
}

distro::remove() {
    debian::apt_get remove -y "$@"
}

distro::installed() {
    local state

    state="$(dpkg-query -W -f='${db:Status-Status}' "$1" 2>/dev/null || true)"
    [[ "$state" == installed ]]
}

debian::tpm_packages() {
    local transport

    printf 'tpm2-tools cryptsetup'

    # This package has its ABI version in the name, such as libtss2-tcti-device0t64.
    transport="$(apt-cache pkgnames libtss2-tcti-device | sort | head -n 1)"

    if [[ -n "$transport" ]]; then
        printf ' %s' "$transport"
    fi

    # Older releases ship this inside the systemd package.
    if [[ -n "$(apt-cache pkgnames systemd-cryptsetup)" ]]; then
        printf ' systemd-cryptsetup'
    fi
}

distro::package_names() {
    case "$1" in
        gpg) printf 'gnupg' ;;
        xz) printf 'xz-utils' ;;
        fingerprint) printf 'fprintd libpam-fprintd' ;;
        ida) printf 'libxcb-cursor0 qtwayland5' ;;
        tpm) debian::tpm_packages ;;

        python-build)
            printf '%s ' \
                make build-essential libssl-dev zlib1g-dev libbz2-dev libreadline-dev \
                libsqlite3-dev curl git libncurses-dev xz-utils tk-dev \
                libxml2-dev libxmlsec1-dev libffi-dev liblzma-dev libzstd-dev \
                pkg-config libgdbm-dev libgdbm-compat-dev uuid-dev
        ;;

        *) printf '%s' "$1" ;;
    esac
}

distro::docker() {
    DOCKER_REPOSITORY=debian

    if [[ "$DISTRO_IS_UBUNTU" == true ]]; then
        DOCKER_REPOSITORY=ubuntu
    elif [[ "$DISTRO_ID" == raspbian ]]; then
        DOCKER_REPOSITORY=raspbian
    fi

    DOCKER_ENGINE=(docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin)
    DOCKER_ENGINE_ONLY=(docker-ce docker-ce-rootless-extras containerd.io)
    DOCKER_SHARED=(docker-ce-cli docker-buildx-plugin docker-compose-plugin docker-model-plugin)
    DOCKER_CONFLICTS=(
        docker.io docker-compose docker-compose-v2 docker-doc docker-buildx
        podman-docker containerd runc
    )
    DOCKER_DESKTOP_FILE=docker-desktop-amd64.deb
    DOCKER_KEY_FINGERPRINT=9DC858229FC7DD38854AE2D88D81803C0EBFCD88
}

debian::has_other_docker_source() {
    grep -Ersq --include='*.list' --include='*.sources' --exclude="${DEBIAN_DOCKER_SOURCE##*/}" \
        '^[^#]*download\.docker\.com/linux' /etc/apt/sources.list /etc/apt/sources.list.d
}

distro::docker_add_repository() {
    local url="$DOCKER_REPOSITORY_URL/$DOCKER_REPOSITORY"

    # Two entries with different keys would break apt.
    if debian::has_other_docker_source; then
        cli::detail "Docker's repository is already set up"

        return
    fi

    # A release Docker does not know would make every later apt update fail.
    docker::fetch "$url/dists/$DISTRO_CODENAME/Release" > /dev/null ||
        cli::die "Docker has no packages for $DISTRO_NAME."

    docker::fetch_key "$url/gpg" "$TEMP_DIR/key"

    cat > "$TEMP_DIR/source" <<SOURCE
Types: deb
URIs: $url
Suites: $DISTRO_CODENAME
Components: stable
Architectures: $(dpkg --print-architecture)
Signed-By: $DEBIAN_DOCKER_KEY
SOURCE

    common::run_privileged install -D -m 0644 -- "$TEMP_DIR/key" "$DEBIAN_DOCKER_KEY"
    common::run_privileged install -D -m 0644 -- "$TEMP_DIR/source" "$DEBIAN_DOCKER_SOURCE"
    cli::success "$DEBIAN_DOCKER_SOURCE"
}

distro::docker_remove_repository() {
    docker::delete_file "$DEBIAN_DOCKER_SOURCE"

    # Another source file may still use the key.
    if ! debian::has_other_docker_source; then
        docker::delete_file "$DEBIAN_DOCKER_KEY"
    fi
}
