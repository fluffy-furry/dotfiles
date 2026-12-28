#!/usr/bin/env bash
set -euo pipefail

source "$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/../lib/setup.sh"

MODE=menu
PAM_DIR=/etc/pam.d
MARKER='# dotfiles fingerprint'

# "sufficient" falls through to the password. The dash ignores the line if the module is gone.
PAM_LINE='-auth sufficient pam_fprintd.so max-tries=2 timeout=10'

fingerprint::usage() {
    cli::usage './scripts/configure_fingerprint.sh [options]' 'Use a fingerprint for sudo. The password still works.' \
        '--remove' 'go back to the password only' \
        '--yes' 'skip the prompts' \
        '--status' 'show the current setup'
}

# True if a PAM service asks for a fingerprint, itself or through a file it includes.
fingerprint::enabled() {
    local file="$PAM_DIR/$1" depth="${2:-0}" type control module

    [[ -r "$file" ]] && (( depth < 5 )) || return 1

    while read -r type control module _; do
        case "$type" in
            auth|-auth)
                [[ "$control $module" != *pam_fprintd* ]] || return 0

                if [[ "$control" == include || "$control" == substack ]] &&
                    fingerprint::enabled "$module" "$((depth + 1))"; then
                    return 0
                fi
            ;;

            @include)
                if fingerprint::enabled "$control" "$((depth + 1))"; then
                    return 0
                fi
            ;;
        esac
    done < "$file"

    return 1
}

fingerprint::is_ours() {
    grep -qsxF "$MARKER" "$PAM_DIR/$1"
}

fingerprint::status() {
    if fingerprint::enabled sudo; then
        printf 'Installed\n'
    else
        printf 'Not installed\n'
    fi
}

fingerprint::page() {
    menu::confirm 'Set up fingerprint for sudo' \
        Edit "$PAM_DIR/sudo" \
        Fallback password \
        Note 'approve only prompts you started'
}

fingerprint::remove_page() {
    menu::confirm 'Remove fingerprint for sudo' \
        Edit "$PAM_DIR/sudo" \
        Keep 'your saved fingerprints'
}

# Every file inside pam.d counts as a service, so the backup sits outside of it.
fingerprint::backup() {
    printf '/etc/%s.pam.dotfiles-backup' "$1"
}

# Replace the file in one step, so sudo never sees half of it.
fingerprint::write() {
    local content="$2" file="$PAM_DIR/$1" staged

    staged="$(common::run_privileged mktemp "$PAM_DIR/.dotfiles.XXXXXXXX")"

    common::run_privileged cp --attributes-only --preserve=all -- "$file" "$staged"
    printf '%s\n' "$content" | common::run_privileged tee "$staged" >/dev/null

    if [[ "$(common::run_privileged cat -- "$staged")" != "$content" ]]; then
        common::run_privileged rm -f -- "$staged"
        cli::die "Could not write $file. Nothing was changed."
    fi

    common::run_privileged mv -fT -- "$staged" "$file"
    cli::success "$file"
}

fingerprint::add() {
    local service="$1" content

    [[ ! -L "$PAM_DIR/$service" ]] || cli::die "$PAM_DIR/$service is a symlink. Edit it yourself."
    content="$(< "$PAM_DIR/$service")"

    common::run_privileged cp -p -- "$PAM_DIR/$service" "$(fingerprint::backup "$service")"
    fingerprint::write "$service" "$MARKER"$'\n'"$PAM_LINE"$'\n'"$content"
}

fingerprint::remove() {
    local service content

    packages::sudo

    for service in sudo sudo-i; do
        fingerprint::is_ours "$service" || continue

        content="$(awk -v marker="$MARKER" '$0 == marker { skip = 2 } skip > 0 { skip--; next } { print }' \
            "$PAM_DIR/$service")"

        fingerprint::write "$service" "$content"
        common::run_privileged rm -f -- "$(fingerprint::backup "$service")"
    done
}

fingerprint::enroll() {
    local fingers

    fingers="$(LC_ALL=C fprintd-list "$(id -un)" 2>&1)" || true

    if [[ "$fingers" == *'No devices available'* || "$fingers" != *'found '*' device'* ]]; then
        cli::die 'No supported fingerprint reader found. sudo was not changed.'
    fi

    if [[ "$fingers" == *' - #'* ]]; then
        cli::detail 'Using the fingerprints you already saved'

        return
    fi

    [[ -t 0 ]] || cli::die 'Run fprintd-enroll first. sudo was not changed.'

    cli::detail 'Touch the reader until it says it is done.'
    fprintd-enroll || cli::die 'No fingerprint was saved. sudo was not changed.'
}

fingerprint::install() {
    local service

    [[ -f "$PAM_DIR/sudo" ]] || cli::die "$PAM_DIR/sudo is missing."

    packages::require fingerprint
    fingerprint::enroll
    packages::sudo

    for service in sudo sudo-i; do
        if [[ -f "$PAM_DIR/$service" ]] && ! fingerprint::enabled "$service"; then
            fingerprint::add "$service"
        fi
    done

    cli::detail 'Test it in a new terminal with: sudo -k true'
}

main() {
    if [[ "${1:-}" == --help || "${1:-}" == -h ]]; then
        fingerprint::usage

        return
    fi

    common::user_setup "$@"

    if [[ "${1:-}" == --status ]]; then
        fingerprint::status

        return
    fi

    if fingerprint::is_ours sudo || fingerprint::is_ours sudo-i; then
        CAN_REMOVE=true
    fi

    if (( $# )); then
        MODE=review
    fi

    while (( $# )); do
        case "$1" in
            --remove) OPERATION=remove ;;
            --yes) MODE=yes ;;
            *) cli::die "Unknown option: $1" ;;
        esac

        shift
    done

    if [[ "$OPERATION" == remove && "$CAN_REMOVE" == false ]]; then
        printf 'Nothing to remove.\n'

        return
    fi

    menu::wizard "$MODE" 'Set up fingerprint for sudo' \
        Update fingerprint::page 0 \
        'Remove fingerprint for sudo' fingerprint::remove_page 0

    cli::start Fingerprint

    if [[ "$OPERATION" == remove ]]; then
        fingerprint::remove
    else
        fingerprint::install
    fi
}

main "$@"
