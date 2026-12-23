#!/usr/bin/env bash

source "$LIB_DIR/state.sh"

IDA_ROOT="${PYENV_ROOT:-$HOME/.pyenv}"
IDA_ROOT="${IDA_ROOT%/}"
VERSIONS_DIR="$IDA_ROOT/versions"

ida::paths() {
    state::plain_path "$IDA_ROOT" && state::plain_path "$VERSIONS_DIR" &&
        [[ ! -e "$VERSIONS_DIR" || ( -d "$VERSIONS_DIR" && -O "$VERSIONS_DIR" && -r "$VERSIONS_DIR" ) ]]
}

# Read the CPython header, not a candidate interpreter or the user's login shell.
ida::artifacts() {
    local dir="$1" version="$2" abi="${2%.*}" exe header library resolved line found=''
    local pattern='^[[:blank:]]*#[[:blank:]]*define[[:blank:]]+PY_VERSION[[:blank:]]+"([^"]+)"'
    exe="$(realpath -e -- "$dir/bin/python$abi" 2>/dev/null)" || return 1
    [[ "$exe" == "$dir/"* && -f "$exe" && -x "$exe" ]] || return 1

    for header in "$dir/include/python$abi/patchlevel.h" "$dir/include/python${abi}m/patchlevel.h"; do
        resolved="$(realpath -e -- "$header" 2>/dev/null)" || continue
        [[ "$resolved" == "$dir/"* && -f "$resolved" && -r "$resolved" ]] || continue
        while IFS= read -r line || [[ -n "$line" ]]; do
            if [[ "$line" =~ $pattern ]]; then found="${BASH_REMATCH[1]}"; break; fi
        done < "$resolved"
        break
    done
    [[ "$found" == "$version" ]] || return 1
    header="$resolved"

    for abi in "$abi" "${abi}m"; do
        for library in "$dir/lib/libpython$abi.so" "$dir"/lib/libpython"$abi".so.*; do
            resolved="$(realpath -e -- "$library" 2>/dev/null)" || continue
            [[ "$resolved" == "$dir/"* && -f "$resolved" && -s "$resolved" && -r "$resolved" ]] || continue
            LIBPY="$resolved"
            BUILD_ID="$(state::id "$dir")" || return 1
            ARTIFACTS="$(sha256sum -- "$exe" "$header" "$LIBPY" | state::hash)" || return 1
            return 0
        done
    done
    return 1
}

ida::shared() (
    local dir="$1" item target
    shopt -s nullglob dotglob
    if [[ -L "$dir/envs" || ( -d "$dir/envs" && ! -r "$dir/envs" ) ]]; then return 0; fi
    for item in "$dir"/envs/*; do return 0; done
    for item in "$VERSIONS_DIR"/*; do
        [[ -L "$item" && -d "$item" ]] || continue
        target="$(realpath -e -- "$item")" || return 0
        if [[ "$target" == "$dir" || "$target" == "$dir/"* ]]; then return 0; fi
    done
    if [[ -f "$IDA_ROOT/version" ]] && grep -Fxq -- "${dir##*/}" "$IDA_ROOT/version"; then return 0; fi
    [[ ":${PYENV_VERSION:-}:" == *":${dir##*/}:"* ]]
)

ida::inspect() {
    local version="$1" marker
    PREFIX="$VERSIONS_DIR/ida-$version"
    marker="$PREFIX/.dotfiles-ida"
    BUILD_STATE=absent
    BUILD_KEY=absent
    if [[ ! -e "$PREFIX" && ! -L "$PREFIX" ]]; then return; fi

    BUILD_STATE=incomplete
    BUILD_KEY=incomplete
    if [[ ! -d "$PREFIX" || -L "$PREFIX" || ! -O "$PREFIX" ]] || ! ida::artifacts "$PREFIX" "$version"; then return; fi
    BUILD_STATE=external
    if [[ -f "$marker" && ! -L "$marker" && -O "$marker" && -r "$marker" ]] &&
       printf '%s %s %s\n' "$version" "$BUILD_ID" "$ARTIFACTS" | cmp -s - "$marker"; then
        BUILD_STATE=managed
        if ida::shared "$PREFIX"; then
            BUILD_STATE=shared
        elif [[ ! -w "$IDA_ROOT" || ! -w "$VERSIONS_DIR" ||
                "$(stat -c %d -- "$PREFIX")" != "$(stat -c %d -- "$IDA_ROOT")" ]]; then
            BUILD_STATE=protected
        fi
    fi
    BUILD_KEY="$BUILD_ID $ARTIFACTS $BUILD_STATE $LIBPY"
}

ida::scan() {
    local dir version protected=0
    local -a builds=()
    IDA_VERSIONS=()
    IDA_DETAILS=()
    CAN_REMOVE=false
    if ! ida::paths; then IDA_STATUS='Check pyenv root'; return; fi

    for dir in "$VERSIONS_DIR"/ida-*; do
        version="${dir##*/ida-}"
        [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || continue
        ida::inspect "$version"
        if [[ "$BUILD_STATE" != incomplete ]]; then builds+=("$version"); fi
        if [[ "$BUILD_STATE" == managed ]]; then
            IDA_VERSIONS+=("$version")
            CAN_REMOVE=true
        else
            protected=$((protected + 1))
        fi
        IDA_DETAILS+=("$dir ($BUILD_STATE)")
    done
    case "${#builds[@]}" in
        0) IDA_STATUS='No IDA builds' ;;
        1) IDA_STATUS="Python ${builds[0]} built" ;;
        *) IDA_STATUS="${#builds[@]} IDA builds" ;;
    esac
    if (( protected )); then IDA_STATUS+=", $protected protected"; fi
    if (( ${#builds[@]} )); then IDA_DETAILS+=('Active IDA registration: unknown'); fi
}

ida::status() {
    printf '%s\n' "$IDA_STATUS"
    if (( ${#IDA_DETAILS[@]} )); then printf '  %s\n' "${IDA_DETAILS[@]}"; fi
}

ida::remove_page() {
    if (( $1 == 0 )); then
        menu::page select 'Remove IDA Python' "$MENU_INDEX" "${IDA_VERSIONS[@]}"
        remove_version="${IDA_VERSIONS[MENU_INDEX]}"
        return
    fi
    if [[ "$switched" == false ]]; then
        menu::page select "Is IDA still using $remove_version?" 0 'Go back' 'No, switched or uninstalled'
        if [[ "$MENU_ACTION" == next && "$MENU_INDEX" == 0 ]]; then MENU_ACTION=back; fi
        [[ "$MENU_ACTION" == next ]] || return 0
    fi
    ida::inspect "$remove_version"
    [[ "$BUILD_STATE" == managed ]] || cli::die 'Cannot verify this build.'
    REVIEWED="$BUILD_KEY"
    menu::review 'Remove IDA Python' 'Move aside' "$PREFIX" Includes 'Packages in this build' \
        Backups "$IDA_ROOT" Keep 'IDA, its settings and other Python versions'
}
