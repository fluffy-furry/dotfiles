#!/usr/bin/env bash

FEDORA_DOCKER_KEY=/etc/pki/rpm-gpg/RPM-GPG-KEY-docker
FEDORA_DOCKER_SOURCE=/etc/yum.repos.d/docker-ce.repo

distro::install() {
    common::run_privileged dnf install -y "$@"
}

distro::install_file() {
    distro::install "$1"
}

distro::remove() {
    common::run_privileged dnf remove -y "$@"
}

distro::installed() {
    rpm -q --whatprovides "$1" >/dev/null 2>&1
}

distro::has() {
    rpm -q "$1" >/dev/null 2>&1
}

# Prints 0 on RHEL and its relatives.
fedora::version() {
    rpm -E '%{?fedora}%{!?fedora:0}'
}

distro::package_names() {
    local tk=tk-devel

    case "$1" in
        gpg) printf 'gnupg2' ;;
        fingerprint) printf 'fprintd fprintd-pam' ;;
        ida) printf 'xcb-util-cursor qt5-qtwayland' ;;
        tpm) printf 'tpm2-tools cryptsetup tpm2-tss systemd-udev' ;;

        python-build)
            # Fedora 42 moved tk-devel to Tk 9, which some older Python versions cannot build against.
            if (( $(fedora::version) >= 42 )); then
                tk=tk8-devel
            fi

            printf '%s ' \
                make gcc patch curl git zlib-devel bzip2 bzip2-devel readline-devel \
                sqlite sqlite-devel openssl-devel "$tk" libffi-devel xz xz-devel \
                libuuid-devel gdbm-libs gdbm-devel libnsl2 libzstd-devel
        ;;

        *) printf '%s' "$1" ;;
    esac
}

distro::docker() {
    # Rocky, Alma and Oracle Linux use the CentOS packages.
    DOCKER_REPOSITORY=centos

    DOCKER_ENGINE=(docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin)
    DOCKER_ENGINE_ONLY=(docker-ce docker-ce-rootless-extras containerd.io)
    DOCKER_SHARED=(docker-ce-cli docker-buildx-plugin docker-compose-plugin docker-model-plugin)
    DOCKER_CONFLICTS=(
        docker docker-client docker-client-latest docker-common docker-latest
        docker-latest-logrotate docker-logrotate docker-selinux
        docker-engine-selinux docker-engine
    )
    DOCKER_KEY_FINGERPRINT=060A61C51B558A7F742B77AAC52FEB6B621E9F35

    case "$DISTRO_ID" in
        fedora)
            DOCKER_REPOSITORY=fedora
            DOCKER_DESKTOP_FILE=docker-desktop-x86_64.rpm
        ;;

        rhel)
            DOCKER_REPOSITORY=rhel
            DOCKER_DESKTOP_FILE=docker-desktop-x86_64-rhel.rpm
            DOCKER_CONFLICTS+=(podman runc)
        ;;
    esac
}

distro::docker_add_repository() {
    local url="$DOCKER_REPOSITORY_URL/$DOCKER_REPOSITORY"

    docker::fetch "$url/docker-ce.repo" > "$TEMP_DIR/repo" ||
        cli::die "Could not download Docker's repository file."

    docker::fetch_key "$url/gpg" "$TEMP_DIR/key"

    # Point dnf at the checked key. With -y it would accept any key from the web.
    sed -e "s|^gpgkey=.*|gpgkey=file://$FEDORA_DOCKER_KEY|" -e 's|^gpgcheck=.*|gpgcheck=1|' \
        "$TEMP_DIR/repo" > "$TEMP_DIR/source"

    common::run_privileged install -D -m 0644 -- "$TEMP_DIR/key" "$FEDORA_DOCKER_KEY"
    common::run_privileged install -D -m 0644 -- "$TEMP_DIR/source" "$FEDORA_DOCKER_SOURCE"
    cli::success "$FEDORA_DOCKER_SOURCE"
}

distro::docker_remove_repository() {
    docker::delete_file "$FEDORA_DOCKER_SOURCE"
    docker::delete_file "$FEDORA_DOCKER_KEY"
}

distro::docker_before_engine() {
    local package names
    local -a available=()

    # As root, so the package list it downloads is reused by the install.
    names="$(common::run_privileged dnf -q repoquery --qf '%{name}\n' "${DOCKER_ENGINE[@]}")" ||
        cli::die "Could not read Docker's repository."

    # Docker never built the plugins for some older releases.
    for package in "${DOCKER_ENGINE[@]}"; do
        if grep -qxF -- "$package" <<< "$names"; then
            available+=("$package")
        elif [[ "$package" == *-plugin ]]; then
            cli::warn "Docker has no $package for $DISTRO_NAME."
        else
            cli::die "Docker has no packages for $DISTRO_NAME."
        fi
    done

    DOCKER_ENGINE=("${available[@]}")

    # Docker would otherwise pull in iptables-legacy, which newer Fedora kernels no longer support.
    if (( $(fedora::version) >= 41 )); then
        packages::require iptables-nft
    fi
}

distro::docker_before_desktop() {
    local release

    [[ "$DISTRO_ID" == rhel ]] || return 0
    ! command -v pass >/dev/null 2>&1 || return 0

    # RHEL has no pass package of its own, so Docker's guide takes it from EPEL.
    release="$(rpm -E '%{rhel}')"
    packages::sudo

    cli::run 'CodeReady Builder repository' common::run_privileged subscription-manager repos \
        --enable "codeready-builder-for-rhel-$release-$(uname -m)-rpms" || exit 1

    cli::run 'EPEL repository' distro::install \
        "https://dl.fedoraproject.org/pub/epel/epel-release-latest-$release.noarch.rpm" || exit 1

    packages::require pass
}
