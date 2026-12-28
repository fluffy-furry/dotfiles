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

DOCKER_REPOSITORY_URL=https://download.docker.com/linux
DESKTOP_URL=https://desktop.docker.com/linux/main/amd64

# distro::docker fills these in. DOCKER_SHARED is what Desktop needs too, so it stays until both are gone.
DOCKER_ORIGIN=docker.com
DOCKER_REPOSITORY=''
DOCKER_ENGINE=()
DOCKER_ENGINE_ONLY=()
DOCKER_SHARED=()
DOCKER_CONFLICTS=()
DOCKER_DESKTOP_FILE=''
DOCKER_KEY_FINGERPRINT=''
distro::docker

docker::usage() {
    cli::usage './scripts/install_docker.sh [options]' 'Install Docker Engine or Docker Desktop.' \
        '--engine' 'Docker Engine (default)' \
        '--desktop' 'Docker Desktop' \
        '--no-startup' 'do not start at boot or sign-in' \
        '--remove' 'uninstall, keep images and volumes' \
        '--delete-data' 'with --remove, delete them too' \
        '--yes' 'skip the prompts' \
        '--status' 'show the current setup'
}

docker::scan() {
    USER_NAME="$(id -un)"
    ENGINE=false
    DESKTOP=false

    if distro::has "${DOCKER_ENGINE[0]:-docker-ce}"; then
        ENGINE=true
    fi

    if distro::has docker-desktop; then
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

        cli::detail "Engine starts at boot: $startup"
    fi
}

docker::supports_desktop() {
    [[ "$(uname -m)" == x86_64 && -n "$DOCKER_DESKTOP_FILE" ]]
}

docker::find_conflicts() {
    local package

    CONFLICTS=()

    for package in "${DOCKER_CONFLICTS[@]}"; do
        if distro::has "$package"; then
            CONFLICTS+=("$package")
        fi
    done
}

docker::product_page() {
    local -a products=(engine) items=('Docker Engine')
    local -a MENU_DETAILS=('' 'app, runs a VM')

    if docker::supports_desktop; then
        products+=(desktop)
        items+=('Docker Desktop')
    fi

    menu::page select 'Install Docker' "$MENU_INDEX" "${items[@]}"
    PRODUCT="${products[MENU_INDEX]}"
}

docker::startup_page() {
    local title='Start at boot?'
    local -a MENU_DETAILS=()

    if [[ "$PRODUCT" == desktop ]]; then
        title='Start at sign-in?'
    fi

    menu::page select "$title" "$MENU_INDEX" Yes No

    STARTUP=true

    if (( MENU_INDEX == 1 )); then
        STARTUP=false
    fi
}

docker::confirm_page() {
    local name='Docker Engine' startup='at boot' groups=docker
    local -a fields=()

    if [[ "$PRODUCT" == desktop ]]; then
        name='Docker Desktop'
        startup='at sign-in'

        if docker::needs_kvm_group; then
            groups='docker, kvm'
        fi
    fi

    if [[ "$STARTUP" == false ]]; then
        startup='when used'
    fi

    fields+=(Install "$name" From "$DOCKER_ORIGIN" Start "$startup" Groups "$USER_NAME joins $groups")

    if (( ${#CONFLICTS[@]} )); then
        fields+=(Remove "${CONFLICTS[*]}")
    fi

    if [[ "$PRODUCT" == desktop && ! -e /dev/kvm ]]; then
        fields+=(Note 'virtualization is off, Desktop needs it')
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

    menu::page select 'Images, containers and volumes' "$MENU_INDEX" Keep Delete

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
        fields+=(Note 'cannot be undone')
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

docker::fetch_key() {
    local url="$1" file="$2" found

    docker::fetch "$url" > "$file" || cli::die "Could not download Docker's key."

    found="$(gpg --batch --show-keys --with-colons "$file" 2>/dev/null |
        awk -F: '$1 == "pub" { main = 1 } $1 == "fpr" && main { print $10; main = 0 }')"

    [[ "$found" == "$DOCKER_KEY_FINGERPRINT" ]] ||
        cli::die "Docker's key has the wrong fingerprint. Nothing was installed from Docker."
}

docker::download() {
    local label="$1" url="$2" file="$3" checksum="$4"

    [[ "$checksum" =~ ^[0-9a-f]{64}$ ]] || cli::die "No checksum for $label."
    common::download "$label" "$url" "$file" || cli::die "$label download failed."
    [[ "$(state::hash < "$file")" == "$checksum" ]] || cli::die "$label checksum mismatch."
}

docker::delete_file() {
    if [[ -f "$1" ]]; then
        common::run_privileged rm -f -- "$1"
        cli::success "deleted $1"
    fi
}

docker::install_desktop() {
    local file="$DOCKER_DESKTOP_FILE" record="$STATE_DIR/docker-desktop-package"
    local checksum sums

    sums="$(docker::fetch "$DESKTOP_URL/checksums.txt")" || cli::die 'Could not download the Docker Desktop checksums.'
    checksum="$(awk -v name="*$file" '$2 == name { print $1 }' <<< "$sums")"
    [[ -n "$checksum" ]] || cli::die "No checksum for $file."

    if [[ "$DESKTOP" == true && -f "$record" && "$(< "$record")" == "$checksum" ]]; then
        cli::detail 'Docker Desktop is up to date'

        return
    fi

    docker::download 'Docker Desktop' "$DESKTOP_URL/$file" "$TEMP_DIR/$file" "$checksum"

    # Desktop opens its terminal in gnome-terminal, which only GNOME is sure to have.
    if [[ "${XDG_CURRENT_DESKTOP:-}" != *GNOME* ]]; then
        packages::require gnome-terminal
    fi

    packages::sudo
    cli::run 'Docker Desktop install' distro::install_file "$TEMP_DIR/$file" || exit 1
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
        cli::run 'starts at boot' \
            common::run_privileged systemctl enable --now containerd.service docker.service || exit 1

        return
    fi

    # The socket wakes Docker up on the first docker command.
    cli::run 'does not start at boot' \
        common::run_privileged systemctl disable containerd.service docker.service || exit 1

    cli::run 'starts on the first docker command' \
        common::run_privileged systemctl enable --now docker.socket || exit 1
}

# Desktop is a service of your user, not of the system.
docker::user_service() {
    XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$UID}" systemctl --user "$@"
}

docker::set_desktop_startup() {
    local action=enable label='starts at sign-in'

    if [[ "$STARTUP" == false ]]; then
        action=disable
        label='does not start at sign-in'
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

    packages::require ca-certificates curl gpg
    distro::docker_add_repository

    if [[ "$PRODUCT" == engine ]]; then
        distro::docker_before_engine
        packages::install "${DOCKER_ENGINE[@]}"
        docker::join_group docker
        docker::set_engine_startup
    else
        distro::docker_before_desktop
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
        candidates+=("${DOCKER_ENGINE_ONLY[@]}")
        DATA_FOLDERS+=(/var/lib/docker /var/lib/containerd)
    fi

    if [[ "$REMOVE_ALL" == true ]]; then
        candidates+=("${DOCKER_SHARED[@]}")
    fi

    for package in "${candidates[@]}"; do
        if distro::has "$package"; then
            REMOVALS+=("$package")
        fi
    done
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

        # Arch packages leave enabled services behind. The socket would also start Docker again.
        cli::run 'stopped Docker Engine' common::run_privileged systemctl disable --now \
            docker.socket docker.service containerd.service || exit 1
    fi

    packages::remove "${REMOVALS[@]}"

    distro::docker_after_remove

    if [[ "$PRODUCT" != engine ]]; then
        state::forget docker-desktop-package

        if grep -qs '"credsStore"[[:space:]]*:[[:space:]]*"desktop"' "$HOME/.docker/config.json"; then
            cli::warn "Delete the credsStore line from $HOME/.docker/config.json, or docker login and pull will fail."
        fi
    fi

    if [[ "$REMOVE_ALL" == true ]]; then
        distro::docker_remove_repository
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

    (( ${#DOCKER_ENGINE[@]} )) || distro::unsupported
    docker::find_conflicts

    if [[ "$OPERATION" == remove || ( "$MODE" == menu && "$CAN_REMOVE" == true ) ]]; then
        docker::prepare_remove
    fi

    if [[ "$OPERATION" == install && "$MODE" != menu ]]; then
        PRODUCT="${PRODUCT:-engine}"

        if [[ "$PRODUCT" == desktop ]] && ! docker::supports_desktop; then
            cli::die "Docker Desktop does not support $DISTRO_NAME on $(uname -m)."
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
