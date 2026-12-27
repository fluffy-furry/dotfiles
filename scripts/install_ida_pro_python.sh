#!/usr/bin/env bash
set -euo pipefail

source "$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/../lib/setup.sh"

MODE=menu
REQUESTED=''
IDA_DIR=''
REBUILD=false
VERBOSE=false

ida::usage() {
    cli::usage './scripts/install_ida_pro_python.sh [options] [version]' \
        'Build Python with pyenv and point IDA Pro at it. The default is the latest Python 3.' \
        '--ida-dir DIR' 'use this IDA folder' \
        '--rebuild' 'build again and keep the old build' \
        '-v, --verbose' 'show the build output' \
        '--remove' 'remove a build' \
        '--yes' 'do not ask' \
        '--status' 'list builds'
}

# Print the idapyswitch inside an IDA folder.
ida::find_switch() {
    local directory="$1" depth="$2" path
    local -a found=()

    for path in "$directory/idapyswitch" "$directory/bin/idapyswitch"; do
        if [[ -f "$path" && -x "$path" ]]; then
            printf '%s\n' "$path"

            return
        fi
    done

    mapfile -d '' -t found < <(
        find -H "$directory" -maxdepth "$depth" -xtype f -name idapyswitch -executable -print0 2>/dev/null
    )

    (( ${#found[@]} == 1 )) || return 1
    printf '%s\n' "${found[0]}"
}

# Pick the highest version number, or the newest folder when none has a number.
ida::find_newest() {
    local directory switch key best=''

    for directory in "$@"; do
        [[ -d "$directory" ]] || continue
        switch="$(ida::find_switch "$directory" 1)" || continue

        if [[ "${directory##*/}" =~ [0-9]+(\.[0-9]+)+ ]]; then
            key="1.${BASH_REMATCH[0]}"
        else
            key="0.$(stat -Lc %Y -- "$directory")"
        fi

        if [[ "$key" != "$best" && "$(printf '%s\n' "$key" "$best" | sort -V | tail -n 1)" == "$key" ]]; then
            best="$key"
            IDA_SWITCH="$switch"
        fi
    done
}

ida::find_app() {
    local -a candidates=()

    IDA_SWITCH=''

    if [[ -n "$IDA_DIR" ]]; then
        # Neither the menu nor a quoted option expands a leading tilde.
        IDA_DIR="${IDA_DIR/#\~\//$HOME/}"
        [[ -d "$IDA_DIR" ]] || cli::die "No such folder: $IDA_DIR"

        IDA_SWITCH="$(ida::find_switch "$(realpath -e -- "$IDA_DIR")" 6)" ||
            cli::die "No idapyswitch in $IDA_DIR."

        return
    fi

    mapfile -d '' -t candidates < <(
        find /opt /usr/local "$HOME" "$HOME/.local" -maxdepth 4 -type d -iname '*ida*' -print0 2>/dev/null
    )

    ida::find_newest "${candidates[@]}"
}

ida::library() {
    local prefix="$1" version="$2" short library

    short="${version%.*}"

    for library in "$prefix/lib/libpython$short.so" "$prefix/lib/libpython$short.so.1.0"; do
        if [[ -s "$library" ]]; then
            realpath -e -- "$library"

            return
        fi
    done

    return 1
}

ida::is_complete() {
    local prefix="$1" version="$2"

    [[ -x "$prefix/bin/python${version%.*}" ]] && ida::library "$prefix" "$version" >/dev/null
}

# List finished builds in BUILDS, and the ones this script made in OWN_BUILDS.
ida::scan() {
    local prefix version

    BUILDS=()
    OWN_BUILDS=()
    CAN_REMOVE=false

    for prefix in "$PYENV_DIR"/versions/ida-*; do
        version="${prefix##*/ida-}"

        [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || continue
        ida::is_complete "$prefix" "$version" || continue

        BUILDS+=("$version")

        if [[ -f "$prefix/.dotfiles-ida" && ! -L "$prefix" ]]; then
            OWN_BUILDS+=("$version")
            CAN_REMOVE=true
        fi
    done
}

ida::status() {
    local version

    case "${#BUILDS[@]}" in
        0) printf 'Not installed\n' ;;
        1) printf '%s\n' "${BUILDS[0]}" ;;
        *) printf '%s builds\n' "${#BUILDS[@]}" ;;
    esac

    for version in "${BUILDS[@]}"; do
        cli::detail "$PYENV_DIR/versions/ida-$version"
    done
}

# Print stable versions, newest first.
ida::list_versions() {
    "$PYENV" install --list | awk '$1 ~ /^[0-9]+\.[0-9]+\.[0-9]+$/ { print $1 }' | sort -rV
}

ida::resolve_version() {
    local selector="${REQUESTED:-3}"

    if [[ "$selector" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
        PYTHON_VERSION="$selector"
    else
        [[ -x "$PYENV" ]] || cli::die 'Install pyenv first.'

        PYTHON_VERSION="$(ida::list_versions | awk -v prefix="$selector." 'index($1, prefix) == 1' | head -n 1)"

        [[ -n "$PYTHON_VERSION" ]] || cli::die "pyenv has no Python $selector."
    fi

    PREFIX="$PYENV_DIR/versions/ida-$PYTHON_VERSION"
}

ida::folder_page() {
    menu::ask_folder 'IDA Pro folder' 'The folder with idapyswitch in it' "$IDA_DIR"
    IDA_DIR="$MENU_VALUE"
}

# Offer the latest patch release of the five newest Python 3 versions.
ida::version_page() {
    local version MENU_NOTE
    local -a versions=() MENU_DETAILS=()

    ida::find_app
    MENU_NOTE="For ${IDA_SWITCH%/*}"

    mapfile -t versions < <(ida::list_versions | awk -F . '$1 == 3 && !seen[$2]++' | head -n 5)

    for version in "${versions[@]}"; do
        if ida::is_complete "$PYENV_DIR/versions/ida-$version" "$version"; then
            MENU_DETAILS+=(built)
        else
            MENU_DETAILS+=('')
        fi
    done

    menu::page select 'Python version' "$MENU_INDEX" "${versions[@]}"
    REQUESTED="${versions[MENU_INDEX]}"
}

ida::confirm_page() {
    local action=Build MENU_ACCEPT=Build

    ida::find_app
    [[ -n "$IDA_SWITCH" ]] || cli::die 'IDA Pro not found. Use --ida-dir.'

    ida::resolve_version

    if [[ "$REBUILD" == false ]] && ida::is_complete "$PREFIX" "$PYTHON_VERSION"; then
        action=Python
        MENU_ACCEPT=Switch
    fi

    menu::confirm 'Python for IDA Pro' "$action" "$PREFIX" IDA "${IDA_SWITCH%/*}"
}

ida::page() {
    local -a pages=(ida::version_page ida::confirm_page)

    if [[ "$MODE" != menu ]]; then
        ida::confirm_page

        return
    fi

    if [[ "$ASK_FOLDER" == true ]]; then
        pages=(ida::folder_page "${pages[@]}")
    fi

    "${pages[$1]}"
}

ida::remove_page() {
    if [[ "$MODE" == menu ]] && (( $1 == 0 )); then
        menu::page select 'Remove a build' "$MENU_INDEX" "${OWN_BUILDS[@]}"
        REQUESTED="${OWN_BUILDS[MENU_INDEX]}"

        return
    fi

    # The files move instead of being deleted, since you may have installed packages in there.
    menu::confirm "Remove Python $REQUESTED" \
        Move "$PYENV_DIR/versions/ida-$REQUESTED" \
        To "$PYENV_DIR/removed" \
        IDA 'must be on another Python first'
}

ida::compile() {
    local -a flags=()

    if [[ "$VERBOSE" == true ]]; then
        flags=(--verbose)
    fi

    env PYENV_ROOT="$PYENV_DIR" \
        PYTHON_CONFIGURE_OPTS='--enable-shared --enable-optimizations --with-lto' \
        PYTHON_CFLAGS='-march=native -mtune=native' \
        "$PYENV" install "${flags[@]}" "$PYTHON_VERSION:ida-$PYTHON_VERSION"
}

# Move a build out of pyenv. You may have installed packages in it, so keep the files.
ida::set_aside() {
    local version="$1"

    MOVED_TO="$PYENV_DIR/removed/ida-$version-$(date +%Y%m%d-%H%M%S)"

    mkdir -p -- "$PYENV_DIR/removed"
    mv -T -- "$PYENV_DIR/versions/ida-$version" "$MOVED_TO"
}

ida::restore() {
    if [[ -n "$BACKUP" && -d "$BACKUP" ]]; then
        rm -rf -- "${PREFIX:?}"
        mv -T -- "$BACKUP" "$PREFIX"
        cli::warn 'The old build is back in place.'
    fi
}

ida::build() {
    local label="Python $PYTHON_VERSION build"

    [[ -x "$PYENV" ]] || cli::die 'Install pyenv first.'

    BACKUP=''

    if [[ -e "$PREFIX" ]]; then
        [[ -f "$PREFIX/.dotfiles-ida" && ! -L "$PREFIX" ]] ||
            cli::die "$PREFIX is broken or was not built by this script. Move it away first."

        trap ida::restore EXIT
        ida::set_aside "$PYTHON_VERSION"
        BACKUP="$MOVED_TO"
    fi

    if [[ "$VERBOSE" == true ]]; then
        ida::compile || cli::die 'The build failed.'
    else
        cli::run "$label" ida::compile || exit 1
    fi

    ida::is_complete "$PREFIX" "$PYTHON_VERSION" || cli::die "$PREFIX has no libpython."
    touch -- "$PREFIX/.dotfiles-ida"

    if [[ -n "$BACKUP" ]]; then
        trap - EXIT
        cli::detail "The old build is in $BACKUP"
    fi
}

ida::install() {
    if [[ "$REBUILD" == true ]] || ! ida::is_complete "$PREFIX" "$PYTHON_VERSION"; then
        ida::build
    fi

    cli::run idapyswitch \
        "$IDA_SWITCH" --force-path "$(ida::library "$PREFIX" "$PYTHON_VERSION")" || exit 1
}

ida::remove() {
    [[ " ${OWN_BUILDS[*]} " == *" $REQUESTED "* ]] || cli::die "This script did not build Python $REQUESTED."

    ida::set_aside "$REQUESTED"
    cli::success "moved Python $REQUESTED to $MOVED_TO"
}

ida::parse_args() {
    if (( $# )); then
        MODE=review
    fi

    while (( $# )); do
        case "$1" in
            -v|--verbose) VERBOSE=true ;;
            --rebuild) REBUILD=true ;;
            --remove) OPERATION=remove ;;
            --yes) MODE=yes ;;

            --ida-dir)
                [[ -n "${2:-}" && "$2" != -* ]] || cli::die '--ida-dir needs a folder.'
                IDA_DIR="$2"
                shift
            ;;

            -*) cli::die "Unknown option: $1" ;;

            *)
                [[ "$1" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]] || cli::die 'Use a version like 3.12 or 3.12.5.'
                REQUESTED="$1"
            ;;
        esac

        shift
    done

    [[ "$OPERATION" == remove ]] || return 0

    if [[ "$MODE" == yes && -z "$REQUESTED" ]]; then
        cli::die '--remove --yes needs a version.'
    fi

    if [[ -z "$REQUESTED" ]]; then
        MODE=menu
    fi
}

main() {
    if [[ "${1:-}" == --help || "${1:-}" == -h ]]; then
        ida::usage

        return
    fi

    common::user_setup "$@"

    PYENV_DIR="${PYENV_ROOT:-$HOME/.pyenv}"
    PYENV="$PYENV_DIR/bin/pyenv"
    ida::scan

    if [[ "${1:-}" == --status ]]; then
        ida::status

        return
    fi

    ida::parse_args "$@"

    if [[ "$OPERATION" == remove && "$CAN_REMOVE" == false ]]; then
        printf 'Nothing to remove.\n'

        return
    fi

    ASK_FOLDER=false

    if [[ "$OPERATION" == install && "$MODE" == menu ]]; then
        [[ -x "$PYENV" ]] || cli::die 'Install pyenv first.'
        ida::find_app

        if [[ -z "$IDA_SWITCH" ]]; then
            ASK_FOLDER=true
        fi
    fi

    menu::wizard "$MODE" 'Python for IDA Pro' \
        'Build or switch' ida::page 0 \
        Remove ida::remove_page 1

    cli::start 'Python for IDA Pro'

    if [[ "$OPERATION" == remove ]]; then
        ida::remove
    else
        ida::install
    fi
}

main "$@"
