#!/usr/bin/env bash
set -euo pipefail

# https://docs.docker.com/engine/install/
# https://docs.docker.com/engine/install/linux-postinstall/
# https://docs.docker.com/desktop/setup/install/linux/

source "$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/../lib/setup.sh"
source "$LIB_DIR/download.sh"
source "$LIB_DIR/state.sh"

MODE=menu

PRODUCT=''
STARTUP=true
DELETE_DATA=false

REPO_URL=https://download.docker.com/linux
DESKTOP_URL=https://desktop.docker.com/linux/main/amd64

APT_KEY=/etc/apt/keyrings/docker.asc
APT_SOURCE=/etc/apt/sources.list.d/docker.sources
DNF_SOURCE=/etc/yum.repos.d/docker-ce.repo

ENGINE_PACKAGES=(docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin)

# Desktop needs the command line tools too, so they stay until both products are gone.
ENGINE_ONLY_PACKAGES=(docker-ce docker-ce-rootless-extras containerd.io)
SHARED_PACKAGES=(docker-ce-cli docker-buildx-plugin docker-compose-plugin docker-model-plugin)

APT_CONFLICTS=(
    docker.io docker-compose docker-compose-v2 docker-doc docker-buildx
    podman-docker containerd runc
)
DNF_CONFLICTS=(
    docker docker-client docker-client-latest docker-common docker-latest
    docker-latest-logrotate docker-logrotate docker-selinux
    docker-engine-selinux docker-engine
)

docker::usage() {
    cli::usage './scripts/install_docker.sh [options]' 'Install Docker Engine or Docker Desktop.' \
        '--engine' 'install Docker Engine (default)' \
        '--desktop' 'install Docker Desktop' \
        '--no-startup' 'do not start Docker by itself' \
        '--remove' 'uninstall, but keep images and volumes' \
        '--delete-data' 'with --remove, delete images and volumes too' \
        '--yes' 'do not ask' \
        '--status' 'check the current setup'
}

docker::scan() {
    USER_NAME="$(id -un)"
    ENGINE=false
    DESKTOP=false

    if packages::installed docker-ce; then
        ENGINE=true
    fi

    if packages::installed docker-desktop; then
        DESKTOP=true
    fi

    if [[ "$ENGINE" == true || "$DESKTOP" == true ]]; then
        CAN_REMOVE=true
    fi
}

# Given a user name, "id" reads the saved groups instead of the ones from this login.
docker::in_group() {
    [[ " $(id -nG "$USER_NAME") " == *" $1 "* ]]
}

docker::status() {
    local text='' startup=no

    if [[ "$ENGINE" == true && "$DESKTOP" == true ]]; then
        text='Engine & Desktop'
    elif [[ "$ENGINE" == true ]]; then
        text=Engine
    elif [[ "$DESKTOP" == true ]]; then
        text=Desktop
    else
        printf 'Not installed\n'

        return
    fi

    if docker::in_group docker; then
        printf '%s\n' "$text"
    else
        printf '%s, not in docker group\n' "$text"
    fi

    if [[ "$ENGINE" == true ]]; then
        if systemctl is-enabled --quiet docker.service 2>/dev/null; then
            startup=yes
        fi

        cli::detail "Engine starts with the computer: $startup"
    fi
}

docker::find_distro() {
    local ID='' ID_LIKE='' VERSION_CODENAME='' UBUNTU_CODENAME='' DEBIAN_CODENAME=''

    # shellcheck disable=SC1091
    source /etc/os-release

    # Mint and similar systems name the Ubuntu or Debian release they are built on.
    if [[ "$ID" == ubuntu || -n "$UBUNTU_CODENAME" ]]; then
        DISTRO=ubuntu
        SUITE="${UBUNTU_CODENAME:-$VERSION_CODENAME}"
    elif [[ "$ID" == raspbian ]]; then
        DISTRO=raspbian
        SUITE="$VERSION_CODENAME"
    elif [[ "$ID" == debian || -n "$DEBIAN_CODENAME" ]]; then
        DISTRO=debian
        SUITE="${DEBIAN_CODENAME:-$VERSION_CODENAME}"
    elif [[ "$ID" == fedora || "$ID" == rhel || "$ID" == centos ]]; then
        DISTRO="$ID"
    elif [[ " $ID_LIKE " == *' rhel '* || " $ID_LIKE " == *' centos '* ]]; then
        # Rocky, Alma and Oracle Linux use the CentOS packages.
        DISTRO=centos
    else
        cli::die "Docker has no packages for $ID. See https://docs.docker.com/engine/install/"
    fi
}

docker::uses_dnf() {
    [[ "$DISTRO" == fedora || "$DISTRO" == rhel || "$DISTRO" == centos ]]
}

docker::supports_desktop() {
    [[ "$(uname -m)" == x86_64 && "$DISTRO" != centos ]]
}

docker::find_conflicts() {
    local package
    local -a candidates=("${APT_CONFLICTS[@]}")

    CONFLICTS=()

    if docker::uses_dnf; then
        candidates=("${DNF_CONFLICTS[@]}")
    fi

    if [[ "$DISTRO" == rhel ]]; then
        candidates+=(podman runc)
    fi

    for package in "${candidates[@]}"; do
        if docker::has_package "$package"; then
            CONFLICTS+=("$package")
        fi
    done
}

# Match the exact name. Docker's own packages claim to provide some of the old names.
docker::has_package() {
    if docker::uses_dnf; then
        rpm -q "$1" >/dev/null 2>&1
    else
        packages::installed "$1"
    fi
}

docker::product_page() {
    local -a products=(engine) items=('Docker Engine')
    local -a MENU_DETAILS=('runs in the background' 'app with a window, runs a VM')

    if docker::supports_desktop; then
        products+=(desktop)
        items+=('Docker Desktop')
    fi

    menu::page select 'Install Docker' "$MENU_INDEX" "${items[@]}"
    PRODUCT="${products[MENU_INDEX]}"
}

docker::startup_page() {
    local title='Start Docker with the computer?'
    local -a MENU_DETAILS=()

    if [[ "$PRODUCT" == desktop ]]; then
        title='Start Docker when you sign in?'
    fi

    menu::page select "$title" "$MENU_INDEX" Yes No

    STARTUP=true

    if (( MENU_INDEX == 1 )); then
        STARTUP=false
    fi
}

docker::confirm_page() {
    local name='Docker Engine' startup='with the computer' groups=docker
    local -a fields=()

    if [[ "$PRODUCT" == desktop ]]; then
        name='Docker Desktop'
        startup='when you sign in'

        if docker::needs_kvm_group; then
            groups='docker, kvm'
        fi
    fi

    if [[ "$STARTUP" == false ]]; then
        startup='only when you use it'
    fi

    fields+=(Install "$name" From docker.com Start "$startup" Groups "$USER_NAME joins $groups")

    if (( ${#CONFLICTS[@]} )); then
        fields+=(Remove "${CONFLICTS[*]}")
    fi

    if [[ "$PRODUCT" == desktop && ! -e /dev/kvm ]]; then
        fields+=(Note 'Desktop needs virtualization, which is off')
    fi

    menu::confirm 'Install Docker' "${fields[@]}"
}

docker::page() {
    local -a pages=(docker::product_page docker::startup_page docker::confirm_page)

    if [[ "$MODE" == menu ]]; then
        "${pages[$1]}"
    else
        docker::confirm_page
    fi
}

docker::remove_product_page() {
    local -a products=(engine desktop both) MENU_DETAILS=()

    menu::page select 'Remove Docker' "$MENU_INDEX" 'Docker Engine' 'Docker Desktop' Both
    PRODUCT="${products[MENU_INDEX]}"
}

docker::remove_data_page() {
    local -a MENU_DETAILS=('' 'cannot be undone')

    menu::page select 'Images, containers and volumes' "$MENU_INDEX" 'Keep them' 'Delete them'

    DELETE_DATA=false

    if (( MENU_INDEX == 1 )); then
        DELETE_DATA=true
    fi
}

docker::remove_confirm_page() {
    local folder label='Keep data'
    local -a fields=()

    docker::find_removals
    fields+=(Uninstall "${REMOVALS[*]}")

    if [[ "$REMOVE_ALL" == true ]]; then
        fields+=(Group "$USER_NAME leaves docker")
    fi

    if [[ "$DELETE_DATA" == true ]]; then
        label=DELETE
    fi

    for folder in "${DATA_FOLDERS[@]}"; do
        fields+=("$label" "$folder")
        label=''
    done

    if [[ "$DELETE_DATA" == true ]]; then
        fields+=(Note 'Images, containers and volumes are lost for good.')
    fi

    menu::confirm 'Remove Docker' "${fields[@]}"
}

docker::remove_page() {
    local -a pages=(docker::remove_data_page docker::remove_confirm_page)

    if [[ "$ENGINE" == true && "$DESKTOP" == true ]]; then
        pages=(docker::remove_product_page "${pages[@]}")
    fi

    if [[ "$MODE" == menu ]]; then
        "${pages[$1]}"
    else
        docker::remove_confirm_page
    fi
}

docker::fetch() {
    curl -qfsSL --retry 3 --proto '=https' --proto-redir '=https' "$1"
}

docker::has_other_source() {
    grep -Ersq --include='*.list' --include='*.sources' --exclude="${APT_SOURCE##*/}" \
        '^[^#]*download\.docker\.com/linux' /etc/apt/sources.list /etc/apt/sources.list.d
}

docker::add_apt_source() {
    # Two entries with different keys would break apt.
    if docker::has_other_source; then
        cli::detail "Docker's repository is already set up"

        return
    fi

    # A release Docker does not know would make every later apt update fail.
    docker::fetch "$REPO_URL/$DISTRO/dists/$SUITE/Release" > /dev/null ||
        cli::die "Could not find Docker packages for $DISTRO $SUITE."

    docker::fetch "$REPO_URL/$DISTRO/gpg" > "$TEMP_DIR/key" || cli::die "Could not download Docker's key."

    cat > "$TEMP_DIR/source" <<SOURCE
Types: deb
URIs: $REPO_URL/$DISTRO
Suites: $SUITE
Components: stable
Architectures: $(dpkg --print-architecture)
Signed-By: $APT_KEY
SOURCE

    common::run_privileged install -D -m 0644 -- "$TEMP_DIR/key" "$APT_KEY"
    common::run_privileged install -D -m 0644 -- "$TEMP_DIR/source" "$APT_SOURCE"

    cli::success "$APT_SOURCE"
}

docker::add_dnf_source() {
    docker::fetch "$REPO_URL/$DISTRO/docker-ce.repo" > "$TEMP_DIR/source" ||
        cli::die "Could not download Docker's repository file."

    common::run_privileged install -D -m 0644 -- "$TEMP_DIR/source" "$DNF_SOURCE"
    cli::success "$DNF_SOURCE"
}

docker::add_source() {
    if docker::uses_dnf; then
        docker::add_dnf_source
    else
        docker::add_apt_source
    fi
}

# RHEL has no pass package of its own, so Docker's guide takes it from EPEL.
docker::install_pass() {
    local release

    release="$(rpm -E '%{rhel}')"

    packages::sudo
    cli::run 'CodeReady Builder repository' common::run_privileged subscription-manager repos \
        --enable "codeready-builder-for-rhel-$release-$(uname -m)-rpms" || exit 1

    cli::run 'EPEL repository' common::run_privileged dnf install -y \
        "https://dl.fedoraproject.org/pub/epel/epel-release-latest-$release.noarch.rpm" || exit 1

    packages::install pass
}

docker::install_file() {
    if docker::uses_dnf; then
        common::run_privileged dnf install -y "$1"
    else
        packages::apt_get update && packages::apt_get install -y "$1"
    fi
}

docker::install_desktop() {
    local file=docker-desktop-amd64.deb record="$STATE_DIR/docker-desktop-package"
    local checksum sums

    case "$DISTRO" in
        fedora) file=docker-desktop-x86_64.rpm ;;
        rhel) file=docker-desktop-x86_64-rhel.rpm ;;
    esac

    sums="$(docker::fetch "$DESKTOP_URL/checksums.txt")" || cli::die 'Could not download the Docker Desktop checksums.'
    checksum="$(awk -v name="*$file" '$2 == name { print $1 }' <<< "$sums")"
    [[ -n "$checksum" ]] || cli::die "No checksum for $file."

    if [[ "$DESKTOP" == true && -f "$record" && "$(< "$record")" == "$checksum" ]]; then
        cli::detail 'Docker Desktop is up to date'

        return
    fi

    common::download 'Docker Desktop' "$DESKTOP_URL/$file" "$TEMP_DIR/$file" ||
        cli::die 'Docker Desktop download failed.'

    [[ "$(state::hash < "$TEMP_DIR/$file")" == "$checksum" ]] || cli::die 'Docker Desktop checksum mismatch.'

    # Desktop opens its terminal in gnome-terminal, which only GNOME is sure to have.
    if [[ "${XDG_CURRENT_DESKTOP:-}" != *GNOME* ]]; then
        packages::require gnome-terminal
    fi

    if [[ "$DISTRO" == rhel ]] && ! command -v pass >/dev/null 2>&1; then
        docker::install_pass
    fi

    packages::sudo
    cli::run 'Docker Desktop install' docker::install_file "$TEMP_DIR/$file" || exit 1
    state::remember docker-desktop-package "$TEMP_DIR/$file"
}

docker::needs_kvm_group() {
    [[ -e /dev/kvm ]] && getent group kvm >/dev/null && ! docker::in_group kvm
}

docker::join_group() {
    local group="$1"

    if docker::in_group "$group"; then
        cli::detail "$USER_NAME is already in the $group group"

        return
    fi

    if ! getent group "$group" >/dev/null; then
        common::run_privileged groupadd "$group"
    fi

    common::run_privileged usermod -aG "$group" "$USER_NAME" ||
        cli::die "Could not add $USER_NAME to the $group group."

    cli::success "$USER_NAME joined the $group group"
}

docker::set_engine_startup() {
    if [[ ! -d /run/systemd/system ]]; then
        cli::warn 'systemd is not running, so start Docker yourself.'

        return
    fi

    if [[ "$STARTUP" == true ]]; then
        cli::run 'starts with the computer' \
            common::run_privileged systemctl enable --now containerd.service docker.service || exit 1

        return
    fi

    # The socket wakes Docker up on the first docker command.
    cli::run 'does not start with the computer' \
        common::run_privileged systemctl disable containerd.service docker.service || exit 1

    cli::run 'starts on the first docker command' \
        common::run_privileged systemctl enable --now docker.socket || exit 1
}

# Desktop is a service of your user, not of the system.
docker::user_service() {
    XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$UID}" systemctl --user "$@"
}

docker::set_desktop_startup() {
    local action=enable label='starts when you sign in'

    if [[ "$STARTUP" == false ]]; then
        action=disable
        label='does not start when you sign in'
    fi

    if docker::user_service "$action" docker-desktop.service >/dev/null 2>&1; then
        cli::success "$label"
    else
        cli::warn "Could not change startup. Try: systemctl --user $action docker-desktop"
    fi
}

docker::install() {
    packages::sudo

    if (( ${#CONFLICTS[@]} )); then
        packages::remove "${CONFLICTS[@]}"
    fi

    packages::require ca-certificates curl

    # Docker would otherwise pull in iptables-legacy, which newer Fedora kernels no longer support.
    if [[ "$DISTRO" == fedora ]]; then
        packages::require iptables-nft
    fi

    docker::add_source

    if [[ "$PRODUCT" == engine ]]; then
        packages::install "${ENGINE_PACKAGES[@]}"
        docker::join_group docker
        docker::set_engine_startup
    else
        docker::install_desktop
        docker::join_group docker

        if docker::needs_kvm_group; then
            docker::join_group kvm
        fi

        docker::set_desktop_startup
        cli::detail 'Open Docker Desktop once to accept its terms.'
    fi

    # Without a name, "id" shows the groups of this login.
    if [[ " $(id -nG) " != *' docker '* ]]; then
        cli::detail 'Log out and back in to use docker without sudo.'
    fi
}

docker::find_removals() {
    local package
    local -a candidates=()

    REMOVALS=()
    DATA_FOLDERS=()
    REMOVE_ALL=true

    if [[ "$PRODUCT" == engine && "$DESKTOP" == true ]] || [[ "$PRODUCT" == desktop && "$ENGINE" == true ]]; then
        REMOVE_ALL=false
    fi

    if [[ "$PRODUCT" != engine ]]; then
        candidates+=(docker-desktop)
        DATA_FOLDERS+=("$HOME/.docker/desktop")
    fi

    if [[ "$PRODUCT" != desktop ]]; then
        candidates+=("${ENGINE_ONLY_PACKAGES[@]}")
        DATA_FOLDERS+=(/var/lib/docker /var/lib/containerd)
    fi

    if [[ "$REMOVE_ALL" == true ]]; then
        candidates+=("${SHARED_PACKAGES[@]}")
    fi

    for package in "${candidates[@]}"; do
        if docker::has_package "$package"; then
            REMOVALS+=("$package")
        fi
    done
}

docker::remove_source() {
    local file

    for file in "$APT_SOURCE" "$DNF_SOURCE"; do
        if [[ -f "$file" ]]; then
            common::run_privileged rm -f -- "$file"
            cli::success "deleted $file"
        fi
    done

    # Another source file may still use the key.
    if [[ -f "$APT_KEY" ]] && ! docker::has_other_source; then
        common::run_privileged rm -f -- "$APT_KEY"
        cli::success "deleted $APT_KEY"
    fi
}

docker::leave_group() {
    if docker::in_group docker; then
        common::run_privileged gpasswd --delete "$USER_NAME" docker >/dev/null
        cli::success "$USER_NAME left the docker group"
    fi
}

docker::delete_data() {
    local folder

    for folder in "${DATA_FOLDERS[@]}"; do
        cli::run "deleted $folder" \
            common::run_privileged rm -rf --one-file-system -- "$folder" || exit 1
    done
}

docker::remove() {
    docker::find_removals

    if [[ "$PRODUCT" != engine ]]; then
        # Stopping Desktop also points the docker command back at the Engine.
        docker::user_service disable --now docker-desktop.service >/dev/null 2>&1 || true
    fi

    if [[ "$PRODUCT" != desktop && -d /run/systemd/system ]]; then
        packages::sudo

        # Stop the socket too, or it would start Docker again.
        cli::run 'stopped Docker Engine' \
            common::run_privileged systemctl stop docker.socket docker.service || exit 1
    fi

    packages::remove "${REMOVALS[@]}"

    if [[ "$PRODUCT" != engine ]]; then
        state::forget docker-desktop-package

        if grep -qs '"credsStore"[[:space:]]*:[[:space:]]*"desktop"' "$HOME/.docker/config.json"; then
            cli::warn "Delete the credsStore line from $HOME/.docker/config.json, or docker login and pull will fail."
        fi
    fi

    if [[ "$REMOVE_ALL" == true ]]; then
        docker::remove_source
        docker::leave_group
    fi

    if [[ "$DELETE_DATA" == true ]]; then
        docker::delete_data
    else
        cli::detail 'Your images, containers and volumes are still on disk.'
    fi
}

docker::parse_args() {
    if (( $# )); then
        MODE=review
    fi

    while (( $# )); do
        case "$1" in
            --engine) PRODUCT=engine ;;
            --desktop) PRODUCT=desktop ;;
            --no-startup) STARTUP=false ;;
            --remove) OPERATION=remove ;;
            --delete-data) DELETE_DATA=true ;;
            --yes) MODE=yes ;;
            *) cli::die "Unknown option: $1" ;;
        esac

        shift
    done

    if [[ "$DELETE_DATA" == true && "$OPERATION" != remove ]]; then
        cli::die '--delete-data only works with --remove.'
    fi
}

docker::prepare_remove() {
    if [[ "$PRODUCT" == engine && "$ENGINE" == false ]] || [[ "$PRODUCT" == desktop && "$DESKTOP" == false ]]; then
        cli::die "Docker ${PRODUCT^} is not installed."
    fi

    [[ -z "$PRODUCT" ]] || return 0

    if [[ "$ENGINE" == true && "$DESKTOP" == true ]]; then
        [[ "$MODE" != yes ]] || cli::die 'Pick what to remove with --engine or --desktop.'
        MODE=menu
    elif [[ "$ENGINE" == true ]]; then
        PRODUCT=engine
    else
        PRODUCT=desktop
    fi
}

main() {
    if [[ "${1:-}" == --help || "${1:-}" == -h ]]; then
        docker::usage

        return
    fi

    common::user_setup "$@"
    docker::scan

    if [[ "${1:-}" == --status ]]; then
        docker::status

        return
    fi

    docker::parse_args "$@"

    if [[ "$OPERATION" == remove && "$CAN_REMOVE" == false ]]; then
        printf 'Nothing to remove.\n'

        return
    fi

    docker::find_distro
    docker::find_conflicts

    if [[ "$OPERATION" == remove || ( "$MODE" == menu && "$CAN_REMOVE" == true ) ]]; then
        docker::prepare_remove
    fi

    if [[ "$OPERATION" == install && "$MODE" != menu ]]; then
        PRODUCT="${PRODUCT:-engine}"

        if [[ "$PRODUCT" == desktop ]] && ! docker::supports_desktop; then
            cli::die 'Docker Desktop needs x86-64 and Ubuntu, Debian, Fedora or RHEL.'
        fi
    fi

    menu::wizard "$MODE" 'Install Docker' \
        'Install or update' docker::page 0 \
        Uninstall docker::remove_page 1

    cli::start Docker

    if [[ "$OPERATION" == remove ]]; then
        docker::remove

        return
    fi

    # Desktop is too big for a /tmp that lives in memory.
    TEMP_DIR="$(mktemp -d /var/tmp/dotfiles-docker.XXXXXX)"
    trap 'rm -rf -- "$TEMP_DIR"' EXIT

    docker::install
}

main "$@"
