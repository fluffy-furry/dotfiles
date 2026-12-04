#!/usr/bin/env bash

set -euo pipefail

ida::message() {
    local prefix="$1" style="$2" message="$3"

    if [[ -z "${NO_COLOR+x}" && -z "${DOTFILES_NO_COLOR:-}" ]] &&
        [[ -n "${DOTFILES_COLOR:-}" || ( -t 1 && "${TERM:-dumb}" != dumb ) ]]; then
        printf '\033[%sm%s\033[0m %s\n' "$style" "$prefix" "$message"
    else
        printf '%s %s\n' "$prefix" "$message"
    fi
}

ida::step() { ida::message '==>' '1;36' "$*"; }
ida::detail() { printf '    %s\n' "$*"; }
ida::field() { printf '    %-11s  %s\n' "$1" "$2"; }
ida::warn() { ida::message 'warning:' '1;33' "$*" >&2; }
ida::die() { ida::message 'error:' '1;31' "$*" >&2; exit 1; }

ida::usage() {
    printf '%s\n' \
        'Usage: ./ida_pyenv.sh [options] [version]' \
        '' \
        'Build or reuse an IDA-specific Python on macOS (default: 3.13.8).' \
        '' \
        'Options:' \
        '  -v, --verbose       show Python build output' \
        '      --ida-dir PATH  use a specific IDA application bundle' \
        '      --yes           apply without confirmation' \
        '  -h, --help          show this help' \
        '' \
        '    Supply a full Python 3 version, such as 3.13.8.' \
        '    Other pyenv versions are never removed.'
}

ida::find_app() (
    local requested="$1" app selected=''

    if [[ -n "$requested" ]]; then
        app="$(cd -P -- "$requested" 2>/dev/null && pwd -P)" ||
            ida::die "IDA application bundle not found: $requested"
        [[ -f "$app/Contents/MacOS/idapyswitch" && -x "$app/Contents/MacOS/idapyswitch" ]] ||
            ida::die "No executable idapyswitch in $app. Pass the .app directory to --ida-dir."
        printf '%s\n' "$app"
        return
    fi

    shopt -s nullglob nocaseglob
    local count=0
    local -a candidates=()
    for app in /Applications/*ida*.app /Applications/*/*ida*.app /Applications/*/*/*ida*.app; do
        [[ -f "$app/Contents/MacOS/idapyswitch" && -x "$app/Contents/MacOS/idapyswitch" ]] || continue
        selected="$app"
        candidates[count]="$app"
        count=$((count + 1))
    done
    case "$count" in
        0) ida::die 'No usable IDA application found under /Applications. Use --ida-dir.' ;;
        1) printf '%s\n' "$selected" ;;
        *)
            ida::step 'Multiple IDA applications found' >&2
            for app in "${candidates[@]}"; do ida::detail "$app" >&2; done
            ida::die 'Use --ida-dir to select a bundle.'
        ;;
    esac
)

ida::artifact_path() {
    local root="$1" path="$2" directory target hops

    for (( hops=0; hops<40; hops++ )); do
        directory="$(cd -P -- "${path%/*}" 2>/dev/null && pwd -P)" || return 1
        path="${directory%/}/${path##*/}"
        [[ "$path" == "$root/"* ]] || return 1

        if [[ ! -L "$path" ]]; then
            [[ -f "$path" ]] || return 1
            printf '%s\n' "$path"
            return
        fi

        target="$(readlink "$path")" || return 1
        case "$target" in
            /*) path="$target" ;;
            *) path="$directory/$target" ;;
        esac
    done
    return 1
}

ida::build_version() {
    local line pattern='^[[:blank:]]*#[[:blank:]]*define[[:blank:]]+PY_VERSION[[:blank:]]+"([^"]+)"'

    while IFS= read -r line || [[ -n "$line" ]]; do
        if [[ "$line" =~ $pattern ]]; then
            printf '%s\n' "${BASH_REMATCH[1]}"
            return
        fi
    done < "$1"
    return 1
}

ida::find_library() {
    local prefix="$1" version="$2" abi="${2%.*}"
    local root framework executable candidate artifact built_version=''

    root="$(cd -P -- "$prefix" && pwd -P)" || return 1
    framework="$root/Python.framework/Versions/$abi"
    executable="$(ida::artifact_path "$root" "$root/bin/python$abi")" || return 1
    [[ -x "$executable" ]] || return 1

    # Inspect the installed CPython header rather than running an interpreter.
    for candidate in "$root/include/python$abi/patchlevel.h" "$root/include/python${abi}m/patchlevel.h" \
        "$framework/include/python$abi/patchlevel.h" "$framework/include/python${abi}m/patchlevel.h" \
        "$framework/Headers/patchlevel.h"; do
        artifact="$(ida::artifact_path "$root" "$candidate")" || continue
        built_version="$(ida::build_version "$artifact")" || return 1
        break
    done
    [[ "$built_version" == "$version" ]] || return 1

    for candidate in "$framework/Python" "$root/lib/libpython$version.dylib" \
        "$root/lib/libpython$abi.dylib" "$root/lib/libpython${abi}m.dylib"; do
        artifact="$(ida::artifact_path "$root" "$candidate")" || continue
        [[ -s "$artifact" ]] || continue
        printf '%s\n' "$artifact"
        return
    done
    return 1
}

ida::confirm() {
    local answer

    [[ -t 0 && -t 2 ]] || ida::die 'Confirmation needs terminal stdin and stderr. Use --yes to skip it.'
    while true; do
        if ! IFS= read -r -p '    Apply changes? [y/N] ' answer; then
            printf '\n' >&2
            ida::die 'Input ended before confirmation; no changes were applied.'
        fi
        case "$answer" in
            [yY]|[yY][eE][sS]) return 0 ;;
            ''|[nN]|[nN][oO]) return 1 ;;
            *) ida::warn 'Enter y or n.' ;;
        esac
    done
}

ida::build() (
    prefix="$1" version="$2" name="$3" verbose="$4"
    lock="${prefix%/*}/.$name.dotfiles-build"
    mkdir -p -- "${prefix%/*}"
    mkdir -m 700 -- "$lock" || ida::die "Could not lock the IDA build: $lock"
    trap 'rmdir -- "$lock" || true' EXIT
    trap 'exit 129' HUP
    trap 'exit 130' INT
    trap 'exit 143' TERM

    [[ ! -e "$prefix" && ! -L "$prefix" ]] || ida::die 'The IDA build appeared after review. Rerun setup.'
    args=(install)
    [[ "$verbose" == false ]] || args+=(--verbose)
    PYTHON_CONFIGURE_OPTS='--enable-framework --enable-optimizations --with-lto' \
        pyenv "${args[@]}" "$version:$name" ||
        ida::die "Could not build $name. Check pyenv's output and inspect $prefix before retrying."
)

main() {
    local requested='' app_override='' verbose=false yes=false
    local version app switch root name prefix library='' action

    while (( $# )); do
        case "$1" in
            -h|--help) ida::usage; return 0 ;;
            -v|--verbose) verbose=true ;;
            --yes) yes=true ;;
            --ida-dir)
                [[ $# -ge 2 && -n "$2" && "$2" != -* ]] || ida::die '--ida-dir requires a path.'
                [[ -z "$app_override" ]] || ida::die '--ida-dir was supplied twice.'
                app_override="$2"
                shift
            ;;
            -*) ida::die "Unknown option: $1" ;;
            *)
                [[ -z "$requested" ]] || ida::die "Unexpected extra argument: $1"
                requested="$1"
            ;;
        esac
        shift
    done

    version="${requested:-3.13.8}"
    [[ "$version" =~ ^3\.[0-9]+\.[0-9]+$ ]] || ida::die 'Use a full Python 3 version, such as 3.13.8.'
    [[ "$(uname -s)" == Darwin ]] || ida::die 'This installer requires macOS.'
    (( EUID != 0 )) || ida::die 'Run this script as your user, without sudo.'
    command -v pyenv >/dev/null 2>&1 || ida::die 'pyenv not found. Install pyenv, then rerun this script.'

    app="$(ida::find_app "$app_override")" || return 1
    switch="$app/Contents/MacOS/idapyswitch"
    root="$(pyenv root)" || ida::die 'Could not resolve the pyenv root.'
    [[ "$root" == /* && "$root" != / && "$root" != *$'\n'* ]] || ida::die 'Expected an absolute pyenv root.'
    root="${root%/}"
    [[ ! -L "$root/versions" ]] || ida::die 'Refusing to install through a symlinked pyenv versions directory.'
    name="ida-$version"
    prefix="$root/versions/$name"
    [[ ! -e "$root/versions/.$name.dotfiles-build" && ! -L "$root/versions/.$name.dotfiles-build" ]] ||
        ida::die "Another setup or an unfinished build exists for $name. Review $root/versions/.$name.dotfiles-build."

    if [[ -e "$prefix" || -L "$prefix" ]]; then
        [[ -d "$prefix" && ! -L "$prefix" ]] || ida::die "Refusing to use a non-directory or symlink: $prefix"
        library="$(ida::find_library "$prefix" "$version")" || ida::die "The existing build at $prefix is not usable. Review it before retrying."
        action='Reuse the IDA-specific Python'
    else
        action='Build an IDA-specific Python'
    fi

    {
        ida::step 'Review proposed changes'
        ida::field 'IDA bundle' "$app"
        ida::field 'Python' "$version ($name)"
        ida::field 'Install path' "$prefix"
        ida::field 'Action' "$action"
        ida::field 'Register' "$switch"
        printf '\n'
    } >&2

    if [[ "$yes" == false ]] && ! ida::confirm; then
        ida::message '    Cancelled' '1' 'No Python or IDA changes.' >&2
        return 0
    fi

    [[ ! -L "$root/versions" ]] || ida::die 'The pyenv versions directory changed after review.'
    if [[ -z "$library" ]]; then
        ida::step "Building Python $version as $name"
        ida::build "$prefix" "$version" "$name" "$verbose"
    fi

    [[ -d "$prefix" && ! -L "$prefix" ]] || ida::die "No IDA-specific build at $prefix. Check pyenv version-alias support."
    library="$(ida::find_library "$prefix" "$version")" || ida::die "No usable Python library at $prefix. IDA registration was not changed."
    ida::step 'Registering Python with IDA'
    ida::detail "$library"
    if ! "$switch" --force-path "$library"; then
        ida::warn 'Check the tool output and verify that the Python and IDA architectures match.'
        ida::die 'Registration failed. The IDA-specific Python is still available.'
    fi
    ida::message '    Finished' '1;32' "IDA Pro registered with Python $version"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
