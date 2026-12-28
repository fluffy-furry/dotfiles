#!/usr/bin/env bash
set -euo pipefail

source "$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/../lib/setup.sh"

MODE=menu

# Empty values leave the setting alone.
KEY=''
EMAIL=''
NAME=''

SETTINGS=(user.signingkey commit.gpgsign user.email user.name)

# These share the same indexes.
KEY_IDS=()
KEY_OWNERS=()
KEY_EMAILS=()

GITHUB_LOGIN=''
GITHUB_NAME=''
GITHUB_EMAILS=()
GITHUB_NOREPLY=''

CHOICES=()
CHOICE_NOTES=()

git::usage() {
    cli::usage './scripts/configure_git.sh [options]' 'Sign Git commits with GPG and set your name and email.' \
        '--key ID' 'sign with this key' \
        '--email EMAIL' 'set user.email' \
        '--name NAME' 'set user.name' \
        '--remove' 'remove the signing, name and email settings' \
        '--yes' 'do not ask' \
        '--status' 'check the current setup'
}

git::get() {
    git config --global --get "$1" 2>/dev/null || true
}

git::set() {
    local setting="$1" value="$2"

    git config --global "$setting" "$value" || cli::die "Could not set $setting."
    cli::success "$setting = $value"
}

git::unset() {
    local setting="$1"

    [[ -n "$(git::get "$setting")" ]] || return 0

    git config --global --unset-all "$setting" || cli::die "Could not remove $setting."
    cli::success "removed $setting"
}

git::read_config() {
    CURRENT_KEY="$(git::get user.signingkey)"
    CURRENT_EMAIL="$(git::get user.email)"
    CURRENT_NAME="$(git::get user.name)"
    CURRENT_FORMAT="$(git::get gpg.format)"
    SIGNING="$(git config --global --type=bool --get commit.gpgsign 2>/dev/null || true)"

    if [[ -n "$CURRENT_KEY$CURRENT_EMAIL$CURRENT_NAME" || "$SIGNING" == true ]]; then
        CAN_REMOVE=true
    fi
}

git::uses_gpg() {
    [[ -z "$CURRENT_FORMAT" || "$CURRENT_FORMAT" == openpgp ]]
}

# Accepts anything gpg does: a fingerprint, subkey, email or short ID.
gpg::resolve() {
    local type id

    [[ -n "$1" ]] || return 0

    while IFS=: read -r type _ _ _ id _; do
        if [[ "$type" == sec ]]; then
            printf '%s\n' "$id"

            return
        fi
    done < <(gpg --batch --with-colons --list-secret-keys -- "$1" 2>/dev/null)
}

gpg::find_keys() {
    local type validity id owner capabilities last usable=false
    local email_pattern='<([^<>[:space:]]+@[^<>[:space:]]+)>$'

    KEY_IDS=()
    KEY_OWNERS=()
    KEY_EMAILS=()

    while IFS=: read -r type validity _ _ id _ _ _ _ owner _ capabilities _; do
        case "$type" in
            sec)
                usable=false

                # r, e, d, n and i mark unusable keys. A capital S means the key can sign.
                if [[ "$validity" != [redni] && "$capabilities" == *S* && "$capabilities" != *D* ]]; then
                    usable=true

                    KEY_IDS+=("$id")
                    KEY_OWNERS+=('')
                    KEY_EMAILS+=('')
                fi
            ;;

            uid)
                [[ "$usable" == true && "$validity" != [re] ]] || continue

                # GPG writes special characters as \x3a.
                printf -v owner '%b' "$owner"
                owner="${owner//[[:cntrl:]]/?}"
                last=$((${#KEY_IDS[@]} - 1))

                if [[ -z "${KEY_OWNERS[last]}" ]]; then
                    KEY_OWNERS[last]="$owner"
                fi

                if [[ "$owner" =~ $email_pattern ]]; then
                    KEY_EMAILS[last]+="${BASH_REMATCH[1]} "
                fi
            ;;
        esac
    done < <(gpg --batch --with-colons --list-secret-keys 2>/dev/null)
}

gpg::find_index() {
    local index

    for index in "${!KEY_IDS[@]}"; do
        if [[ "${KEY_IDS[index]}" == "$1" ]]; then
            KEY_INDEX=$index

            return
        fi
    done

    return 1
}

gpg::choose_key() {
    if [[ -n "$KEY" ]]; then
        gpg::find_index "$(gpg::resolve "$KEY")" || cli::die "No usable signing key matches $KEY."
    elif gpg::find_index "$(gpg::resolve "$CURRENT_KEY")"; then
        :
    elif (( ${#KEY_IDS[@]} == 1 )); then
        KEY_INDEX=0
    elif (( ${#KEY_IDS[@]} > 1 )); then
        KEY_INDEX=0

        [[ "$MODE" == menu ]] || cli::die 'You have several keys. Pick one with --key.'
    else
        return 0
    fi

    KEY="${KEY_IDS[KEY_INDEX]}"
}

github::api() {
    timeout 10 gh api --hostname github.com "$@" 2>/dev/null
}

github::find_account() {
    local output public_email id
    local -a account=()

    command -v gh >/dev/null 2>&1 || return 1

    output="$(github::api user --jq '.login, .id, .name // "", .email // ""')" || return 1
    mapfile -t account <<< "$output"

    GITHUB_LOGIN="${account[0]:-}"
    id="${account[1]:-}"
    GITHUB_NAME="${account[2]:-}"
    public_email="${account[3]:-}"

    [[ -n "$GITHUB_LOGIN" && -n "$id" ]] || return 1

    GITHUB_NOREPLY="$id+$GITHUB_LOGIN@users.noreply.github.com"

    if [[ -n "$public_email" ]]; then
        GITHUB_EMAILS+=("$public_email")
    fi

    # Private addresses need the user:email scope, which gh does not ask for by default.
    if output="$(github::api user/emails --jq '.[] | select(.verified) | .email')" && [[ -n "$output" ]]; then
        mapfile -t -O "${#GITHUB_EMAILS[@]}" GITHUB_EMAILS <<< "$output"
    fi
}

git::offer() {
    local value="$1" note="$2" choice

    [[ -n "$value" ]] || return 0

    for choice in "${CHOICES[@]}"; do
        [[ "$choice" != "$value" ]] || return 0
    done

    CHOICES+=("$value")
    CHOICE_NOTES+=("$note")
}

git::check_email() {
    [[ "$MENU_VALUE" =~ ^[^[:space:]@]+@[^[:space:]@]+$ && "$MENU_VALUE" != *[\<\>]* ]]
}

git::check_name() {
    [[ "$MENU_VALUE" == *[![:space:]]* && "$MENU_VALUE" != *[\<\>]* ]]
}

git::pick() {
    local title="$1" current="$2" previous="$3" check="$4" problem="$5"
    local -a items=("${CHOICES[@]}") MENU_DETAILS=("${CHOICE_NOTES[@]}")

    if [[ -z "$current" ]]; then
        items+=('Leave unset')
    fi

    items+=('Type your own')

    while true; do
        menu::page select "$title" "$MENU_INDEX" "${items[@]}"
        MENU_VALUE="${CHOICES[MENU_INDEX]:-}"

        if [[ "$MENU_ACTION" != next ]] || (( MENU_INDEX != ${#items[@]} - 1 )); then
            return
        fi

        menu::ask "$title" '' "$previous" "$check" "$problem"

        # Esc returns to the list instead of the page before it.
        [[ "$MENU_ACTION" == back ]] || return 0
    done
}

git::key_page() {
    local -a MENU_DETAILS=("${KEY_OWNERS[@]}")

    menu::page select 'Signing key' "$KEY_INDEX" "${KEY_IDS[@]}"

    KEY_INDEX=$MENU_INDEX
    KEY="${KEY_IDS[KEY_INDEX]}"
}

git::email_page() {
    local email

    CHOICES=()
    CHOICE_NOTES=()

    git::offer "$CURRENT_EMAIL" current
    git::offer "$GITHUB_NOREPLY" 'GitHub, private'

    for email in "${GITHUB_EMAILS[@]}"; do
        git::offer "$email" GitHub
    done

    if [[ -n "$KEY" ]]; then
        for email in ${KEY_EMAILS[KEY_INDEX]}; do
            git::offer "$email" 'GPG key'
        done
    fi

    git::pick 'Commit email' "$CURRENT_EMAIL" "$EMAIL" git::check_email 'Not an email address'
    EMAIL="$MENU_VALUE"
}

git::name_page() {
    local key_name=''

    if [[ -n "$KEY" ]]; then
        # A key owner looks like "Name (comment) <email>".
        key_name="${KEY_OWNERS[KEY_INDEX]%% <*}"
        key_name="${key_name%% (*}"

        if [[ "$key_name" == *@* ]]; then
            key_name=''
        fi
    fi

    CHOICES=()
    CHOICE_NOTES=()

    git::offer "$CURRENT_NAME" current

    git::offer "$GITHUB_NAME" GitHub
    git::offer "$key_name" 'GPG key'

    if [[ -z "$GITHUB_NAME" ]]; then
        git::offer "$GITHUB_LOGIN" 'GitHub username'
    fi

    git::pick 'Commit name' "$CURRENT_NAME" "$NAME" git::check_name 'Type a name without < or >'
    NAME="$MENU_VALUE"
}

git::confirm_page() {
    local email="${EMAIL:-$CURRENT_EMAIL}" name="${NAME:-$CURRENT_NAME}"
    local -a fields=()

    if [[ -n "$KEY" ]]; then
        fields+=(Key "$KEY" Owner "${KEY_OWNERS[KEY_INDEX]}" Sign 'every commit')
    else
        fields+=(Key 'none yet, so commits stay unsigned')
    fi

    fields+=(Email "${email:-not set}" Name "${name:-not set}")

    if [[ -n "$KEY" && -n "$email" && " ${KEY_EMAILS[KEY_INDEX],,}" != *" ${email,,} "* ]]; then
        fields+=(Note 'GitHub shows Unverified: email not on key')
    fi

    MENU_ACCEPT=Apply menu::confirm 'Set up Git signing & identity' "${fields[@]}"
}

git::page() {
    if [[ "$MODE" == menu ]]; then
        "${PAGES[$1]}"
    else
        git::confirm_page
    fi
}

git::remove_page() {
    local setting value label=Remove
    local -a fields=()

    for setting in "${SETTINGS[@]}"; do
        value="$(git::get "$setting")"

        if [[ -n "$value" ]]; then
            fields+=("$label" "$setting = $value")
            label=''
        fi
    done

    menu::confirm 'Remove Git settings' "${fields[@]}" Keep 'your GPG keys'
}

git::packages_page() {
    menu::confirm 'Set up Git signing & identity' Install "${MISSING[*]}"
}

git::status() {
    if [[ "$SIGNING" != true && -z "$CURRENT_KEY" ]]; then
        printf 'Not installed\n'
    elif [[ "$SIGNING" != true ]]; then
        printf 'Installed, not turned on\n'
    elif ! git::uses_gpg; then
        printf 'Installed\n'
    elif ! command -v gpg >/dev/null 2>&1; then
        printf 'Installed, gpg missing\n'
    elif [[ -z "$(gpg::resolve "$CURRENT_KEY")" ]]; then
        printf 'Installed, key missing\n'
    else
        printf 'Installed\n'
    fi

    cli::detail "Key: ${CURRENT_KEY:-not set}"
    cli::detail "Email: ${CURRENT_EMAIL:-not set}"
    cli::detail "Name: ${CURRENT_NAME:-not set}"
}

# GPG has to be there before its keys can be listed, so this runs ahead of the other pages.
git::install_packages() {
    local mode=review

    MISSING=()

    if ! command -v git >/dev/null 2>&1; then
        MISSING+=(git)
    fi

    if ! command -v gpg >/dev/null 2>&1; then
        if command -v dnf >/dev/null 2>&1; then
            MISSING+=(gnupg2)
        else
            MISSING+=(gnupg)
        fi
    fi

    (( ${#MISSING[@]} )) || return 0

    if [[ "$MODE" == yes ]]; then
        mode=yes
    fi

    menu::wizard "$mode" 'Set up Git signing & identity' \
        Install git::packages_page 0 \
        '' '' 0

    cli::start Git
    packages::install "${MISSING[@]}"
}

git::prepare() {
    PAGES=()

    gpg::find_keys
    gpg::choose_key

    if (( ${#KEY_IDS[@]} )); then
        PAGES+=(git::key_page)
    fi

    if [[ "$MODE" == menu ]] && github::find_account; then
        PAGES+=(git::email_page git::name_page)
    fi

    if [[ -z "$KEY$EMAIL$NAME" ]] && (( ${#PAGES[@]} == 0 )); then
        cli::die 'You have no GPG signing key. To make one: gpg --full-generate-key'
    fi

    PAGES+=(git::confirm_page)
}

git::apply() {
    if [[ -n "$KEY" ]]; then
        # Keep the current spelling if it already means this key. It may name a subkey.
        if [[ "$(gpg::resolve "$CURRENT_KEY")" == "$KEY" ]]; then
            KEY="$CURRENT_KEY"
        fi

        # Git may be set to sign with SSH or X.509, which cannot use a GPG key.
        if ! git::uses_gpg; then
            git::set gpg.format openpgp
        fi

        git::set user.signingkey "$KEY"
        git::set commit.gpgsign true
    fi

    if [[ -n "$EMAIL" ]]; then
        git::set user.email "$EMAIL"
    fi

    if [[ -n "$NAME" ]]; then
        git::set user.name "$NAME"
    fi

    if [[ -z "$KEY" ]]; then
        cli::detail 'To sign commits, run gpg --full-generate-key and then this script again.'
    fi
}

git::remove() {
    local setting

    for setting in "${SETTINGS[@]}"; do
        git::unset "$setting"
    done
}

git::parse_args() {
    if (( $# )); then
        MODE=review
    fi

    while (( $# )); do
        case "$1" in
            --key|--email|--name)
                [[ -n "${2:-}" && "$2" != -* ]] || cli::die "$1 needs a value."

                case "$1" in
                    --key) KEY="$2" ;;
                    --email) EMAIL="$2" ;;
                    --name) NAME="$2" ;;
                esac

                shift
            ;;

            --remove) OPERATION=remove ;;
            --yes) MODE=yes ;;
            *) cli::die "Unknown option: $1" ;;
        esac

        shift
    done
}

main() {
    if [[ "${1:-}" == --help || "${1:-}" == -h ]]; then
        git::usage

        return
    fi

    common::user_setup "$@"
    git::read_config

    if [[ "${1:-}" == --status ]]; then
        git::status

        return
    fi

    git::parse_args "$@"

    if [[ "$OPERATION" == remove && "$CAN_REMOVE" == false ]]; then
        printf 'Nothing to remove.\n'

        return
    fi

    if [[ "$OPERATION" == install ]]; then
        git::install_packages
        git::prepare
    fi

    menu::wizard "$MODE" 'Set up Git signing & identity' \
        Update git::page 0 \
        'Remove Git settings' git::remove_page 0

    cli::start Git

    if [[ "$OPERATION" == remove ]]; then
        git::remove
    else
        git::apply
    fi
}

main "$@"
