#!/usr/bin/env bash

# Add and remove marked blocks in shell startup files.
#
# A script sets PROFILE_TOOL and defines:
#   profile::block OPTION    set BLOCK to the lines to add
#   profile::is_personal     true if CONTENT already does this without our block

ZSH_DIR="${ZDOTDIR:-${HOME:-}}"
ZSHRC="${ZSH_DIR%/}/.zshrc"

PROFILE_FILES=()
PROFILE_OPTIONS=()
PROFILE_STATES=()

profile::add() {
    PROFILE_FILES+=("$1")
    PROFILE_OPTIONS+=("${2:-}")
}

# Unlike $(<file), this keeps trailing newlines.
profile::read() {
    CONTENT=''

    if [[ -f "$1" ]]; then
        IFS= read -r -d '' CONTENT < "$1" || true
    fi
}

# Split CONTENT around the lines from START to END into BEFORE and AFTER.
profile::split() {
    local start="$1" end="$2" text=$'\n'"$CONTENT"$'\n'

    [[ "$text" == *$'\n'"$start"$'\n'* ]] || return 1

    BEFORE="${text%%$'\n'"$start"$'\n'*}"$'\n'
    BEFORE="${BEFORE#$'\n'}"

    AFTER="${text#*$'\n'"$start"$'\n'}"

    if [[ -n "$end" ]]; then
        AFTER=$'\n'"$AFTER"

        [[ "$AFTER" == *$'\n'"$end"$'\n'* ]] || return 1
        AFTER="${AFTER#*$'\n'"$end"$'\n'}"
    fi

    AFTER="${AFTER%$'\n'}"
}

# Find the block by its markers, or by its exact text if an older version added it.
profile::find() {
    local option="$1" variant

    if profile::split "# >>> dotfiles $PROFILE_TOOL >>>" "# <<< dotfiles $PROFILE_TOOL <<<"; then
        return 0
    fi

    for variant in "$option" "$option-venv"; do
        profile::block "$variant"

        if profile::split "$BLOCK" ''; then
            return 0
        fi
    done

    return 1
}

profile::scan() {
    local index state

    CAN_REMOVE=false
    PROFILE_STATES=()

    for index in "${!PROFILE_FILES[@]}"; do
        profile::read "${PROFILE_FILES[index]}"
        state=absent

        if profile::find "${PROFILE_OPTIONS[index]}"; then
            state=managed
            CAN_REMOVE=true
        elif profile::is_personal; then
            state=personal
        fi

        PROFILE_STATES+=("$state")
    done
}

profile::enabled() {
    [[ " ${PROFILE_STATES[*]} " == *' managed '* || " ${PROFILE_STATES[*]} " == *' personal '* ]]
}

profile::print() {
    local index state

    for index in "${!PROFILE_FILES[@]}"; do
        case "${PROFILE_STATES[index]}" in
            managed) state='set up' ;;
            personal) state='your own setup' ;;
            *) state='not set up' ;;
        esac

        cli::detail "${PROFILE_FILES[index]}: $state"
    done
}

profile::check_syntax() {
    local path="$1" file="$2" shell=bash

    case "${path##*/}" in
        .zshrc|.zprofile) shell=zsh ;;
    esac

    if command -v "$shell" >/dev/null 2>&1 && ! "$shell" -n "$file" 2>/dev/null; then
        rm -f -- "$file"
        cli::die "$path has a syntax error. To find it: $shell -n $path"
    fi
}

# Write through the existing file, which keeps its permissions and any symlink.
profile::write() {
    local path="$1" content="$2" temporary

    temporary="$(mktemp)"
    printf '%s' "$content" > "$temporary"

    profile::check_syntax "$path" "$temporary"
    mkdir -p -- "${path%/*}"

    if [[ -f "$path" ]]; then
        cp -p -- "$path" "$path.dotfiles-backup"
    fi

    cat -- "$temporary" > "$path" || cli::die "Could not write $path."
    rm -f -- "$temporary"
}

profile::install() {
    local index="$1" option="${2:-${PROFILE_OPTIONS[$1]}}"
    local path="${PROFILE_FILES[index]}" updated

    if [[ "${PROFILE_STATES[index]}" == personal ]]; then
        cli::detail "$path already does this"

        return
    fi

    profile::read "$path"

    if ! profile::find "${PROFILE_OPTIONS[index]}"; then
        BEFORE="$CONTENT"
        AFTER=''

        if [[ -n "$BEFORE" && "$BEFORE" != *$'\n' ]]; then
            BEFORE+=$'\n'
        fi

        if [[ -n "$BEFORE" ]]; then
            BEFORE+=$'\n'
        fi
    fi

    profile::block "$option"

    updated="$BEFORE# >>> dotfiles $PROFILE_TOOL >>>"$'\n'
    updated+="$BLOCK"$'\n'
    updated+="# <<< dotfiles $PROFILE_TOOL <<<"$'\n'
    updated+="$AFTER"

    if [[ "$updated" != "$CONTENT" ]]; then
        profile::write "$path" "$updated"
    fi

    cli::success "$path"
}

profile::remove() {
    local index path

    for index in "${!PROFILE_FILES[@]}"; do
        [[ "${PROFILE_STATES[index]}" == managed ]] || continue

        path="${PROFILE_FILES[index]}"
        profile::read "$path"
        profile::find "${PROFILE_OPTIONS[index]}"

        # Drop the blank line that separated the block from what came before.
        if [[ "$BEFORE" == *$'\n\n' ]]; then
            BEFORE="${BEFORE%$'\n'}"
        fi

        profile::write "$path" "$BEFORE$AFTER"
        cli::success "cleaned $path"
    done
}

# Add a review line for every file in the given state.
profile::add_fields() {
    local label="$1" state="$2" index

    for index in "${!PROFILE_FILES[@]}"; do
        if [[ "${PROFILE_STATES[index]}" == "$state" ]]; then
            FIELDS+=("$label" "${PROFILE_FILES[index]}")
            label=''
        fi
    done
}

profile::remove_page() {
    local -a FIELDS=()

    profile::add_fields Edit managed
    menu::confirm "$REMOVE_TITLE" "${FIELDS[@]}"
}

profile::finish() {
    local login_shell

    login_shell="$(getent passwd "$(id -un)" | cut -d: -f7)"

    if [[ "$login_shell" == */zsh ]]; then
        cli::detail 'Restart your shell.'
    else
        cli::detail "To make Zsh your login shell: chsh -s $(command -v zsh)"
    fi
}
