#!/usr/bin/env bash

ida::root() {
    local path
    if command -v pyenv >/dev/null 2>&1; then
        path="$(pyenv root)" || return 1
    else
        path="${PYENV_ROOT:-$HOME/.pyenv}"
    fi
    [[ "$path" == /* && "$path" != *$'\n'* && "$path" != / ]] || return 1
    if [[ -d "$path" ]]; then
        path="$(CDPATH= cd -P -- "$path" && pwd -P)" || return 1
    fi
    [[ "$path" != / ]] || return 1
    printf '%s\n' "${path%/}"
}

ida::owned() {
    local record="$1/.dotfiles-ida" id
    remove::regular "$record" || return 1
    id="$(stat -f '%d:%i' "$1")" || return 1
    printf '%s %s\n' "$2" "$id" | cmp -s - "$record"
}

# pyenv-virtualenv can store other environments inside this build and alias them in versions/.
ida::shared() (
    local dir="$1" item target
    shopt -s nullglob dotglob
    if [[ -L "$dir/envs" ]]; then return 0; fi
    for item in "$dir"/envs/*; do return 0; done
    for item in "${dir%/*}"/*; do
        [[ -L "$item" && -d "$item" ]] || continue
        target="$(CDPATH= cd -P -- "$item" && pwd -P)" || return 0
        if [[ "$target" == "$dir" || "$target" == "$dir/"* ]]; then return 0; fi
    done
    return 1
)

ida::scan() {
    local dir name version lock reason trash="$HOME/.Trash"
    local -a builds=()
    IDA_VERSIONS=()
    IDA_DETAILS=()
    CAN_REMOVE=false
    IDA_STATUS='No IDA builds'
    if ! IDA_ROOT="$(ida::root)" || [[ -L "$IDA_ROOT/versions" ]]; then
        IDA_STATUS='Check pyenv root'
        return
    fi
    if [[ ! -e "$trash" && ! -L "$trash" ]]; then trash="$HOME"; fi

    local protected=0
    for dir in "$IDA_ROOT"/versions/ida-3.*; do
        name="${dir##*/}"
        version="${name#ida-}"
        [[ "$version" =~ ^3\.[0-9]+\.[0-9]+$ ]] || continue
        lock="$IDA_ROOT/versions/.$name.dotfiles-build"
        reason=''

        if [[ ! -d "$dir" || -L "$dir" || ! -O "$dir" || -e "$lock" || -L "$lock" ]] ||
           ! ida::find_library "$dir" "$version" >/dev/null 2>&1; then
            reason='incomplete, linked or locked'
        else
            builds+=("$version")
            if ! ida::owned "$dir" "$version"; then
                reason='not managed'
            elif ida::shared "$dir"; then
                reason='shared with other environments'
            elif [[ ! -d "$trash" || -L "$trash" || ! -O "$trash" ||
                    "$(stat -f %d "$dir")" != "$(stat -f %d "$trash")" ]]; then
                reason='no Trash on this volume'
            fi
        fi

        if [[ -n "$reason" ]]; then
            protected=$((protected + 1))
            IDA_DETAILS+=("$dir ($reason)")
        else
            IDA_VERSIONS+=("$version")
            IDA_DETAILS+=("$dir")
            CAN_REMOVE=true
        fi
    done
    case "${#builds[@]}" in
        0) if ! command -v pyenv >/dev/null 2>&1; then IDA_STATUS='pyenv not found'; fi ;;
        1) IDA_STATUS="Python ${builds[0]} built" ;;
        *) IDA_STATUS="${#builds[@]} IDA builds" ;;
    esac
    if (( protected )); then IDA_STATUS+=", $protected protected"; fi
    if (( ${#builds[@]} )); then IDA_DETAILS+=('Active IDA registration: unknown'); fi
}

ida::status() {
    local i
    printf '%s\n' "$IDA_STATUS"
    for i in "${!IDA_DETAILS[@]}"; do printf '  %s\n' "${IDA_DETAILS[i]}"; done
}

ida::remove_page() {
    case "$1" in
        0)
            menu::page select 'Remove IDA Python' "$MENU_INDEX" "${IDA_VERSIONS[@]}"
            remove_version="${IDA_VERSIONS[MENU_INDEX]}"
        ;;
        1)
            # idapyswitch has no portable getter for the active registration.
            if [[ "$switched" == false ]]; then
                menu::page select "Is IDA still using $remove_version?" 0 'Go back' 'No, switched or uninstalled'
                if [[ "$MENU_ACTION" == next && "$MENU_INDEX" == 0 ]]; then MENU_ACTION=back; fi
                [[ "$MENU_ACTION" == next ]] || return 0
            fi
            prefix="$IDA_ROOT/versions/ida-$remove_version"
            library="$(ida::find_library "$prefix" "$remove_version")" || cli::die 'Cannot verify this IDA build.'
            build_id="$(stat -f '%d:%i' "$prefix")"
            menu::review 'Remove IDA Python' 'Move to Trash' "$prefix" \
                Includes 'Packages in this build' 'Keep' 'IDA, its settings and other Python versions'
        ;;
    esac
}

ida::remove() {
    [[ "$(ida::root)" == "$IDA_ROOT" && ! -L "$IDA_ROOT/versions" ]] || cli::die 'The pyenv root changed.'
    remove::begin
    common::lock "$IDA_ROOT/versions/.ida-$remove_version.dotfiles-build"
    [[ -d "$prefix" && ! -L "$prefix" && -O "$prefix" && "$(stat -f '%d:%i' "$prefix")" == "$build_id" &&
       "$(ida::find_library "$prefix" "$remove_version")" == "$library" ]] &&
        ida::owned "$prefix" "$remove_version" && ! ida::shared "$prefix" || cli::die 'The IDA build changed after review.'

    remove::move "$prefix"
    [[ "$(stat -f '%d:%i' "$REMOVE_DIR/ida-$remove_version")" == "$build_id" ]] || cli::die 'Unexpected IDA build.'
    remove::commit
    cli::summary "Removed IDA Python $remove_version"
}
