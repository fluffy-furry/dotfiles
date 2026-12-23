#!/usr/bin/env bash
set -euo pipefail

source "$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/../lib/setup.sh"

source "$LIB_DIR/ida_status.sh"

ida::usage() {
    cli::usage './scripts/install_ida_pro_python.sh [options] [version]' \
        'Build and register Python for IDA Pro (default: latest stable Python 3 in pyenv).' \
        '-v, --verbose' 'show Python build output' \
        '    --rebuild' 'back up and rebuild a managed IDA version' \
        '    --ida-dir DIR' 'use an explicit IDA installation directory' \
        '    --status' 'list dedicated IDA builds' \
        '    --remove' 'move one managed build out of pyenv versions' \
        '    --switched' 'confirm IDA no longer uses this version' \
        '    --yes' 'apply without confirmation'
}

find_ida_switch() {
    local directory="$1" allow_nested="${2:-false}" path
    local -a switches=()

    for path in "$directory/idapyswitch" "$directory/bin/idapyswitch"; do
        if test -f "$path" && test -x "$path"; then
            printf '%s\n' "$path"

            return
        fi
    done

    [[ "$allow_nested" == true ]] || return 1

    mapfile -d '' -t switches < <(
        find -H "$directory" -maxdepth 6 -xtype f \
            -name idapyswitch -executable -print0 2>/dev/null
    )

    (( ${#switches[@]} == 1 )) || return 1
    printf '%s\n' "${switches[0]}"
}

select_ida_installation() {
    local directory switch version mtime
    local best_version="" newest_mtime=0

    for directory in "$@"; do
        [[ -d "$directory" ]] || continue

        if [[ "${directory##*/}" =~ [0-9]+(\.[0-9]+)+ ]]; then
            version="${BASH_REMATCH[0]}"
            [[ "$version" != "$best_version" &&
                "$(printf '%s\n' "$version" "$best_version" | LC_ALL=C sort -V | tail -n1)" == "$version" ]] || continue
        else
            [[ -z "$best_version" ]] || continue
            version=""
            mtime="$(stat -Lc %Y -- "$directory")" || continue
            [[ -z "$IDA_SWITCH" ]] || (( mtime > newest_mtime )) || continue
        fi

        switch="$(find_ida_switch "$directory")" || continue
        IDA_APP="$directory"
        IDA_SWITCH="$switch"
        best_version="$version"
        [[ -n "$version" ]] || newest_mtime="$mtime"
    done
}

ida::select_app() {
    local -a direct_candidates nested_candidates
    IDA_APP=''
    IDA_SWITCH=''
    if [[ -n "$app_override" ]]; then
        IDA_APP="$(realpath -e -- "$app_override")" ||
            cli::die "IDA directory does not exist: $app_override"

        [[ -d "$IDA_APP" ]] || cli::die "Expected an IDA installation directory: $IDA_APP"

        IDA_SWITCH="$(find_ida_switch "$IDA_APP" true)" ||
            cli::die "Expected one executable idapyswitch in $IDA_APP. Pass the installation directory itself."
    else
        cli::step 'Searching for IDA installations'

        shopt -s nocaseglob nullglob
        direct_candidates=(
            /opt/*ida*
            /usr/local/*ida*
            "$HOME"/.local/*ida*
            "$HOME"/*ida*
        )
        shopt -u nocaseglob nullglob

        mapfile -d '' -t nested_candidates < <(
            find /opt /usr/local "$HOME" -maxdepth 4 -type d \
                -iname '*ida*' -print0 2>/dev/null | LC_ALL=C sort -z || true
        )

        select_ida_installation "${direct_candidates[@]}" "${nested_candidates[@]}"

        [[ -n "$IDA_SWITCH" ]] || cli::die 'No executable idapyswitch found under /opt, /usr/local, or home. Use --ida-dir.'
    fi
    [[ "$IDA_SWITCH" != *[[:cntrl:]]* ]] || cli::die 'Invalid IDA path.'
    SWITCH_ID="$(stat -Lc '%d:%i:%s:%y' -- "$IDA_SWITCH")"
}

ida::resolve() {
    local selector="${requested:-3}"
    if [[ "$selector" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
        PYVER="$selector"
    else
        PYVER="$(
            pyenv install --list |
                awk -v selected="$selector" '
                    $1 ~ /^[0-9]+\.[0-9]+\.[0-9]+$/ && index($1, selected ".") == 1 { print $1 }
                ' | LC_ALL=C sort -V | tail -n 1
        )" || cli::die 'Could not read available versions from pyenv.'
        [[ -n "$PYVER" ]] || cli::die "No stable pyenv CPython definition matches $selector."
    fi
    ida::inspect "$PYVER"
    [[ "$BUILD_STATE" != incomplete ]] || cli::die "Incomplete or linked IDA build: $PREFIX"
    if [[ "$REBUILD" == true && "$BUILD_STATE" != absent && "$BUILD_STATE" != managed ]]; then
        cli::die 'Only a managed, unshared IDA build can be rebuilt.'
    fi
    if [[ "$REBUILD" == true || "$BUILD_STATE" == absent ]]; then
        command -v pyenv >/dev/null 2>&1 || cli::die 'Install pyenv first.'
        [[ "$(pyenv root)" == "$IDA_ROOT" ]] || cli::die 'Set PYENV_ROOT to the pyenv installation directory.'
    fi
    REVIEWED="$BUILD_KEY"
}

ida::page() {
    local -a build=('Reuse a matching build' 'Rebuild the IDA Python version')
    local -a output=('Normal' 'Verbose build log')
    local action='Reuse' log=Normal
    case "$1" in
        0)
            menu::input 'Python version' 'Latest stable Python 3' "$requested" version
            requested="$MENU_VALUE"
        ;;
        1)
            menu::input 'IDA directory' 'Auto-detect IDA' "$app_override" path
            app_override="$MENU_VALUE"
        ;;
        2)
            menu::page select 'Python build' "$MENU_INDEX" "${build[@]}"
            if (( MENU_INDEX )); then REBUILD=true; else REBUILD=false; fi
        ;;
        3)
            menu::page select 'Build output' "$MENU_INDEX" "${output[@]}"
            if (( MENU_INDEX )); then BUILD_FLAGS=(--verbose); else BUILD_FLAGS=(); fi
        ;;
        4)
            ida::paths || cli::die 'Check your pyenv root and versions directory.'
            ida::select_app
            ida::resolve
            if [[ "$REBUILD" == true ]]; then action='Back up and rebuild'; fi
            if [[ "$BUILD_STATE" == absent ]]; then action=Build; fi
            if (( ${#BUILD_FLAGS[@]} )); then log=Verbose; fi
            menu::review 'Python for IDA Pro' Python "$PYVER" "$action" "$PREFIX" Output "$log" Register "$IDA_SWITCH"
        ;;
    esac
}

ida::lock() {
    ida::paths || cli::die 'The pyenv root changed.'
    mkdir -p -- "$VERSIONS_DIR"
    exec 8< "$VERSIONS_DIR"
    flock -n 8 || cli::die 'Another IDA setup is running.'
    ida::inspect "$1"
    [[ "$REVIEWED" == "$BUILD_KEY" ]] || cli::die 'The IDA build changed after review.'
    SAVED=''
    STARTED=false
    READY=false
    trap ida::cleanup EXIT
    trap 'exit 129' HUP
    trap 'exit 130' INT
    trap 'exit 143' TERM
}

ida::save() {
    [[ "$BUILD_STATE" == managed ]] || cli::die 'Cannot verify an unshared managed build.'
    SAVED="$(mktemp -d -- "$IDA_ROOT/.dotfiles-ida.XXXXXXXX")/${PREFIX##*/}"
    mv -nT -- "$PREFIX" "$SAVED"
    [[ ! -L "$SAVED" && -d "$SAVED" && "$(state::id "$SAVED")" == "$BUILD_ID" ]] ||
        cli::die 'Unexpected directory moved.'
    cli::detail "Backup: $SAVED"
}

ida::cleanup() {
    local failed
    trap '' HUP INT TERM
    [[ "$READY" == false ]] || return 0
    if [[ "$STARTED" == true && -d "$PREFIX" && ! -L "$PREFIX" && -O "$PREFIX" ]]; then
        failed="$(mktemp -d -- "$IDA_ROOT/.incomplete.XXXXXXXX")/${PREFIX##*/}"
        mv -nT -- "$PREFIX" "$failed" && cli::warn "Incomplete build: $failed"
    fi
    if [[ -n "$SAVED" && ( -e "$SAVED" || -L "$SAVED" ) ]]; then
        mv -nT -- "$SAVED" "$PREFIX" || true
        if [[ -e "$SAVED" || -L "$SAVED" ]]; then cli::warn "Recover the previous build from $SAVED"; fi
    fi
}

ida::install() {
    local marker
    ida::lock "$PYVER"
    if [[ "$REBUILD" == true && "$BUILD_STATE" != absent ]]; then ida::save; fi
    if [[ "$REBUILD" == true || "$BUILD_STATE" == absent ]]; then
        cli::step "Building Python $PYVER as ida-$PYVER"
        [[ ! -e "$PREFIX" && ! -L "$PREFIX" ]] || cli::die "Unexpected path: $PREFIX"
        STARTED=true
        env PYTHON_CONFIGURE_OPTS='--enable-shared --enable-optimizations --with-lto' \
            PYTHON_CFLAGS='-march=native -mtune=native' pyenv install "${BUILD_FLAGS[@]}" "$PYVER:ida-$PYVER"
        [[ ! -L "$PREFIX" && -d "$PREFIX" && -O "$PREFIX" ]] && ida::artifacts "$PREFIX" "$PYVER" ||
            cli::die "No valid Python $PYVER installation inside $PREFIX."
        marker="$PREFIX/.dotfiles-ida"
        [[ ! -e "$marker" && ! -L "$marker" ]] || cli::die 'Unexpected build record.'
        (umask 077; set -C; printf '%s %s %s\n' "$PYVER" "$BUILD_ID" "$ARTIFACTS" > "$marker")
    fi
    READY=true
    cli::success 'Validate Python build' "$PYVER"
    [[ "$(stat -Lc '%d:%i:%s:%y' -- "$IDA_SWITCH")" == "$SWITCH_ID" ]] || cli::die 'The IDA installation changed.'
    cli::step 'Registering Python with IDA Pro'
    "$IDA_SWITCH" --force-path "$LIBPY" || cli::die "Registration failed. The build is still available: $PREFIX"
    cli::summary "IDA Pro registered with Python $PYVER"
}

main() {
    local requested='' app_override='' mode=menu REBUILD=false
    local -a BUILD_FLAGS=()
    local match=false i switched=false remove_version=''

    if [[ "${1:-}" != --help && "${1:-}" != -h ]]; then common::user_setup "$@"; fi

    if [[ $# == 1 && "$1" == --status ]]; then
        ida::scan
        ida::status
        return
    fi
    (( $# == 0 )) || mode=review
    while (( $# )); do
        case "$1" in
            -h|--help) ida::usage; return 0 ;;
            -v|--verbose) BUILD_FLAGS=(--verbose) ;;
            --rebuild) REBUILD=true ;;
            --remove) OPERATION=remove ;;
            --switched) switched=true ;;
            --yes) mode=yes ;;
            --ida-dir)
                [[ $# -ge 2 && -n "$2" && "$2" != -* ]] || cli::die '--ida-dir requires a path.'
                [[ -z "$app_override" ]] || cli::die '--ida-dir was supplied twice.'
                app_override="$2"
                shift
            ;;
            -*) cli::die "Unknown option: $1" ;;
            *)
                [[ -z "$requested" ]] || cli::die "Unexpected extra argument: $1"
                requested="$1"
            ;;
        esac
        shift
    done

    [[ -z "$requested" || "$requested" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]] || cli::die 'Expected X.Y or X.Y.Z.'
    if [[ -d "$IDA_ROOT/bin" ]]; then PATH="$PATH:$IDA_ROOT/bin"; fi
    if [[ "$OPERATION" == remove ]]; then
        [[ -z "$app_override" && "$REBUILD" == false && "${#BUILD_FLAGS[@]}" == 0 ]] || cli::die 'Do not combine --remove with build options.'
        if [[ "$mode" == yes ]]; then
            [[ -n "$requested" && "$switched" == true ]] || cli::die 'Removal with --yes requires a version and --switched.'
        fi
        if [[ -z "$requested" ]]; then
            [[ "$switched" == false ]] || cli::die 'Specify a version with --switched.'
            mode=menu
        fi
    elif [[ "$switched" == true ]]; then
        cli::die '--switched requires --remove.'
    fi

    if [[ "$mode" == menu || "$OPERATION" == remove ]]; then ida::scan; fi
    if [[ "$OPERATION" == remove ]]; then
        [[ -z "$requested" || "$requested" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || cli::die 'Removal requires the full X.Y.Z version.'
        remove_version="$requested"
        if [[ -n "$requested" ]]; then
            for i in "${!IDA_VERSIONS[@]}"; do
                if [[ "${IDA_VERSIONS[i]}" == "$requested" ]]; then match=true; fi
            done
            if [[ "$match" == false ]]; then
                if [[ "$IDA_STATUS" == 'Check pyenv root' || -e "$IDA_ROOT/versions/ida-$requested" || -L "$IDA_ROOT/versions/ida-$requested" ]]; then
                    cli::die 'Cannot verify an unshared, managed build. Check --status.'
                fi
                cli::summary "IDA Python $requested is not installed"
                return
            fi
        elif [[ "$CAN_REMOVE" == false ]]; then
            cli::summary 'No removable IDA builds'
            return
        fi
    fi

    menu::wizard "$mode" 'Python for IDA Pro' \
        'Build or register' ida::page 4 \
        'Remove a build' ida::remove_page 1
    if [[ "$OPERATION" == remove ]]; then
        ida::lock "$remove_version"
        ida::save
        READY=true
        cli::summary "Removed IDA Python $remove_version"
    else
        ida::install
    fi
}

main "$@"
