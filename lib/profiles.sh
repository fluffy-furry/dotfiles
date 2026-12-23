#!/usr/bin/env bash

source "$LIB_DIR/state.sh"

ZSH_DIR="${ZDOTDIR:-$HOME}"
ZSHRC="${ZSH_DIR%/}/.zshrc"
PROFILES=()
OPTIONS=()

profile::add() {
    PROFILES+=("$1")
    OPTIONS+=("${2:--}")
}

# All tools share one receipt per startup file. An atomic rewrite changes its
# inode, so keeping separate copies of the inode would invalidate other tools.
profile::read_record() {
    local key padding hash option id origin
    local -A seen=()
    ORIGIN="${CURRENT#* }"
    SAVED_OPTION=''
    OTHER_ENTRIES=''
    [[ "$CURRENT" != absent ]] || ORIGIN=created
    [[ "$RECORD_STATE" != absent ]] || return 0

    {
        read -r id origin || cli::die "Incomplete profile record: $RECORD"
        [[ "$origin" == created || "$origin" =~ ^[0-9a-f]{64}$ ]] || cli::die "Invalid profile record: $RECORD"
        [[ "$id" == "${CURRENT%% *}" ]] || return 0
        ORIGIN="$origin"
        while read -r key padding hash option || [[ -n "$key" ]]; do
            [[ "$key" =~ ^(zsh|starship|pyenv|ida)$ && "$padding" =~ ^[012]$ &&
               "$hash" =~ ^[0-9a-f]{64}$ && -n "$option" ]] || cli::die "Invalid profile record: $RECORD"
            [[ -z "${seen[$key]:-}" ]] || cli::die "Duplicate entry: $RECORD"
            seen[$key]=1
            if [[ "$key" == "$PROFILE_TOOL" ]]; then
                SAVED_OPTION="$option"
                SAVED_HASH="$hash"
                PADDING="$padding"
            else
                OTHER_ENTRIES+="$key $padding $hash $option"$'\n'
            fi
        done
    } < "$RECORD"
}

profile::match() {
    local needle=$'\n'"$BLOCK"$'\n' text=$'\n'"$ORIGINAL"$'\n'
    [[ "$text" == *"$needle"* ]] || return 1
    BEFORE="${text%%"$needle"*}"
    AFTER="${text#*"$needle"}"
    [[ -z "$BEFORE" ]] || BEFORE="${BEFORE:1}"$'\n'
    [[ -z "$AFTER" ]] || AFTER="${AFTER%$'\n'}"
    [[ $'\n'"$AFTER"$'\n' != *"$needle"* ]]
}

profile::inspect() {
    local path="$1" option="$2" key
    key="$(printf '%s' "$path" | state::hash)"
    RECORD="$STATE_DIR/profile-$key"
    RECORD_STATE="$(state::record "$RECORD")"
    CURRENT="$(state::live "$path")"
    ORIGINAL=''
    PROFILE_STATE=protected
    SAVED_OPTION=''
    [[ "$CURRENT" != protected ]] || return 0
    if [[ "$CURRENT" != absent ]]; then
        if IFS= read -r -d '' ORIGINAL < "$path"; then return 0; fi
        [[ "$(printf '%s' "$ORIGINAL" | state::hash)" == "${CURRENT#* }" ]] || return 0
    fi

    profile::read_record
    if [[ -n "$SAVED_OPTION" ]]; then
        profile::settings "$SAVED_OPTION"
        if [[ "$(printf '%s' "$BLOCK" | state::hash)" == "$SAVED_HASH" ]] && profile::match; then
            PROFILE_STATE=managed
        else
            PROFILE_STATE=edited
        fi
    else
        profile::settings "$option"
        if profile::match || profile::external; then
            PROFILE_STATE=external
        else
            PROFILE_STATE=absent
        fi
    fi
}

profile::scan() {
    local i
    state::check
    CAN_REMOVE=false
    PROFILE_STATES=()
    PROFILE_KEYS=()
    PROFILE_COUNT=0
    PROFILE_KEPT=0
    for i in "${!PROFILES[@]}"; do
        profile::inspect "${PROFILES[i]}" "${OPTIONS[i]}"
        PROFILE_STATES+=("$PROFILE_STATE")
        PROFILE_KEYS+=("$CURRENT $RECORD_STATE")
        case "$PROFILE_STATE" in
            managed) CAN_REMOVE=true ;;
            external) PROFILE_KEPT=$((PROFILE_KEPT + 1)) ;;
            edited|protected) PROFILE_KEPT=$((PROFILE_KEPT + 1)); continue ;;
            absent) continue ;;
        esac
        PROFILE_COUNT=$((PROFILE_COUNT + 1))
    done
    PROFILE_PLAN="$(printf '%s\n' "${PROFILE_KEYS[@]}" "${PROFILE_STATES[@]}" | state::hash)"
}

profile::details() {
    local i
    for i in "${!PROFILES[@]}"; do
        printf '  %s (%s)\n' "${PROFILES[i]}" "${PROFILE_STATES[i]}"
    done
}

profile::remove_page() {
    local i
    local -a fields=()
    for i in "${!PROFILES[@]}"; do
        if [[ "${PROFILE_STATES[i]}" == managed ]]; then fields+=(Undo "${PROFILES[i]}"); fi
    done
    menu::review "$REMOVE_TITLE" "${fields[@]}" Keep "$KEEP" Backups "$STATE_DIR"
}

profile::lock() {
    local reviewed="$PROFILE_PLAN"
    change::begin
    profile::scan
    [[ "$reviewed" == "$PROFILE_PLAN" ]] || cli::die 'Shell settings changed after review.'
}

profile::validate() {
    case "${1##*/}" in
        .zshrc|.zprofile)
            if command -v zsh >/dev/null 2>&1; then zsh -fn "$2"; fi
        ;;
        *) bash -n -- "$2" ;;
    esac
}

profile::apply() {
    local index="$1" path="${PROFILES[$1]}" option="${2:-${OPTIONS[$1]}}"
    local updated entry='' receipt='' hash id
    profile::inspect "$path" "$option"
    [[ "$CURRENT $RECORD_STATE" == "${PROFILE_KEYS[index]}" && "$PROFILE_STATE" == "${PROFILE_STATES[index]}" ]] ||
        cli::die "Shell settings changed: $path"

    if [[ "$OPERATION" == remove ]]; then
        [[ "$PROFILE_STATE" == managed ]] || return 0
        if (( PADDING > 0 )) && [[ "$BEFORE" == *$'\n\n' ]]; then
            BEFORE="${BEFORE%$'\n'}"
            if (( PADDING == 2 )) && [[ -z "$AFTER" ]]; then BEFORE="${BEFORE%$'\n'}"; fi
        fi
        updated="$BEFORE$AFTER"
        # Removing the first of two adjacent blocks can leave its successor's separator.
        if [[ -z "$OTHER_ENTRIES" && "$updated" == *$'\n' ]]; then
            if [[ "$ORIGIN" == created && "$updated" == $'\n' ]] ||
               [[ "$(printf '%s' "${updated%$'\n'}" | state::hash)" == "$ORIGIN" ]]; then
                updated="${updated%$'\n'}"
            fi
        fi
    else
        case "$PROFILE_STATE" in
            external) cli::detail "Keeping existing settings: $path"; return 0 ;;
            protected|edited) cli::die "Protected or edited startup file: $path" ;;
            managed)
                [[ "$option" != "$SAVED_OPTION" ]] || return 0
                profile::settings "$option"
                updated="$BEFORE$BLOCK"$'\n'"$AFTER"
            ;;
            absent)
                PADDING=0
                updated="$ORIGINAL"
                if [[ -n "$updated" ]]; then
                    PADDING=1
                    if [[ "$updated" != *$'\n' ]]; then updated+=$'\n'; PADDING=2; fi
                    updated+=$'\n'
                fi
                updated+="$BLOCK"$'\n'
            ;;
        esac
        hash="$(printf '%s' "$BLOCK" | state::hash)"
        entry="$PROFILE_TOOL $PADDING $hash $option"
    fi

    change::stage "$path"
    if [[ -n "$updated" || "$ORIGIN" != created || -n "$OTHER_ENTRIES" ]]; then
        printf '%s' "$updated" > "$STAGE/new"
        if [[ "$CURRENT" != absent ]]; then chmod --reference="$path" "$STAGE/new"; fi
        profile::validate "$path" "$STAGE/new" || cli::die "Invalid syntax in $path. No settings changed."
        id="$(state::id "$STAGE/new")"
        if [[ -n "$entry$OTHER_ENTRIES" ]]; then
            receipt="$id $ORIGIN"$'\n'"$OTHER_ENTRIES$entry"
            receipt="${receipt%$'\n'}"
        fi
    fi
    change::publish "$path" "$CURRENT"
    if [[ -n "$receipt" || "$RECORD_STATE" != absent ]]; then change::record "$RECORD" "$RECORD_STATE" "$receipt"; fi
}

profile::run() {
    local title="$1" page="$2" step="$3" action="$4"
    shift 4
    local mode=menu arg

    if [[ $# == 1 && "$1" == --status ]]; then
        profile::scan
        profile::status
        profile::details
        exit 0
    fi
    for arg in "$@"; do
        case "$arg" in
            --remove) OPERATION=remove ;;
            --yes) mode=yes ;;
            --path) [[ "$PROFILE_TOOL" == ida ]] || cli::die "Unknown option: $arg"; ADD_PATH=true ;;
            --all-shells) [[ "$PROFILE_TOOL" == pyenv ]] || cli::die "Unknown option: $arg"; CONFIGURE_ALL_SHELLS=true ;;
            *) cli::die "Unknown option: $arg" ;;
        esac
    done
    if [[ "$OPERATION" == remove && ( "${ADD_PATH:-}" == true || "${CONFIGURE_ALL_SHELLS:-}" == true ) ]]; then
        cli::die 'Do not combine --remove with install options.'
    fi
    if (( $# )) && [[ "$mode" != yes ]]; then mode=review; fi

    profile::scan
    if [[ "$OPERATION" == remove && "$CAN_REMOVE" == false ]]; then
        cli::summary 'No managed shell settings to remove'
        exit 0
    fi
    menu::wizard "$mode" "$title" "$action" "$page" "$step" "$REMOVE_TITLE" profile::remove_page 0
    if [[ "$OPERATION" == remove ]]; then
        profile::remove
        exit 0
    fi
}

profile::usage() {
    local description="$1"
    shift
    cli::usage "./scripts/${0##*/} [options]" "$description" "$@" \
        '    --status' 'check installation and startup files' \
        '    --remove' "$REMOVE_TITLE" \
        '    --yes' 'apply without confirmation'
    cli::detail "Removal keeps: $KEEP."
    exit 0
}

profile::remove() {
    local i
    profile::lock
    for i in "${!PROFILES[@]}"; do profile::apply "$i"; done
    change::commit
    cli::summary 'Removed shell settings'
}
