#!/usr/bin/env bash
set -euo pipefail

source "$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/../lib/setup.sh"

run_with_pyenv() {
    # Open fd 3 after sudo. Login messages must not reach pyenv's data stream.
    common::exec_as_target bash -c 'exec bash -lc "$@" 3>&1 >&2' bash '
        command -v pyenv >/dev/null 2>&1 || export PATH="$HOME/.pyenv/bin:$PATH"
        "$@" >&3
    ' bash "$@"
}

REQUESTED_PYVER=""
REQUESTED_IDA_DIR=""
BUILD_FLAGS=()
REBUILD=false

while (( $# )); do
    case "$1" in
        --verbose|-v) BUILD_FLAGS=(--verbose) ;;
        --rebuild) REBUILD=true ;;

        --ida-dir)
            [[ $# -ge 2 && -n "$2" && "$2" != -* ]] || cli::die '--ida-dir requires a directory.'
            [[ -z "$REQUESTED_IDA_DIR" ]] || cli::die '--ida-dir was supplied twice.'
            REQUESTED_IDA_DIR="$2"
            shift
        ;;

        --help|-h)
            cli::usage './scripts/install_ida_pro_python.sh [options] [version]' \
                'Build and register Python for IDA Pro (default: latest stable Python 3 in pyenv).' \
                '-v, --verbose' 'show Python build output' \
                '    --rebuild' 'rebuild the IDA-specific Python version' \
                '    --ida-dir DIR' 'use an explicit IDA installation directory'

            exit 0
        ;;

        -*) cli::die "Unknown option: $1" ;;

        *)
            [[ -z "$REQUESTED_PYVER" ]] || cli::die "Unexpected extra argument: $1"
            REQUESTED_PYVER="$1"
        ;;
    esac

    shift
done

if [[ -n "$REQUESTED_PYVER" && ! "$REQUESTED_PYVER" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]]; then
    cli::die "Python version must be a numeric major.minor or major.minor.patch value: $REQUESTED_PYVER"
fi

common::require_linux
common::require_target_user

cli::start 'Python for IDA Pro'
cli::field 'Python' "${REQUESTED_PYVER:-Latest stable Python 3}"
cli::field 'IDA search' "${REQUESTED_IDA_DIR:-Automatic}"

if [[ "$REBUILD" == true ]]; then
    cli::field 'Build' 'Replace the IDA build'
else
    cli::field 'Build' 'Reuse a matching version'
fi

run_with_pyenv command -v pyenv >/dev/null || cli::die "pyenv not found for $TARGET_USER."
cli::success 'Check pyenv'

PYTHON_SELECTOR="${REQUESTED_PYVER:-3}"

PYVER="$(
    run_with_pyenv pyenv install --list |
        awk -v selected="$PYTHON_SELECTOR" '
            $1 ~ /^[0-9]+\.[0-9]+\.[0-9]+$/ && ($1 == selected || index($1, selected ".") == 1) {
                print $1
            }
        ' |
        LC_ALL=C sort -V |
        tail -n 1
)" || cli::die 'Could not read available versions from pyenv.'

[[ -n "$PYVER" ]] || cli::die "No stable pyenv CPython definition matches $PYTHON_SELECTOR."

PYENV_NAME="ida-$PYVER"

cli::success "Resolve Python $PYTHON_SELECTOR" "$PYVER"
cli::field 'Pyenv name' "$PYENV_NAME"

IDA_APP=""
IDA_SWITCH=""

find_ida_switch() {
    local directory="$1" allow_nested="${2:-false}" path
    local -a switches=()

    for path in "$directory/idapyswitch" "$directory/bin/idapyswitch"; do
        if common::exec_as_target test -f "$path" && common::exec_as_target test -x "$path"; then
            printf '%s\n' "$path"

            return
        fi
    done

    [[ "$allow_nested" == true ]] || return 1

    mapfile -d '' -t switches < <(
        common::exec_as_target find -H "$directory" -maxdepth 6 -xtype f \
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

if [[ -n "$REQUESTED_IDA_DIR" ]]; then
    IDA_APP="$(common::exec_as_target realpath -e -- "$REQUESTED_IDA_DIR")" ||
        cli::die "IDA directory does not exist: $REQUESTED_IDA_DIR"

    [[ -d "$IDA_APP" ]] || cli::die "Expected an IDA installation directory: $IDA_APP"

    IDA_SWITCH="$(find_ida_switch "$IDA_APP" true)" ||
        cli::die "Expected one executable idapyswitch in $IDA_APP. Pass the installation directory itself."
else
    cli::step 'Searching for IDA installations'

    shopt -s nocaseglob nullglob
    direct_candidates=(
        /opt/*ida*
        /usr/local/*ida*
        "$TARGET_HOME"/.local/*ida*
        "$TARGET_HOME"/*ida*
    )
    shopt -u nocaseglob nullglob

    mapfile -d '' -t nested_candidates < <(
        common::exec_as_target find /opt /usr/local "$TARGET_HOME" -maxdepth 4 -type d \
            -iname '*ida*' -print0 2>/dev/null | LC_ALL=C sort -z || true
    )

    select_ida_installation "${direct_candidates[@]}" "${nested_candidates[@]}"

    [[ -n "$IDA_SWITCH" ]] || cli::die 'No executable idapyswitch found under /opt, /usr/local, or home. Use --ida-dir.'
fi

cli::field 'IDA path' "$IDA_APP"

PYENV_ROOT="$(run_with_pyenv pyenv root)"
[[ "$PYENV_ROOT" == /* && "$PYENV_ROOT" != *$'\n'* ]] || cli::die "Could not resolve the pyenv root."

VERSIONS_DIR="${PYENV_ROOT%/}/versions"
PYENV_PFX="$VERSIONS_DIR/$PYENV_NAME"
BUILD_DIR="$VERSIONS_DIR/.$PYENV_NAME.dotfiles-build"
BACKUP="$BUILD_DIR/previous"
BUILD_STARTED=false
BUILD_READY=false

cleanup_build() {
    local status=$?

    if (( status != 0 )); then
        if [[ -e "$BACKUP" || -L "$BACKUP" ]]; then
            if ! common::exec_as_target rm -rf -- "$PYENV_PFX" ||
                ! common::exec_as_target mv -T -- "$BACKUP" "$PYENV_PFX"; then
                cli::error "Could not restore the previous installation. Its backup is in $BACKUP."

                return "$status"
            fi
        elif [[ "$BUILD_STARTED" == true && "$BUILD_READY" == false ]]; then
            if ! common::exec_as_target rm -rf -- "$PYENV_PFX"; then
                cli::error "Could not remove the incomplete installation: $PYENV_PFX"

                return "$status"
            fi
        fi
    fi

    common::exec_as_target rm -rf -- "$BUILD_DIR"
}

if [[ "$REBUILD" == true || ! -d "$PYENV_PFX" ]] ||
    common::exec_as_target test -w "$VERSIONS_DIR"; then
    common::exec_as_target mkdir -p -- "$VERSIONS_DIR"
    common::exec_as_target mkdir -m 700 -- "$BUILD_DIR" ||
        cli::die "Could not start the setup. Check for another run or a previous backup at $BUILD_DIR."

    trap cleanup_build EXIT
    trap 'exit 129' HUP
    trap 'exit 130' INT
    trap 'exit 143' TERM
fi

if [[ -d "$PYENV_PFX" && "$REBUILD" == false ]]; then
    cli::step "Reusing $PYENV_NAME"
else
    if [[ -e "$PYENV_PFX" || -L "$PYENV_PFX" ]]; then
        [[ "$REBUILD" == true ]] || cli::die "$PYENV_PFX already exists. Review it before using --rebuild."

        cli::step "Rebuilding $PYENV_NAME"
        common::exec_as_target mv -T -- "$PYENV_PFX" "$BACKUP"
    else
        cli::step "Building Python $PYVER as $PYENV_NAME"
    fi

    BUILD_STARTED=true
    run_with_pyenv env PYTHON_CONFIGURE_OPTS='--enable-shared --enable-optimizations --with-lto' \
        PYTHON_CFLAGS='-march=native -mtune=native' pyenv install "${BUILD_FLAGS[@]}" "$PYVER:$PYENV_NAME"
fi

PYTHON_ABI="${PYVER%.*}"

[[ -d "$PYENV_PFX" && ! -L "$PYENV_PFX" ]] ||
    cli::die "Expected an IDA-specific Python directory at $PYENV_PFX. Rerun with --rebuild."

BUILD_ROOT="$(common::exec_as_target realpath -e -- "$PYENV_PFX")" ||
    cli::die "Could not resolve $PYENV_PFX. Rerun with --rebuild."

PYTHON_EXE="$(common::exec_as_target realpath -e -- "$BUILD_ROOT/bin/python$PYTHON_ABI")" ||
    cli::die "The Python executable is missing in $PYENV_PFX. Rerun with --rebuild."

[[ "$PYTHON_EXE" == "$BUILD_ROOT/"* && -f "$PYTHON_EXE" ]] && common::exec_as_target test -x "$PYTHON_EXE" ||
    cli::die "Expected an executable Python inside $PYENV_PFX. Rerun with --rebuild."

# Inspect CPython's installed version header without starting Python.
VERSION_HEADER=''

for header in "$BUILD_ROOT/include/python$PYTHON_ABI/patchlevel.h" \
              "$BUILD_ROOT/include/python${PYTHON_ABI}m/patchlevel.h"; do
    resolved="$(common::exec_as_target realpath -e -- "$header" 2>/dev/null)" || continue

    if [[ "$resolved" == "$BUILD_ROOT/"* && -f "$resolved" ]]; then
        VERSION_HEADER="$resolved"
        break
    fi
done

[[ -n "$VERSION_HEADER" ]] ||
    cli::die "No Python version header inside $PYENV_PFX. Rerun with --rebuild."

BUILT_VERSION=''
version_pattern='^[[:blank:]]*#[[:blank:]]*define[[:blank:]]+PY_VERSION[[:blank:]]+"([^"]+)"'

while IFS= read -r line || [[ -n "$line" ]]; do
    if [[ "$line" =~ $version_pattern ]]; then
        BUILT_VERSION="${BASH_REMATCH[1]}"
        break
    fi
done < "$VERSION_HEADER"

[[ "$BUILT_VERSION" == "$PYVER" ]] ||
    cli::die "Expected Python $PYVER in $PYENV_PFX; found ${BUILT_VERSION:-no version}. Rerun with --rebuild."

LIBPY=''

for lib_abi in "$PYTHON_ABI" "${PYTHON_ABI}m"; do
    for library in "$BUILD_ROOT/lib/libpython$lib_abi.so" "$BUILD_ROOT"/lib/libpython"$lib_abi".so.*; do
        resolved="$(common::exec_as_target realpath -e -- "$library" 2>/dev/null)" || continue

        if [[ "$resolved" == "$BUILD_ROOT/"* && -f "$resolved" && -s "$resolved" ]]; then
            LIBPY="$resolved"
            break 2
        fi
    done
done

[[ -n "$LIBPY" ]] || cli::die "No libpython shared object inside $PYENV_PFX. Rerun with --rebuild."
BUILD_READY=true

cli::success 'Validate Python build' "$PYVER"
cli::detail "$PYENV_PFX"

cli::step 'Registering Python with IDA Pro'

common::exec_as_target "$IDA_SWITCH" --force-path "$LIBPY" ||
    cli::die "Registration failed for $IDA_APP. Check the tool output and rerun with --ida-dir if needed."

cli::summary "IDA Pro registered with Python $PYVER"
