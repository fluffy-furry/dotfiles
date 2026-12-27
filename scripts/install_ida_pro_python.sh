#!/usr/bin/env bash
set -euo pipefail

source "$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/../lib/setup.sh"

DEFAULT_PYTHON=3.13

REQUESTED=''
IDA_DIR=''
REBUILD=false
VERBOSE=false
VERSIONS=()

ida::usage() {
    cli::usage './scripts/install_ida_pro_python.sh [options] [version]' \
        "Build Python with pyenv and point IDA Pro at it. The default is Python $DEFAULT_PYTHON." \
        '--ida-dir DIR' 'use this IDA app' \
        '--rebuild' 'build again and keep the old build' \
        '-v, --verbose' 'show the build output' \
        '--remove' 'remove a build' \
        '--yes' 'do not ask' \
        '--status' 'list builds'
}

ida::find_program() {
    local name="$1" candidate

    for candidate in "$(type -P "$name" || true)" "$HOME/.pyenv/bin/$name" "/opt/homebrew/bin/$name" "/usr/local/bin/$name"; do
        if [[ -x "$candidate" ]]; then
            printf '%s\n' "$candidate"

            return
        fi
    done
}

ida::find_pyenv() {
    PYENV="$(ida::find_program pyenv)"
    PYENV_DIR="${PYENV_ROOT:-$HOME/.pyenv}"

    if [[ -n "$PYENV" ]]; then
        PYENV_DIR="$("$PYENV" root)"
    fi
}

# Pick the app with the highest version number in its name.
ida::find_newest() {
    local app key best=''

    for app in "$@"; do
        [[ -x "$app/Contents/MacOS/idapyswitch" ]] || continue
        key=0

        if [[ "$app" =~ [0-9]+(\.[0-9]+)+ ]]; then
            key="${BASH_REMATCH[0]}"
        fi

        if [[ -z "$best" || ( "$key" != "$best" && "$(printf '%s\n' "$key" "$best" | sort -V | tail -n 1)" == "$key" ) ]]; then
            best="$key"
            IDA_SWITCH="$app/Contents/MacOS/idapyswitch"
        fi
    done
}

ida::find_app() {
    local found

    IDA_SWITCH=''

    if [[ -z "$IDA_DIR" ]]; then
        shopt -s nullglob nocaseglob
        ida::find_newest \
            /Applications/*ida*.app /Applications/*/*ida*.app /Applications/*/*/*ida*.app \
            "$HOME"/Applications/*ida*.app
        shopt -u nullglob nocaseglob

        return
    fi

    IDA_DIR="$(menu::clean_path "$IDA_DIR")"
    [[ -d "$IDA_DIR" ]] || cli::die "No such folder: $IDA_DIR"

    found="$(find "$IDA_DIR" -maxdepth 5 -name idapyswitch -type f 2>/dev/null)" || true

    [[ -n "$found" ]] || cli::die "No idapyswitch in $IDA_DIR."
    [[ "$found" != *$'\n'* ]] || cli::die "More than one IDA in $IDA_DIR."

    IDA_SWITCH="$found"
}

# Print the .app that holds idapyswitch.
ida::app() {
    printf '%s' "${IDA_SWITCH%/Contents/MacOS/idapyswitch}"
}

ida::library() {
    local prefix="$1" version="$2" short library

    short="${version%.*}"

    for library in "$prefix/Python.framework/Versions/$short/Python" "$prefix/lib/libpython$short.dylib"; do
        if [[ -s "$library" ]]; then
            printf '%s/%s\n' "$(cd -P -- "$(dirname -- "$library")" && pwd)" "${library##*/}"

            return
        fi
    done

    return 1
}

ida::is_complete() {
    local prefix="$1" version="$2"

    [[ -x "$prefix/bin/python${version%.*}" ]] && ida::library "$prefix" "$version" >/dev/null
}

# List finished builds in BUILDS, newest first, and the ones this script made in OWN_BUILDS.
ida::scan() {
    local version prefix

    BUILDS=()
    OWN_BUILDS=()

    while IFS= read -r version; do
        prefix="$PYENV_DIR/versions/ida-$version"

        [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || continue
        ida::is_complete "$prefix" "$version" || continue

        BUILDS+=("$version")

        if [[ -f "$prefix/.dotfiles-ida" && ! -L "$prefix" ]]; then
            OWN_BUILDS+=("$version")
            CAN_REMOVE=true
        fi
    done < <(ls "$PYENV_DIR/versions" 2>/dev/null | sed -n 's/^ida-//p' | sort -rV)
}

ida::is_built() {
    [[ " ${BUILDS[*]-} " == *" $1 "* ]]
}

ida::status() {
    local version

    if (( ${#BUILDS[@]} == 0 )); then
        printf 'Not installed\n'

        return
    fi

    printf 'Installed\n'

    for version in "${BUILDS[@]}"; do
        cli::detail "$version" "$PYENV_DIR/versions/ida-$version"
    done
}

# Print stable versions, newest first.
ida::list_versions() {
    "$PYENV" install --list | awk '$1 ~ /^[0-9]+\.[0-9]+\.[0-9]+$/ { print $1 }' | sort -rV
}

# Turn "3.13" into a full version. Prefer one that is already built.
ida::resolve_version() {
    local selector="${REQUESTED:-$DEFAULT_PYTHON}" version

    PYTHON_VERSION=''

    if [[ "$selector" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
        PYTHON_VERSION="$selector"
    elif [[ "$REBUILD" == false ]]; then
        for version in ${BUILDS[@]+"${BUILDS[@]}"}; do
            if [[ "$version" == "$selector".* ]]; then
                PYTHON_VERSION="$version"
                break
            fi
        done
    fi

    if [[ -z "$PYTHON_VERSION" && -n "$PYENV" ]]; then
        PYTHON_VERSION="$(ida::list_versions | awk -v prefix="$selector." 'index($1, prefix) == 1 && !found++')"
        [[ -n "$PYTHON_VERSION" ]] || cli::die "pyenv has no Python $selector."
    fi

    PREFIX="$PYENV_DIR/versions/ida-$PYTHON_VERSION"
}

# Offer finished builds, then the latest patch release of the five newest Python 3 versions.
ida::load_versions() {
    local version

    VERSIONS=(${BUILDS[@]+"${BUILDS[@]}"})

    if [[ -z "$PYENV" ]]; then
        VERSIONS+=(3.14 3.13 3.12 3.11 3.10)
    else
        while IFS= read -r version; do
            if ! ida::is_built "$version"; then
                VERSIONS+=("$version")
            fi
        done < <(ida::list_versions | awk -F . '$1 == 3 && !seen[$2]++ && ++count <= 5')
    fi

    (( ${#VERSIONS[@]} )) || cli::die 'pyenv listed no Python versions.'

    # Start on the default version when nothing is built yet.
    if (( ${#BUILDS[@]} == 0 )); then
        for version in "${!VERSIONS[@]}"; do
            if [[ "${VERSIONS[version]}." == "$DEFAULT_PYTHON".* ]]; then
                MENU_INDEX=$version
            fi
        done
    fi
}

ida::folder_page() {
    menu::ask_folder 'IDA Pro app' 'IDA was not found. Drag the app here.' "$IDA_DIR"
    IDA_DIR="$MENU_VALUE"
}

ida::version_page() {
    local version MENU_NOTE
    local -a MENU_STATES=()

    ida::find_app
    MENU_NOTE="$(ida::app)"
    MENU_NOTE="${MENU_NOTE##*/}"

    if (( ${#VERSIONS[@]} == 0 )); then
        ida::load_versions
    fi

    for version in "${VERSIONS[@]}"; do
        if ida::is_built "$version"; then
            MENU_STATES+=(on)
        else
            MENU_STATES+=(off)
        fi
    done

    menu::page select 'Python version' "$MENU_INDEX" "${VERSIONS[@]}"
    REQUESTED="${VERSIONS[MENU_INDEX]}"
}

ida::confirm_page() {
    local MENU_ACCEPT=BUILD
    local -a fields=()

    ida::find_app
    [[ -n "$IDA_SWITCH" ]] || cli::die 'IDA Pro not found. Use --ida-dir.'

    ida::resolve_version

    if [[ -z "$PYTHON_VERSION" ]]; then
        fields=(install 'pyenv, with Homebrew' build "Python ${REQUESTED:-$DEFAULT_PYTHON}")
    elif [[ "$REBUILD" == false ]] && ida::is_complete "$PREFIX" "$PYTHON_VERSION"; then
        MENU_ACCEPT=SWITCH
        fields=(python "$PREFIX")
    elif [[ -z "$PYENV" ]]; then
        fields=(install 'pyenv, with Homebrew' build "$PREFIX")
    else
        fields=(build "$PREFIX")
    fi

    menu::confirm 'Python for IDA Pro' "${fields[@]}" ida "$(ida::app)"
}

ida::page() {
    local step="$1"

    if [[ "$MODE" == menu ]]; then
        if [[ "$ASK_FOLDER" == true ]]; then
            step=$((step - 1))
        fi

        case "$step" in
            -1)
                ida::folder_page

                return
            ;;

            0)
                ida::version_page

                return
            ;;
        esac
    fi

    ida::confirm_page
}

ida::remove_page() {
    if [[ "$MODE" == menu ]] && (( $1 == 0 )); then
        menu::page select 'Remove a build' "$MENU_INDEX" "${OWN_BUILDS[@]}"
        REQUESTED="${OWN_BUILDS[MENU_INDEX]}"

        return
    fi

    # The files move instead of being deleted, since you may have installed packages in there.
    menu::confirm "Remove Python $REQUESTED" \
        move "$PYENV_DIR/versions/ida-$REQUESTED" \
        to "$PYENV_DIR/removed" \
        ida 'must be on another Python first'
}

ida::install_pyenv() {
    local brew

    brew="$(ida::find_program brew)"
    cli::run pyenv "$brew" install pyenv || cli::die 'Homebrew could not install pyenv.'

    ida::find_pyenv
    [[ -n "$PYENV" ]] || cli::die 'Homebrew did not install pyenv.'

    ida::resolve_version
}

ida::compile() {
    local -a options=(install)

    if [[ "$VERBOSE" == true ]]; then
        options+=(--verbose)
    fi

    env PYENV_ROOT="$PYENV_DIR" \
        PYTHON_CONFIGURE_OPTS='--enable-framework --enable-optimizations --with-lto' \
        "$PYENV" "${options[@]}" "$PYTHON_VERSION:ida-$PYTHON_VERSION"
}

# Move a build out of pyenv. You may have installed packages in it, so keep the files.
ida::set_aside() {
    local version="$1"

    MOVED_TO="$PYENV_DIR/removed/ida-$version-$(date +%Y%m%d-%H%M%S)"

    mkdir -p -- "$PYENV_DIR/removed"
    mv -- "$PYENV_DIR/versions/ida-$version" "$MOVED_TO"
}

ida::restore() {
    if [[ -n "$BACKUP" && -d "$BACKUP" ]]; then
        rm -rf -- "${PREFIX:?}"
        mv -- "$BACKUP" "$PREFIX"
        printf '  The old build is back in place.\n' >&2
    fi
}

ida::build() {
    xcode-select -p >/dev/null 2>&1 || cli::die 'Python needs a compiler. Run: xcode-select --install'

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
        cli::run "Python $PYTHON_VERSION" ida::compile || cli::die 'The build failed.'
    fi

    ida::is_complete "$PREFIX" "$PYTHON_VERSION" || cli::die "$PREFIX has no Python library."
    touch -- "$PREFIX/.dotfiles-ida"

    if [[ -n "$BACKUP" ]]; then
        trap - EXIT
        cli::step "$BACKUP" 'old build'
    fi
}

ida::install() {
    if [[ -z "$PYTHON_VERSION" || ( -z "$PYENV" && "$REBUILD" == true ) ]] ||
        { [[ -z "$PYENV" ]] && ! ida::is_complete "$PREFIX" "$PYTHON_VERSION"; }; then
        ida::install_pyenv
    fi

    if [[ "$REBUILD" == true ]] || ! ida::is_complete "$PREFIX" "$PYTHON_VERSION"; then
        ida::build
    fi

    cli::run "$(ida::app)" \
        "$IDA_SWITCH" --force-path "$(ida::library "$PREFIX" "$PYTHON_VERSION")" ||
        cli::die 'IDA did not accept this Python.'

    cli::finish "IDA now uses Python $PYTHON_VERSION."
}

ida::remove() {
    ida::set_aside "$REQUESTED"
    cli::step "$MOVED_TO" moved
    cli::finish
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
                [[ "$1" =~ ^3\.[0-9]+(\.[0-9]+)?$ ]] || cli::die 'Use a version like 3.12 or 3.12.5.'
                REQUESTED="$1"
            ;;
        esac

        shift
    done
}

ida::check_removal() {
    if [[ "$CAN_REMOVE" == false ]]; then
        printf 'Nothing to remove.\n'

        exit 0
    fi

    if [[ -z "$REQUESTED" ]]; then
        [[ "$MODE" != yes ]] || cli::die '--remove --yes needs a version.'
        MODE=menu
    elif [[ " ${OWN_BUILDS[*]} " != *" $REQUESTED "* ]]; then
        cli::die "This script did not build Python $REQUESTED."
    fi
}

ida::check_install() {
    if [[ -z "$PYENV" && -z "$(ida::find_program brew)" ]] && (( ${#BUILDS[@]} == 0 )); then
        cli::die 'Install Homebrew or pyenv first.'
    fi

    ASK_FOLDER=false

    if [[ "$MODE" == menu ]]; then
        ida::find_app

        if [[ -z "$IDA_SWITCH" ]]; then
            ASK_FOLDER=true
        fi
    fi
}

main() {
    if [[ "${1:-}" == --help || "${1:-}" == -h ]]; then
        ida::usage

        return
    fi

    common::require_mac
    ida::find_pyenv
    ida::scan

    if [[ "${1:-}" == --status ]]; then
        ida::status

        return
    fi

    ida::parse_args "$@"

    if [[ "$OPERATION" == remove ]]; then
        ida::check_removal
    else
        ida::check_install
    fi

    menu::wizard "$MODE" 'Python for IDA Pro' \
        'Build or switch' ida::page 0 \
        Remove ida::remove_page 1

    if [[ "$OPERATION" == remove ]]; then
        cli::start "Remove Python $REQUESTED"
        ida::remove
    else
        cli::start 'Python for IDA Pro'
        ida::install
    fi
}

main "$@"
