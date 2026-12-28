#!/usr/bin/env bash
set -euo pipefail

source "$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/../lib/setup.sh"

TEMP_DIR=""
BOOT_STAGE=""
BACKUP_DIR=""
CHANGES_STARTED=false
TPM_DEVICE=auto
CRYPTTAB_NAME=""
CRYPTTAB_OPTIONS=""
CRYPTTAB_CHANGED=false
DRACUT_MODULES=()
BOOT_IMAGES=()
BOOT_KERNELS=()
BOOT_VMLINUZ=()
MODE=menu
APPROVED=false
DEVICE=''
UUID=''
POLICY=pcr7
ENROLL=true
NEEDS_BOOT_IMAGES=false
CRYPTTAB=/etc/crypttab
DRACUT_CONFIG=/etc/dracut.conf.d/90-dotfiles-tpm.conf

tpm::cleanup() {
    local status=$?

    screen::close

    if (( status != 0 )) && [[ "$CHANGES_STARTED" == true ]]; then
        cli::warn "Stopped partway. Check $CRYPTTAB and /boot before you reboot. Backup: $BACKUP_DIR"
    fi

    [[ -z "$BOOT_STAGE" ]] || rm -rf -- "$BOOT_STAGE" || true
    [[ -z "$TEMP_DIR" ]] || rm -rf -- "$TEMP_DIR" || true

    # The launcher hides the output of scripts that exit with 21 or 22.
    if [[ "$APPROVED" == true && ( "$status" == 21 || "$status" == 22 ) ]]; then
        exit 1
    fi
}

tpm::usage() {
    cli::usage './scripts/configure_tpm.sh [options]' 'Unlock a LUKS2 disk with the TPM at boot. Needs dracut.' \
        '--device DEVICE' 'LUKS2 disk to unlock' \
        '--pcr7' 'require unchanged Secure Boot (default)' \
        '--any-boot' 'any boot, including USB sticks' \
        '--yes' 'ask only for the passphrase' \
        '--status' 'show the current setup'
}

tpm::describe_device() {
    local device="$1" size mounts

    size="$(lsblk -dnro SIZE -- "$device" 2>/dev/null || true)"
    mounts="$(lsblk -nro MOUNTPOINT -- "$device" 2>/dev/null | awk 'NF' | sort -u | paste -sd ' ' || true)"

    printf '%s  %s  %s' "$device" "$size" "$mounts"
}

tpm::choose_device() {
    local device
    local -a devices=() labels=()

    mapfile -t devices < <(blkid -t TYPE=crypto_LUKS -o device)

    if (( ${#devices[@]} == 1 )); then
        DEVICE="${devices[0]}"

        return
    fi

    [[ "$MODE" != yes ]] || cli::die 'Several LUKS disks found. Pick one with --device.'

    for device in "${devices[@]}"; do
        labels+=("$(tpm::describe_device "$device")")
    done

    menu::page select 'Disk to unlock' 0 "${labels[@]}"
    [[ "$MENU_ACTION" == next ]] || menu::finish

    DEVICE="${devices[MENU_INDEX]}"
}

tpm::crypttab() {
    local file="$1" device="$2" uuid="$3"
    local line name source key options extra resolved option updated
    local matches=0
    local -a lines=() opts=()

    CRYPTTAB_CHANGED=false

    while IFS= read -r line || [[ -n "$line" ]]; do
        lines+=("$line")
        read -r name source key options extra <<< "$line"

        [[ -n "$name" && "$name" != \#* ]] || continue

        case "$source" in
            "UUID=$uuid") resolved="$device" ;;
            /dev/*) resolved="$(readlink -f -- "$source" || true)" ;;
            UUID=*|LABEL=*|PARTUUID=*|PARTLABEL=*) resolved="$(blkid -t "$source" -o device || true)" ;;
            *) continue ;;
        esac

        [[ "$resolved" == "$device" ]] || continue

        matches=$((matches + 1))
        [[ -z "$extra" || "$extra" == \#* ]] || cli::die "$CRYPTTAB has extra fields on the line for this disk."
        [[ "$key" == none || "$key" == - || -z "$key" ]] ||
            cli::die "$CRYPTTAB uses a key file for this disk. Only passphrase disks are supported."

        updated=""
        TPM_DEVICE=""
        IFS=, read -r -a opts <<< "$options"

        for option in "${opts[@]}"; do
            case "$option" in
                ''|-) continue ;;

                tpm2-device=*)
                    [[ -z "$TPM_DEVICE" ]] || cli::die "$CRYPTTAB sets tpm2-device twice for this disk."
                    TPM_DEVICE="${option#*=}"
                    [[ "$TPM_DEVICE" == auto || "$TPM_DEVICE" =~ ^/dev/tpmrm[0-9]+$ ]] ||
                        cli::die "Unsupported option in $CRYPTTAB: $option"
                ;;

                header=*) cli::die 'Detached LUKS headers are not supported.' ;;
                plain|swap|tmp|tmp=*) cli::die "$CRYPTTAB sets this disk up as plain, swap or tmp." ;;
            esac

            updated+="${updated:+,}$option"
        done

        if [[ -z "$TPM_DEVICE" ]]; then
            TPM_DEVICE=auto
            CRYPTTAB_CHANGED=true
            updated+="${updated:+,}tpm2-device=auto"
            lines[-1]="$name $source ${key:-none} $updated${extra:+ $extra}"
        fi

        CRYPTTAB_NAME="$name"
        CRYPTTAB_OPTIONS="$updated"
    done < "$file"

    [[ "$matches" -eq 1 ]] ||
        cli::die "Expected one line for $device in $CRYPTTAB, found $matches."

    if [[ "$CRYPTTAB_CHANGED" == true ]]; then
        printf '%s\n' "${lines[@]}"
    else
        cat -- "$file"
    fi
}

tpm::check_requirements() {
    local command_name

    # systemd-cryptenroll first shipped in systemd 248.
    if (( $(systemctl --version | awk 'NR == 1 { print int($2) }') < 248 )); then
        cli::die 'TPM unlock needs systemd 248 or newer. Nothing was changed.'
    fi

    # Check the machine first, so nothing gets installed where this cannot work.
    compgen -G '/dev/tpmrm*' >/dev/null || cli::die 'No TPM 2.0 found. Check your firmware settings.'
    [[ -f "$CRYPTTAB" && ! -L "$CRYPTTAB" ]] || cli::die "$CRYPTTAB is missing or a symlink."

    if [[ -z "$DEVICE" && -z "$(blkid -t TYPE=crypto_LUKS -o device || true)" ]]; then
        cli::die 'No LUKS disks found.'
    fi

    tpm::check_generator
    packages::require tpm diffutils

    for command_name in blkid lsblk readlink flock cryptsetup systemd-cryptenroll tpm2; do
        command -v "$command_name" >/dev/null 2>&1 || cli::die "Missing command: $command_name"
    done

    [[ -x /usr/lib/systemd/systemd-cryptsetup || -x /lib/systemd/systemd-cryptsetup ]] ||
        cli::die 'Missing systemd-cryptsetup.'
}

tpm::check_generator() {
    command -v dracut >/dev/null 2>&1 ||
        cli::die 'dracut is not installed. This script only supports dracut.'

    if command -v dpkg-query >/dev/null 2>&1 &&
        [[ "$(dpkg-query -W -f='${Status}' initramfs-tools 2>/dev/null || true)" == 'install ok installed' ]]; then
        cli::die 'This system uses initramfs-tools. This script only supports dracut.'
    fi
}

tpm::probe_device() {
    local node="$TPM_DEVICE"
    local -a candidates=(/dev/tpmrm*)

    if [[ "$node" == auto ]]; then
        (( ${#candidates[@]} == 1 )) || cli::die "Several TPMs found. Set tpm2-device in $CRYPTTAB."
        node="${candidates[0]}"
    fi

    [[ -c "$node" ]] || cli::die "Not a TPM: $node"
    tpm2 getcap -T "device:$node" properties-fixed >/dev/null 2>&1 || cli::die "$node does not respond."
}

tpm::needs_initramfs() {
    local uuid="$1" cmdline

    case ",$CRYPTTAB_OPTIONS," in
        *,force,*|*,initramfs,*|*,x-initrd.attach,*) return 0 ;;
    esac

    local uuid_pattern="(^|[[:space:]])(rd\.)?luks\.(uuid=(luks-)?$uuid([[:space:]]|$)|name=$uuid=)"

    if grep -qE "$uuid_pattern" /proc/cmdline; then
        return 0
    fi

    cmdline="$(dracut --print-cmdline --add crypt)" ||
        cli::die 'dracut --print-cmdline failed.'

    grep -qE "$uuid_pattern" <<< "$cmdline"
}

tpm::check_dracut_modules() {
    local modules module

    command -v lsinitrd >/dev/null 2>&1 || cli::die 'Missing command: lsinitrd'

    modules="$(dracut --list-modules)"
    DRACUT_MODULES=(systemd crypt)

    if grep -qxE '[[:space:]]*systemd-cryptsetup[[:space:]]*' <<< "$modules"; then
        DRACUT_MODULES+=(systemd-cryptsetup)
    fi

    DRACUT_MODULES+=(tpm2-tss)

    for module in "${DRACUT_MODULES[@]}"; do
        grep -qxE "[[:space:]]*${module}[[:space:]]*" <<< "$modules" ||
            cli::die "Missing dracut module: $module"
    done
}

tpm::find_boot_images() {
    local boot_dir="$1" modules_dir="$2" running_kernel="$3" efi_dir="${4:-/efi}"
    local image filename kernel label modules module_dir owner mode
    local -A seen=()

    for image in "$boot_dir"/EFI/Linux/*.efi "$boot_dir"/efi/EFI/Linux/*.efi "$efi_dir"/EFI/Linux/*.efi; do
        [[ ! -e "$image" ]] || cli::die 'Unified kernel images are not supported.'
    done

    BOOT_IMAGES=()
    BOOT_KERNELS=()
    BOOT_VMLINUZ=()

    for image in "$boot_dir"/initrd.img-* "$boot_dir"/initramfs-*.img; do
        [[ -e "$image" || -L "$image" ]] || continue
        filename="${image##*/}"

        case "$filename" in
            initrd.img-*) kernel="${filename#initrd.img-}" ;;

            initramfs-*)
                kernel="${filename#initramfs-}"
                kernel="${kernel%.img}"
            ;;
        esac

        label="$kernel"

        # Arch names boot files after the package, such as "linux", instead of the version.
        if [[ ! -d "$modules_dir/$kernel" ]]; then
            for module_dir in "$modules_dir"/*; do
                if [[ -f "$module_dir/pkgbase" && "$(< "$module_dir/pkgbase")" == "$label" ]]; then
                    kernel="${module_dir##*/}"
                fi
            done
        fi

        [[ "$kernel" =~ ^[a-zA-Z0-9._+-]+$ && "$kernel" != 0-rescue-* && -d "$modules_dir/$kernel" ]] || continue
        [[ -f "$image" && -s "$image" && ! -L "$image" ]] || cli::die "$image is empty or not a regular file."
        read -r owner mode < <(stat -c '%u %a' -- "$image") || cli::die "Could not inspect $image."
        [[ "$owner" == 0 ]] || cli::die "$image is not owned by root."
        (( (8#$mode & 022) == 0 )) || cli::die "$image is writable by other users."
        [[ -z "${seen[$kernel]+found}" ]] || cli::die "Several boot images found for $kernel."

        modules="$(lsinitrd -m "$image")" || cli::die "Could not inspect $image."
        grep -qxE '[[:space:]]*base[[:space:]]*' <<< "$modules" ||
            cli::die "$image was not built by dracut."

        seen["$kernel"]=true
        BOOT_KERNELS+=("$kernel")
        BOOT_VMLINUZ+=("vmlinuz-$label")
        BOOT_IMAGES+=("$image")
    done

    [[ -n "${seen[$running_kernel]+found}" ]] ||
        cli::die "No boot image found for the running kernel, $running_kernel."

    for module_dir in "$modules_dir"/*; do
        kernel="${module_dir##*/}"
        [[ -f "$module_dir/vmlinuz" || -f "$boot_dir/vmlinuz-$kernel" ]] || continue

        [[ -n "${seen[$kernel]+found}" ]] ||
            cli::die "No boot image found for $kernel."
    done
}

tpm::boot_image_state() {
    stat -c '%n:%d:%i:%s:%f:%y:%z' -- "${BOOT_IMAGES[@]}"
}

tpm::check_boot_references() {
    local boot_dir="$1" uuid="$2" path index
    local -a configs=()

    for path in "$boot_dir"/grub/grub.cfg "$boot_dir"/grub2/grub.cfg "$boot_dir"/loader/entries/*.conf; do
        [[ ! -f "$path" ]] || configs+=("$path")
    done

    (( ${#configs[@]} )) || cli::die 'No GRUB or boot loader entries found in /boot.'

    for index in "${!BOOT_IMAGES[@]}"; do
        if ! awk -v vmlinuz="${BOOT_VMLINUZ[index]}" -v image="${BOOT_IMAGES[index]##*/}" -v uuid="$uuid" '
            function finish_entry() {
                if (active && !found) invalid = 1
                active = found = 0
            }

            FNR == 1 { finish_entry() }

            $1 ~ /^linux(efi|16)?$/ {
                finish_entry()
                path = $2
                sub(/^.*\//, "", path)
                if (path != vmlinuz) next
                seen = active = 1

                for (i = 3; i <= NF; i++) {
                    arg = $i
                    sub(/^rd\./, "", arg)
                    if (arg == "luks=0" || arg == "luks.crypttab=0" ||
                        index(arg, "luks.options=" uuid "=") == 1) invalid = 1
                }
            }

            active && $1 ~ /^initrd(efi|16)?$/ {
                for (i = 2; i <= NF; i++) {
                    if ($i == "/" image || $i == "/boot/" image) found = 1
                }
            }

            END { finish_entry(); if (invalid || !seen) exit 1 }
        ' "${configs[@]}"; then
            cli::die "${BOOT_IMAGES[index]} is not in the boot entries, or a kernel argument overrides $CRYPTTAB."
        fi
    done
}

tpm::initramfs_ready() (
    local image="$1" device="$2" uuid="$3"
    local expected_name="$CRYPTTAB_NAME" expected_options="$CRYPTTAB_OPTIONS"
    local modules module

    [[ -s "$image" ]] || return 1
    modules="$(lsinitrd -m "$image")" || return 1

    for module in "${DRACUT_MODULES[@]}"; do
        grep -qxE "[[:space:]]*${module}[[:space:]]*" <<< "$modules" || return 1
    done

    lsinitrd -f etc/crypttab "$image" > "$TEMP_DIR/initramfs.crypttab" || return 1
    tpm::crypttab "$TEMP_DIR/initramfs.crypttab" "$device" "$uuid" > /dev/null 2>&1 || return 1

    [[ "$CRYPTTAB_CHANGED" == false && "$CRYPTTAB_NAME" == "$expected_name" && "$CRYPTTAB_OPTIONS" == "$expected_options" ]]
)

tpm::stage_boot_images() {
    local boot_dir="$1" device="$2" uuid="$3" index image staged

    BOOT_STAGE="$(mktemp -d "$boot_dir/.dotfiles-tpm.XXXXXXXX")"

    for index in "${!BOOT_IMAGES[@]}"; do
        image="${BOOT_IMAGES[index]}"
        staged="$BOOT_STAGE/${image##*/}"

        # Dracut reads /etc/crypttab, so show it the new one without touching the real file.
        cli::run "boot image ${BOOT_KERNELS[index]}" \
            unshare --mount --propagation private -- bash -c '
            set -eu
            mount --bind "$1" /etc/crypttab
            shift
            exec dracut "$@"
        ' bash "$TEMP_DIR/crypttab" --rebuild "$BACKUP_DIR/${image##*/}" --no-uefi \
            --add "${DRACUT_MODULES[*]}" --kver "${BOOT_KERNELS[index]}" "$staged" ||
            cli::die "dracut failed. Your disk and /boot are unchanged."

        tpm::initramfs_ready "$staged" "$device" "$uuid" ||
            cli::die "The new boot image failed its check. Your disk and /boot are unchanged."
        cp --attributes-only --preserve=all -- "$image" "$staged"
    done
}

tpm::assert_unchanged() {
    local path="$1" original="$2"

    if [[ ! -L "$path" ]]; then
        if [[ -e "$original" ]]; then
            cmp -s -- "$path" "$original" && return 0
        else
            [[ ! -e "$path" ]] && return 0
        fi
    fi

    cli::die "$path changed during setup.${BACKUP_DIR:+ Backup: $BACKUP_DIR}"
}

tpm::publish_boot_images() {
    local image

    for image in "${BOOT_IMAGES[@]}"; do
        tpm::assert_unchanged "$image" "$BACKUP_DIR/${image##*/}"
        mv -fT -- "$BOOT_STAGE/${image##*/}" "$image" ||
            cli::die "Could not replace $image."

        cli::success "$image"
    done
}

tpm::status() {
    if [[ -e "$CRYPTTAB" && ! -r "$CRYPTTAB" ]]; then
        printf 'Check with sudo\n'
    elif [[ -f "$CRYPTTAB" ]] && awk '!/^[[:space:]]*#/ && $4 ~ /(^|,)tpm2-device=/ { found = 1 } END { exit !found }' "$CRYPTTAB"; then
        printf 'Installed\n'
    else
        printf 'Not installed\n'
    fi
}

tpm::inspect_device() {
    [[ -b "$DEVICE" ]] || cli::die "Not a block device: $DEVICE"
    DEVICE="$(readlink -f -- "$DEVICE")"

    cryptsetup isLuks --type luks2 "$DEVICE" || cli::die "$DEVICE is not a LUKS2 disk."

    UUID="$(cryptsetup luksUUID "$DEVICE")"
    [[ "$UUID" =~ ^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$ ]] ||
        cli::die 'Could not read the LUKS UUID.'

    umask 077
    TEMP_DIR="$(mktemp -d /etc/.dotfiles-tpm.XXXXXXXX)"

    cp -a -- "$CRYPTTAB" "$TEMP_DIR/crypttab.original"
    tpm::crypttab "$TEMP_DIR/crypttab.original" "$DEVICE" "$UUID" > "$TEMP_DIR/crypttab"
    tpm::probe_device
}

tpm::is_enrolled() {
    local slots

    slots="$(LC_ALL=C SYSTEMD_COLORS=0 systemd-cryptenroll "$DEVICE")" ||
        cli::die "Could not read the key slots of $DEVICE."

    grep -qE '^[[:space:]]*[0-9]+[[:space:]]+tpm2[[:space:]]*$' <<< "$slots"
}

tpm::inspect_enrollment() {
    HAS_KEY=false
    tpm::is_enrolled || return 0

    HAS_KEY=true

    if [[ "$MODE" == yes ]]; then
        printf '%s already has a TPM key. Nothing changed.\n' "$DEVICE"

        exit 0
    fi
}

tpm::check_dracut_config() {
    [[ ! -L "$DRACUT_CONFIG" ]] || cli::die "Expected a regular file: $DRACUT_CONFIG"
    [[ -e "$DRACUT_CONFIG" ]] || return 0
    [[ -f "$DRACUT_CONFIG" ]] || cli::die "Expected a regular file: $DRACUT_CONFIG"

    cp -a -- "$DRACUT_CONFIG" "$TEMP_DIR/dracut.conf.original"

    case "$(< "$TEMP_DIR/dracut.conf.original")" in
        'add_dracutmodules+=" systemd crypt tpm2-tss "') ;;
        'add_dracutmodules+=" systemd crypt systemd-cryptsetup tpm2-tss "') ;;
        *) cli::die "$DRACUT_CONFIG has your own changes. Move it away first." ;;
    esac
}

tpm::inspect_boot() {
    tpm::needs_initramfs "$UUID" || return 0

    NEEDS_BOOT_IMAGES=true

    command -v unshare >/dev/null 2>&1 || cli::die 'Missing command: unshare'
    tpm::check_dracut_modules
    tpm::check_dracut_config
    tpm::find_boot_images /boot /lib/modules "$(uname -r)"
    tpm::check_boot_references /boot "$UUID"

    BOOT_IMAGE_STATE="$(tpm::boot_image_state)" || cli::die 'Could not read the boot images.'
}

# A kernel update may have run while the review page was open.
tpm::recheck() {
    tpm::assert_unchanged "$CRYPTTAB" "$TEMP_DIR/crypttab.original"
    [[ "$NEEDS_BOOT_IMAGES" == true ]] || return 0

    tpm::assert_unchanged "$DRACUT_CONFIG" "$TEMP_DIR/dracut.conf.original"
    tpm::find_boot_images /boot /lib/modules "$(uname -r)"
    tpm::check_boot_references /boot "$UUID"

    [[ "$(tpm::boot_image_state)" == "$BOOT_IMAGE_STATE" ]] ||
        cli::die 'The boot images changed in the meantime. Run this again.'
}

tpm::key_page() {
    local -a choices=(pcr7 any) labels=('Secure Boot unchanged' 'Any boot')
    local -a MENU_DETAILS=('' 'USB sticks too')

    if [[ "$HAS_KEY" == true ]]; then
        choices=(keep "${choices[@]}")
        labels=('Keep current key' "${labels[@]}")
        MENU_DETAILS=('' "${MENU_DETAILS[@]}")
    fi

    menu::page select 'Unlock the disk' "$MENU_INDEX" "${labels[@]}"

    ENROLL=true
    POLICY="${choices[MENU_INDEX]}"

    if [[ "$POLICY" == keep ]]; then
        ENROLL=false
    fi
}

tpm::confirm_page() {
    local file label=Edit MENU_CAREFUL=true MENU_ACCEPT=Continue
    local -a files=() fields=(Disk "$(tpm::describe_device "$DEVICE")")

    case "$POLICY" in
        keep) fields+=(Unlock 'current TPM key') ;;
        any) fields+=(Unlock 'any boot, USB sticks too') ;;
        *) fields+=(Unlock 'Secure Boot unchanged') ;;
    esac

    if [[ "$CRYPTTAB_CHANGED" == true ]]; then
        files+=("$CRYPTTAB")
    fi

    if [[ "$NEEDS_BOOT_IMAGES" == true ]]; then
        files+=("$DRACUT_CONFIG" "${BOOT_IMAGES[@]}")
    fi

    for file in "${files[@]}"; do
        fields+=("$label" "$file")
        label=''
    done

    menu::confirm 'Set up TPM disk unlock' "${fields[@]}" Backup /root
}

tpm::page() {
    if (( $1 == 0 )) && [[ "$MODE" != yes ]]; then
        tpm::key_page
    else
        tpm::confirm_page
    fi
}

tpm::back_up() {
    local image

    BACKUP_DIR="$(mktemp -d /root/tpm-setup-backup.XXXXXXXX)"
    cp -a -- "$TEMP_DIR/crypttab.original" "$BACKUP_DIR/crypttab"

    if [[ -e "$TEMP_DIR/dracut.conf.original" ]]; then
        cp -a -- "$TEMP_DIR/dracut.conf.original" "$BACKUP_DIR/dracut.conf"
    fi

    if [[ "$NEEDS_BOOT_IMAGES" == true ]]; then
        for image in "${BOOT_IMAGES[@]}"; do
            cp -a -- "$image" "$BACKUP_DIR/${image##*/}"
        done
    fi

    cryptsetup luksHeaderBackup "$DEVICE" --header-backup-file "$BACKUP_DIR/luks-header.img"
    cli::success "backup in $BACKUP_DIR"
}

tpm::enroll() {
    local -a options=("--tpm2-device=$TPM_DEVICE")

    if [[ "$POLICY" == pcr7 ]]; then
        options+=(--tpm2-pcrs=7)
    fi

    # This asks for the disk passphrase.
    systemd-cryptenroll "${options[@]}" "$DEVICE" ||
        cli::die "Could not add the TPM key. $CRYPTTAB and /boot are unchanged."

    cli::success 'TPM key'
}

tpm::write_crypttab() {
    # Copy first to keep the owner and mode.
    cp -a -- "$BACKUP_DIR/crypttab" "$TEMP_DIR/crypttab.new"
    cat -- "$TEMP_DIR/crypttab" > "$TEMP_DIR/crypttab.new"

    mv -fT -- "$TEMP_DIR/crypttab.new" "$CRYPTTAB" || cli::die "Could not write $CRYPTTAB."
    cli::success "$CRYPTTAB"
}

tpm::write_dracut_config() {
    tpm::assert_unchanged "$DRACUT_CONFIG" "$BACKUP_DIR/dracut.conf"

    install -d -m 0755 -- "${DRACUT_CONFIG%/*}"
    printf 'add_dracutmodules+=" %s "\n' "${DRACUT_MODULES[*]}" > "$TEMP_DIR/dracut.conf"
    chmod 0644 "$TEMP_DIR/dracut.conf"

    mv -fT -- "$TEMP_DIR/dracut.conf" "$DRACUT_CONFIG" ||
        cli::die "Could not write $DRACUT_CONFIG."

    cli::success "$DRACUT_CONFIG"
}

# Build and check the new boot images before enrolling, so a failed build changes nothing.
tpm::apply() {
    local image

    tpm::recheck
    tpm::back_up

    if [[ "$NEEDS_BOOT_IMAGES" == true ]]; then
        tpm::stage_boot_images /boot "$DEVICE" "$UUID"

        for image in "${BOOT_IMAGES[@]}"; do
            tpm::assert_unchanged "$image" "$BACKUP_DIR/${image##*/}"
        done
    fi

    tpm::assert_unchanged "$CRYPTTAB" "$BACKUP_DIR/crypttab"

    if [[ "$ENROLL" == true ]]; then
        tpm::enroll
    fi

    CHANGES_STARTED=true

    if [[ "$ENROLL" == true ]]; then
        tpm::assert_unchanged "$CRYPTTAB" "$BACKUP_DIR/crypttab"
    fi

    if [[ "$CRYPTTAB_CHANGED" == true ]]; then
        tpm::write_crypttab
    fi

    if [[ "$NEEDS_BOOT_IMAGES" == true ]]; then
        tpm::write_dracut_config
        tpm::publish_boot_images
    fi
}

tpm::parse_args() {
    while (( $# )); do
        case "$1" in
            --yes) MODE=yes ;;
            --pcr7) POLICY=pcr7 ;;
            --any-boot) POLICY=any ;;

            --device)
                [[ -n "${2:-}" && "$2" != -* ]] || cli::die '--device needs a path.'
                DEVICE="$2"
                shift
            ;;

            # The launcher's screen was closed before sudo asked for a password.
            --elevated) SCREEN_OPEN=false ;;

            *) cli::die "Unknown option: $1" ;;
        esac

        shift
    done
}

tpm::run_as_root() {
    local -a menu_flag=()

    if [[ "$UI_EMBEDDED" == true ]]; then
        menu_flag=(--from-menu)
    fi

    screen::close

    exec sudo -- "$0" "${menu_flag[@]}" "$@" --elevated
}

main() {
    case "${1:-}" in
        -h|--help)
            tpm::usage

            return
        ;;

        --status)
            common::require_linux
            tpm::status

            return
        ;;
    esac

    tpm::parse_args "$@"
    common::require_linux

    if (( EUID != 0 )); then
        tpm::run_as_root "$@"
    fi

    exec 9> /run/lock/dotfiles-setup-tpm.lock
    flock -n 9 || cli::die 'Another TPM setup is running.'

    trap tpm::cleanup EXIT
    trap 'exit 129' HUP
    trap 'exit 130' INT
    trap 'exit 143' TERM

    if [[ "$MODE" != yes ]]; then
        menu::require_terminal 'Use --yes to run without it.'
    fi

    # Package installation prints to the normal screen, before the menu opens.
    screen::close
    cli::start 'TPM disk unlock'
    tpm::check_requirements

    if [[ "$MODE" == yes ]]; then
        MENU_AUTO=true
    else
        screen::open
    fi

    if [[ -z "$DEVICE" ]]; then
        tpm::choose_device
    fi

    tpm::inspect_device
    tpm::inspect_enrollment
    tpm::inspect_boot
    menu::walk tpm::page
    menu::finish
    APPROVED=true

    if [[ "$UI_EMBEDDED" == true ]]; then
        cli::start 'TPM disk unlock'
    fi

    tpm::apply
    cli::detail 'Reboot to test it.'
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
