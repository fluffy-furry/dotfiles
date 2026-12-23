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
TPM_MENU_RESULT=0

tpm::cleanup() {
    local status=$?

    if (( status != 0 )) && [[ "$CHANGES_STARTED" == true ]]; then
        cli::warn "TPM or boot changes may be in place. Review before rebooting. Backups: $BACKUP_DIR"
    fi

    [[ -z "$BOOT_STAGE" ]] || rm -rf -- "$BOOT_STAGE" || true
    [[ -z "$TEMP_DIR" ]] || rm -rf -- "$TEMP_DIR" || true

    # A failed utility can return a menu exit code. Reserve those codes for explicit menu choices.
    if [[ "$UI_EMBEDDED" == true ]]; then
        case "$status" in
            0) exit "$TPM_MENU_RESULT" ;;
            20|21|22|23) exit 1 ;;
        esac
    fi
}

tpm::usage() {
    cli::usage 'sudo ./scripts/configure_tpm.sh [options]' 'Enroll a LUKS2 volume for TPM2 unlock.' \
        '    --status'        'check crypttab settings without probing disks' \
        '    --device DEVICE' 'select a LUKS2 block device without the device picker' \
        '    --pcr7'          'bind to PCR 7 (default: systemd policy)' \
        '    --yes'           'apply without the final confirmation'

    printf '\n'
    cli::detail 'Without a terminal, use --device and --yes to enroll a new device.'
    cli::detail 'Existing enrollments are left unchanged without a terminal.'
    cli::detail 'LUKS credentials may still be required.'
    printf '\n'
    cli::detail 'Requires an existing dracut setup.'
    cli::detail 'Early-boot updates support standalone /boot initramfs images only.'
}

tpm::choose() {
    local MENU_BACK_LABEL=Cancel

    [[ -t 0 && -t 2 ]] || cli::die 'Menu selection needs terminal stdin and stderr.'

    # Only the index goes to stdout. The device picker captures it in a subshell.
    menu::page select "$1" 0 "${@:2}"
    [[ "$MENU_KEY" != eof ]] || cli::die 'Input ended before a menu choice was made.'
    [[ "$MENU_ACTION" == next ]] || return 2

    printf '%s\n' "$((MENU_INDEX + 1))"
}

# Prompt status 2 is a deliberate decline; other failures remain errors.
tpm::finish_prompt() {
    (( $1 == 2 )) || return "$1"
    cli::outcome 'Cancelled' 'No enrollment or boot changes.' >&2
    TPM_MENU_RESULT=20
}

tpm::unchanged() {
    cli::outcome 'Unchanged' 'Kept the existing TPM enrollment, crypttab and dracut settings.'
    TPM_MENU_RESULT=23
}

tpm::confirm_changes() {
    local MENU_BACK_LABEL=Cancel

    [[ -t 0 && -t 2 ]] || cli::die 'Confirmation needs terminal stdin and stderr. Use --yes to skip it.'

    local MENU_QUESTION='Apply enrollment and boot changes?' MENU_AUTO=false
    menu::review 'TPM2 disk unlock' "$@"
    [[ "$MENU_KEY" != eof ]] || cli::die 'Input ended before confirmation; no changes were applied.'
    [[ "$MENU_ACTION" == apply ]] || return 2
}

tpm::device_row() {
    local device="$1" width="$2" label info size type mounts first=true seen=$'\n'
    local device_size=- device_type=- mount_list=''

    printf -v label '%q' "$device"
    if info="$(lsblk -nro SIZE,TYPE,MOUNTPOINT -- "$device" 2>/dev/null)"; then
        # Only the first row describes the device; child mappings supply mount points.
        while read -r size type mounts; do
            if [[ "$first" == true ]]; then
                device_size="${size:--}"
                device_type="${type:--}"
                first=false
            fi

            if [[ -n "$mounts" && "$seen" != *$'\n'"$mounts"$'\n'* ]]; then
                seen+="$mounts"$'\n'
                mount_list+="${mount_list:+, }$mounts"
            fi
        done <<< "$info"
    fi

    printf '%-*s  %s %s' "$width" "$label" "$device_size" "$device_type"
    if [[ -n "$mount_list" ]]; then
        printf '  Mounted at: %s' "$mount_list"
    fi
}

tpm::choose_device() {
    local choice device label row width=0
    local -a candidates=() rows=()

    mapfile -t candidates < <(blkid -t TYPE=crypto_LUKS -o device)

    (( ${#candidates[@]} )) || cli::die 'No LUKS devices found.'
    [[ -t 0 && -t 2 ]] || cli::die 'Device selection needs terminal stdin and stderr. Use --device to skip it.'

    for device in "${candidates[@]}"; do
        printf -v label '%q' "$device"
        if (( ${#label} > width )); then
            width=${#label}
        fi
    done
    # Don't pad every row to match unusually long device paths.
    (( width <= 24 )) || width=24

    for device in "${candidates[@]}"; do
        row="$(tpm::device_row "$device" "$width")"
        rows+=("${row//[[:cntrl:]]/?}")
    done

    choice="$(tpm::choose 'Select a LUKS volume' "${rows[@]}")" || return "$?"

    printf '%s\n' "${candidates[choice - 1]}"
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
        [[ -z "$extra" || "$extra" == \#* ]] || cli::die 'Unexpected fields in the selected crypttab entry.'
        [[ "$key" == none || "$key" == - || -z "$key" ]] ||
            cli::die 'The selected entry uses a key file; review its unlock policy manually first.'

        updated=""
        TPM_DEVICE=""
        IFS=, read -r -a opts <<< "$options"

        for option in "${opts[@]}"; do
            case "$option" in
                ''|-) continue ;;

                tpm2-device=*)
                    [[ -z "$TPM_DEVICE" ]] || cli::die 'The selected crypttab entry has duplicate TPM device options.'
                    TPM_DEVICE="${option#*=}"
                    [[ "$TPM_DEVICE" == auto || "$TPM_DEVICE" =~ ^/dev/tpmrm[0-9]+$ ]] ||
                        cli::die "Review the existing TPM device option before continuing: $option"
                ;;

                header=*) cli::die 'Detached LUKS headers are not supported.' ;;
                plain|swap|tmp|tmp=*) cli::die 'Refusing an entry configured as plain, swap, or temporary storage.' ;;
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
        cli::die "Expected one existing crypttab entry for $device; found $matches. No entry was added or guessed."

    if [[ "$CRYPTTAB_CHANGED" == true ]]; then
        printf '%s\n' "${lines[@]}"
    else
        cat -- "$file"
    fi
}

tpm::check_requirements() {
    local command_name devices

    for command_name in blkid lsblk readlink flock cryptsetup systemd-cryptenroll tpm2; do
        command -v "$command_name" >/dev/null 2>&1 ||
            cli::die "Missing required command: $command_name. Install it with your package manager, then rerun."
    done

    [[ -x /usr/lib/systemd/systemd-cryptsetup || -x /lib/systemd/systemd-cryptsetup ]] ||
        cli::die 'The systemd-cryptsetup executable is missing.'
    compgen -G '/dev/tpmrm*' >/dev/null || cli::die 'No TPM2 resource-manager device found. Check firmware TPM settings.'

    devices="$(systemd-cryptenroll --tpm2-device=list)" || return "$?"
    [[ -z "$devices" ]] || cli::detail "$devices"
}

tpm::check_generator() {
    command -v dracut >/dev/null 2>&1 ||
        cli::die 'Dracut must already be configured as your initramfs generator. This script will not switch it.'

    if command -v dpkg-query >/dev/null 2>&1 &&
        [[ "$(dpkg-query -W -f='${Status}' initramfs-tools 2>/dev/null || true)" == 'install ok installed' ]]; then
        cli::die 'initramfs-tools is installed. This script does not switch initramfs generators.'
    fi
}

tpm::probe_device() {
    local node="$TPM_DEVICE"
    local -a candidates=(/dev/tpmrm*)

    if [[ "$node" == auto ]]; then
        (( ${#candidates[@]} == 1 )) || cli::die 'Multiple TPM resource managers; set the required tpm2-device in crypttab.'
        node="${candidates[0]}"
    fi

    [[ -c "$node" ]] || cli::die "Not a TPM resource-manager device: $node"
    tpm2 getcap -T "device:$node" properties-fixed >/dev/null || cli::die "Could not communicate with TPM at $node."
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
        cli::die 'Could not determine which LUKS volumes dracut needs at early boot.'

    grep -qE "$uuid_pattern" <<< "$cmdline"
}

tpm::check_dracut_modules() {
    local modules module

    command -v lsinitrd >/dev/null 2>&1 || cli::die 'Missing lsinitrd. Install it with your package manager, then rerun.'

    modules="$(dracut --list-modules)"
    DRACUT_MODULES=(systemd crypt)

    if grep -qxE '[[:space:]]*systemd-cryptsetup[[:space:]]*' <<< "$modules"; then
        DRACUT_MODULES+=(systemd-cryptsetup)
    fi

    DRACUT_MODULES+=(tpm2-tss)

    for module in "${DRACUT_MODULES[@]}"; do
        grep -qxE "[[:space:]]*${module}[[:space:]]*" <<< "$modules" ||
            cli::die "Missing dracut module: $module. Install your distribution's dracut modules, then rerun."
    done
}

tpm::find_boot_images() {
    local boot_dir="$1" modules_dir="$2" running_kernel="$3" efi_dir="${4:-/efi}"
    local image filename kernel modules module_dir owner mode
    local -A seen=()

    for image in "$boot_dir"/EFI/Linux/*.efi "$boot_dir"/efi/EFI/Linux/*.efi "$efi_dir"/EFI/Linux/*.efi; do
        [[ ! -e "$image" ]] || cli::die 'Unified kernel images are not supported by this script.'
    done

    BOOT_IMAGES=()
    BOOT_KERNELS=()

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

        [[ "$kernel" =~ ^[a-zA-Z0-9._+-]+$ && "$kernel" != 0-rescue-* && -d "$modules_dir/$kernel" ]] || continue
        [[ -f "$image" && -s "$image" && ! -L "$image" ]] || cli::die "Expected a regular initramfs file: $image"
        read -r owner mode < <(stat -c '%u %a' -- "$image") || cli::die "Could not inspect $image."
        [[ "$owner" == 0 ]] || cli::die "Expected a root-owned initramfs file: $image"
        (( (8#$mode & 022) == 0 )) || cli::die "Refusing a group- or world-writable initramfs file: $image"
        [[ -z "${seen[$kernel]+found}" ]] || cli::die "Multiple initramfs paths for $kernel. Review the boot layout manually."

        modules="$(lsinitrd -m "$image")" || cli::die "Could not inspect $image."
        grep -qxE '[[:space:]]*base[[:space:]]*' <<< "$modules" ||
            cli::die "Could not identify $image as a dracut image. This script will not replace it."

        seen["$kernel"]=true
        BOOT_KERNELS+=("$kernel")
        BOOT_IMAGES+=("$image")
    done

    [[ -n "${seen[$running_kernel]+found}" ]] ||
        cli::die "No supported standalone dracut image for the running kernel: $running_kernel"

    for module_dir in "$modules_dir"/*; do
        kernel="${module_dir##*/}"
        [[ -f "$module_dir/vmlinuz" || -f "$boot_dir/vmlinuz-$kernel" ]] || continue

        [[ -n "${seen[$kernel]+found}" ]] ||
            cli::die "No supported standalone dracut image for installed kernel $kernel."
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

    (( ${#configs[@]} )) || cli::die 'No supported GRUB or Boot Loader Specification configuration found.'

    for index in "${!BOOT_IMAGES[@]}"; do
        if ! awk -v kernel="${BOOT_KERNELS[index]}" -v image="${BOOT_IMAGES[index]##*/}" -v uuid="$uuid" '
            function finish_entry() {
                if (active && !found) invalid = 1
                active = found = 0
            }

            FNR == 1 { finish_entry() }

            $1 ~ /^linux(efi|16)?$/ {
                finish_entry()
                path = $2
                sub(/^.*\//, "", path)
                if (path != "vmlinuz-" kernel) next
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
            cli::die "Could not confirm ${BOOT_IMAGES[index]} in the boot entries, or a LUKS boot argument conflicts." \
                'Review the boot configuration manually.'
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

        cli::step "Building and checking the staged image for ${BOOT_KERNELS[index]}"

        # Let dracut filter the proposed crypttab normally without changing the live file.
        unshare --mount --propagation private -- bash -c '
            set -eu
            mount --bind "$1" /etc/crypttab
            shift
            exec dracut "$@"
        ' bash "$TEMP_DIR/crypttab" --rebuild "$BACKUP_DIR/${image##*/}" --no-uefi \
            --add "${DRACUT_MODULES[*]}" --kver "${BOOT_KERNELS[index]}" "$staged" ||
            cli::die "Dracut failed to stage $image. No boot images or enrollment were changed."

        tpm::initramfs_ready "$staged" "$device" "$uuid" ||
            cli::die "Could not verify the staged image for $image. No boot images or enrollment were changed."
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

    cli::die "$path changed during setup. Review the current configuration.${BACKUP_DIR:+ Backups: $BACKUP_DIR}"
}

tpm::publish_boot_images() {
    local image

    for image in "${BOOT_IMAGES[@]}"; do
        tpm::assert_unchanged "$image" "$BACKUP_DIR/${image##*/}"
        mv -fT -- "$BOOT_STAGE/${image##*/}" "$image" ||
            cli::die "Could not publish $image. Some changes may be in place. Boot images and configuration backups: $BACKUP_DIR"
    done
}

tpm::status() {
    if [[ ! -e /etc/crypttab && ! -L /etc/crypttab ]]; then
        printf 'No crypttab\n'
    elif [[ ! -f /etc/crypttab || ! -r /etc/crypttab || -L /etc/crypttab ]]; then
        printf 'Check crypttab permissions\n'
    elif awk '!/^[[:space:]]*#/ && $4 ~ /(^|,)tpm2-device=/ { found=1 } END { exit !found }' /etc/crypttab; then
        printf 'TPM option in crypttab\n'
    else
        printf 'No TPM option in crypttab\n'
    fi
    printf '  Enrollment: not checked. Select a volume to inspect it with sudo.\n'
}

tpm::policy_page() {
    local MENU_QUESTION='Continue to volume selection?' MENU_ACCEPT='Select volume with sudo'
    local -a policies=('Systemd default' 'Bind to PCR 7')

    if (( $1 == 0 )); then
        menu::page select 'TPM2 PCR policy' "$MENU_INDEX" "${policies[@]}"
        policy_index=$MENU_INDEX
        return
    fi
    menu::review 'TPM2 disk unlock' 'PCR policy' "${policies[policy_index]}" \
        'Next step' 'Inspect LUKS2 volumes with sudo' \
        Confirmation 'Review enrollment and boot changes separately' \
        Recovery 'Keep your recovery key handy'
}

tpm::launch() {
    local policy_index=0
    local -a args=(--volume-menu) program=("$0")

    menu::wizard menu 'TPM2 disk unlock' 'Select volume' tpm::policy_page 1
    (( policy_index == 0 )) || args+=(--pcr7)
    (( EUID == 0 )) || program=(sudo -- "$0")
    exec "${program[@]}" "${args[@]}"
}

main() {
    local device="" choice=""
    local uuid image metadata boot_image_state running_kernel
    local crypttab=/etc/crypttab config=/etc/dracut.conf.d/90-dotfiles-tpm.conf
    local policy='systemd default'
    local -a enroll_options=()
    local enroll=true rebuild_initramfs=false assume_yes=false

    if [[ $# == 1 && "$1" == --status ]]; then
        common::require_linux
        tpm::status
        return
    fi
    if [[ "$UI_EMBEDDED" == true ]]; then tpm::launch; fi
    if [[ "${1:-}" == --volume-menu ]]; then
        UI_EMBEDDED=true
        shift
        (( $# == 0 )) || [[ $# == 1 && "$1" == --pcr7 ]] || cli::die 'Unexpected volume menu arguments.'
    fi

    while (( $# )); do
        case "$1" in
            --device)
                [[ $# -ge 2 && -n "$2" && "$2" != -* ]] || cli::die '--device requires a path.'
                [[ -z "$device" ]] || cli::die '--device was supplied twice.'

                device="$2"
                shift 2
            ;;

            --pcr7)
                enroll_options+=(--tpm2-pcrs=7)
                policy='PCR 7'
                shift
            ;;

            --yes)
                assume_yes=true
                shift
            ;;

            -h|--help)
                tpm::usage

                return 0
            ;;

            *) cli::die "Unknown argument: $1" ;;
        esac
    done

    common::require_linux
    [[ "$EUID" -eq 0 ]] || cli::die 'Run this system setup script with sudo.'
    [[ -f "$crypttab" && ! -L "$crypttab" ]] || cli::die "Expected a regular $crypttab file."

    command -v flock >/dev/null 2>&1 || cli::die 'Missing required command: flock'
    exec 9>/run/lock/dotfiles-setup-tpm.lock
    flock -n 9 || cli::die 'Another TPM setup is running.'

    trap tpm::cleanup EXIT

    cli::start 'TPM2 disk unlock'
    cli::field 'Volume' "${device:-Select a LUKS2 device}"
    cli::field 'PCR policy' "$policy"
    cli::field 'Boot setup' 'dracut'

    if [[ "$assume_yes" == true ]]; then
        cli::warn 'Skipping the final confirmation.'
    fi

    tpm::check_requirements
    cli::success 'Check TPM support and installed tools'

    if [[ -z "$device" ]]; then
        device="$(tpm::choose_device)" || {
            tpm::finish_prompt "$?"
            return
        }
    fi

    [[ -b "$device" ]] || cli::die "Not a block device: $device"

    device="$(readlink -f -- "$device")"
    cryptsetup isLuks --type luks2 "$device" || cli::die 'The selected device must use LUKS2.'

    uuid="$(cryptsetup luksUUID "$device")"
    [[ "$uuid" =~ ^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$ ]] ||
        cli::die 'Could not read a valid LUKS UUID.'

    cli::step "Inspecting $device"

    umask 077
    TEMP_DIR="$(mktemp -d /etc/.dotfiles-tpm.XXXXXXXX)"
    trap 'exit 129' HUP
    trap 'exit 130' INT
    trap 'exit 143' TERM

    cp -a -- "$crypttab" "$TEMP_DIR/crypttab.original"
    tpm::crypttab "$TEMP_DIR/crypttab.original" "$device" "$uuid" > "$TEMP_DIR/crypttab"
    tpm::probe_device

    if [[ "$CRYPTTAB_CHANGED" == true ]]; then
        cli::detail 'The existing crypttab entry needs a TPM device option.'
    else
        cli::detail "The existing crypttab entry already uses TPM device $TPM_DEVICE."
    fi

    metadata="$(LC_ALL=C SYSTEMD_COLORS=0 systemd-cryptenroll "$device")"

    if grep -qE '^[[:space:]]*[0-9]+[[:space:]]+tpm2[[:space:]]*$' <<< "$metadata"; then
        cli::section 'Existing TPM enrollment' >&2
        cli::detail "$metadata" >&2

        if [[ ! -t 0 || ! -t 2 ]]; then
            tpm::unchanged
            cli::detail 'Rerun in a terminal to repair the configuration or add another enrollment.'
            return 0
        fi

        printf '\n' >&2

        choice="$(tpm::choose 'TPM2 enrollment options' \
            'Keep current setup' \
            'Keep enrollment and repair configuration' \
            "Add TPM2 enrollment ($policy; keep existing slots)")" || {
            tpm::finish_prompt "$?"
            return
        }

        case "$choice" in
            1)
                tpm::unchanged
                return 0
            ;;

            2) enroll=false ;;
        esac
    fi

    tpm::check_generator

    if tpm::needs_initramfs "$uuid"; then
        rebuild_initramfs=true
        tpm::check_dracut_modules
        command -v unshare >/dev/null 2>&1 || cli::die 'unshare is required to build the images without changing live crypttab.'
        [[ ! -L "$config" && ( ! -e "$config" || -f "$config" ) ]] ||
            cli::die "Expected a regular dracut configuration file: $config"

        if [[ -e "$config" ]]; then
            cp -a -- "$config" "$TEMP_DIR/dracut.conf.original"
            case "$(<"$TEMP_DIR/dracut.conf.original")" in
                'add_dracutmodules+=" systemd crypt tpm2-tss "'|\
                'add_dracutmodules+=" systemd crypt systemd-cryptsetup tpm2-tss "') ;;

                *) cli::die "Refusing to overwrite unmanaged $config" ;;
            esac
        fi

        running_kernel="$(uname -r)"
        tpm::find_boot_images /boot /lib/modules "$running_kernel"
        tpm::check_boot_references /boot "$uuid"
        if [[ "$assume_yes" == false ]]; then
            boot_image_state="$(tpm::boot_image_state)" || cli::die 'Could not record the reviewed boot images.'
        fi
    else
        cli::detail 'TPM unlock for this volume uses the system crypttab.'
    fi

    local -a review=(Device "$device" 'LUKS UUID' "$uuid" 'TPM device' "$TPM_DEVICE")
    if [[ "$enroll" == true ]]; then
        review+=(Enrollment 'Add TPM2; keep existing slots' 'PCR policy' "$policy")
    else
        review+=(Enrollment 'Keep existing TPM2 enrollment' 'PCR/PIN' 'Keep existing policy')
    fi
    if [[ "$CRYPTTAB_CHANGED" == true ]]; then
        review+=(Crypttab "$crypttab (add tpm2-device=auto)")
    else
        review+=(Crypttab "Leave $crypttab unchanged")
    fi
    if [[ "$rebuild_initramfs" == true ]]; then
        review+=(Dracut "$config (ensure TPM modules)")
        for image in "${BOOT_IMAGES[@]}"; do review+=('Boot image' "Replace $image"); done
    else
        review+=(Dracut 'No changes' 'Boot images' 'No changes')
    fi
    review+=(Recovery 'Keep your LUKS passphrase or recovery key handy.')

    if [[ "$assume_yes" == true ]]; then
        local MENU_AUTO=true
        menu::review 'Review proposed changes' "${review[@]}"
    else
        tpm::confirm_changes "${review[@]}" || {
            tpm::finish_prompt "$?"
            return
        }

        if [[ "$rebuild_initramfs" == true ]]; then
            # The operator may leave the prompt open during a kernel or bootloader update.
            tpm::find_boot_images /boot /lib/modules "$running_kernel"
            [[ "$(tpm::boot_image_state)" == "$boot_image_state" ]] ||
                cli::die 'The reviewed boot images changed. Rerun setup to review the current layout.'
            tpm::check_boot_references /boot "$uuid"
        fi
    fi

    tpm::assert_unchanged "$crypttab" "$TEMP_DIR/crypttab.original"
    if [[ "$rebuild_initramfs" == true ]]; then
        tpm::assert_unchanged "$config" "$TEMP_DIR/dracut.conf.original"
    fi

    cli::step 'Backing up the LUKS header and affected files'
    BACKUP_DIR="$(mktemp -d /root/tpm-setup-backup.XXXXXXXX)"
    cp -a -- "$TEMP_DIR/crypttab.original" "$BACKUP_DIR/crypttab"

    if [[ "$rebuild_initramfs" == true ]]; then
        [[ ! -e "$TEMP_DIR/dracut.conf.original" ]] || cp -a -- "$TEMP_DIR/dracut.conf.original" "$BACKUP_DIR/dracut.conf"

        for image in "${BOOT_IMAGES[@]}"; do
            cp -a -- "$image" "$BACKUP_DIR/${image##*/}"
        done
    fi

    cryptsetup luksHeaderBackup "$device" --header-backup-file "$BACKUP_DIR/luks-header.img"
    cli::field 'Backups' "$BACKUP_DIR"

    if [[ "$rebuild_initramfs" == true ]]; then
        tpm::stage_boot_images /boot "$device" "$uuid"

        for image in "${BOOT_IMAGES[@]}"; do
            tpm::assert_unchanged "$image" "$BACKUP_DIR/${image##*/}"
        done

        tpm::assert_unchanged "$config" "$BACKUP_DIR/dracut.conf"
    fi

    tpm::assert_unchanged "$crypttab" "$BACKUP_DIR/crypttab"

    CHANGES_STARTED=true

    if [[ "$enroll" == false ]]; then
        cli::detail 'Existing TPM enrollment retained, including its PCR/PIN policy.'
    else
        cli::step "Enrolling TPM2 ($policy)"
        systemd-cryptenroll "--tpm2-device=$TPM_DEVICE" "${enroll_options[@]}" "$device" ||
            cli::die "TPM enrollment failed. Boot files were not published. Backups: $BACKUP_DIR"
    fi

    tpm::assert_unchanged "$crypttab" "$BACKUP_DIR/crypttab"

    if [[ "$CRYPTTAB_CHANGED" == true ]]; then
        cli::step 'Updating the selected crypttab entry'
        cp -a -- "$BACKUP_DIR/crypttab" "$TEMP_DIR/crypttab.new"
        cat -- "$TEMP_DIR/crypttab" > "$TEMP_DIR/crypttab.new"
        mv -fT -- "$TEMP_DIR/crypttab.new" "$crypttab" ||
            cli::die "Could not publish $crypttab. Backups: $BACKUP_DIR"
    fi

    if [[ "$rebuild_initramfs" == true ]]; then
        tpm::assert_unchanged "$config" "$BACKUP_DIR/dracut.conf"
        [[ -d "${config%/*}" ]] || install -d -m 0755 -- "${config%/*}"
        printf 'add_dracutmodules+=" %s "\n' "${DRACUT_MODULES[*]}" > "$TEMP_DIR/dracut.conf"

        if ! cmp -s -- "$TEMP_DIR/dracut.conf" "$config"; then
            chmod 0644 "$TEMP_DIR/dracut.conf"
            mv -fT -- "$TEMP_DIR/dracut.conf" "$config" ||
                cli::die "Could not publish $config. Backups: $BACKUP_DIR"
        fi

        cli::step 'Publishing the verified boot images'
        tpm::publish_boot_images
    fi

    cli::detail 'Keep your working LUKS passphrase/recovery key and verify unlocking on the next reboot.'
    cli::summary "TPM setup complete for $device"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
