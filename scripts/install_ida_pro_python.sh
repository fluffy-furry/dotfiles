#!/usr/bin/env bash

set -euo pipefail

source "$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/../lib/setup.sh"

source "$LIB_DIR/ida_status.sh"

IDA_DEFAULT_PYTHON=3.13.8

ida::usage() {
    cli::usage './scripts/install_ida_pro_python.sh [options] [version]' \
        "Build or reuse Python for IDA Pro (default: $IDA_DEFAULT_PYTHON)." \
        '-v, --verbose' 'show Python build output' \
        '    --ida-dir PATH' 'select an IDA application bundle' \
        '    --status' 'list dedicated IDA builds' \
        '    --remove' 'move one managed build to Trash' \
        '    --switched' 'confirm IDA no longer uses that build' \
        '    --yes' 'apply without confirmation'
    cli::detail 'Other pyenv versions are never removed.'
}

ida::find_app() (
    local requested="$1" app selected=''

    if [[ -n "$requested" ]]; then
        app="$(CDPATH= cd -P -- "$requested" 2>/dev/null && pwd -P)" ||
            cli::die "IDA application bundle not found: $requested"
        [[ -f "$app/Contents/MacOS/idapyswitch" && -x "$app/Contents/MacOS/idapyswitch" ]] ||
            cli::die "No executable idapyswitch in $app. Pass the .app directory to --ida-dir."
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
        0) cli::die 'No usable IDA application found under /Applications. Use --ida-dir.' ;;
        1) printf '%s\n' "$selected" ;;
        *)
            cli::step 'Multiple IDA applications found' >&2
            for app in "${candidates[@]}"; do cli::detail "$app" >&2; done
            cli::die 'Use --ida-dir to select a bundle.'
        ;;
    esac
)

ida::artifact_path() {
    local root="$1" path="$2" directory target hops

    for (( hops=0; hops<40; hops++ )); do
        directory="$(CDPATH= cd -P -- "${path%/*}" 2>/dev/null && pwd -P)" || return 1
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

    root="$(CDPATH= cd -P -- "$prefix" && pwd -P)" || return 1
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

ida::validate_version() {
    [[ -z "$1" || "$1" =~ ^3\.[0-9]+\.[0-9]+$ ]] && return 0
    printf 'Use a full Python 3 version, such as %s.' "$IDA_DEFAULT_PYTHON"
    return 1
}

ida::validate_path() {
    if [[ "$1" == -* ]]; then
        printf 'Use a path, not a flag.'
        return 1
    fi
    if [[ -n "$1" && ! -x "$1/Contents/MacOS/idapyswitch" ]]; then
        printf 'Choose an IDA .app with idapyswitch.'
        return 1
    fi
}

ida::page() {
    case "$1" in
        0)
            menu::input 'Python version' "$IDA_DEFAULT_PYTHON" "$requested" ida::validate_version
            requested="$MENU_VALUE"
        ;;
        1)
            menu::input 'IDA application' 'Auto-detect IDA' "$app_override" ida::validate_path
            app_override="$MENU_VALUE"
        ;;
        2)
            menu::page select 'Build output' "$MENU_INDEX" Normal 'Verbose build log'
            verbose=false
            (( MENU_INDEX == 0 )) || verbose=true
        ;;
        3) ida::review ;;
    esac
}

ida::build() {
    local -a args=(install)
    [[ ! -e "$prefix" && ! -L "$prefix" ]] || cli::die 'The IDA build appeared after review. Rerun setup.'
    [[ "$verbose" == false ]] || args+=(--verbose)
    PYTHON_CONFIGURE_OPTS='--enable-framework --enable-optimizations --with-lto' \
        pyenv "${args[@]}" "$version:$name" ||
        cli::die "Could not build $name. Check pyenv's output and inspect $prefix before retrying."
}

ida::review() {
    local action output=Normal

    version="${requested:-$IDA_DEFAULT_PYTHON}"
    library=''
    app="$(ida::find_app "$app_override")" || return 1
    switch="$app/Contents/MacOS/idapyswitch"
    root="$(ida::root)" || cli::die 'Could not resolve the pyenv root.'
    [[ ! -L "$root/versions" ]] || cli::die 'Refusing to install through a symlinked pyenv versions directory.'
    name="ida-$version"
    prefix="$root/versions/$name"
    [[ ! -e "$root/versions/.$name.dotfiles-build" && ! -L "$root/versions/.$name.dotfiles-build" ]] ||
        cli::die "Another setup or an unfinished build exists for $name. Review $root/versions/.$name.dotfiles-build."

    if [[ -e "$prefix" || -L "$prefix" ]]; then
        [[ -d "$prefix" && ! -L "$prefix" ]] || cli::die "Refusing to use a non-directory or symlink: $prefix"
        library="$(ida::find_library "$prefix" "$version")" || cli::die "The existing build at $prefix is not usable. Review it before retrying."
        build_id="$(stat -f '%d:%i' "$prefix")"
        action='Reuse existing build'
    else
        command -v pyenv >/dev/null 2>&1 || cli::die 'pyenv not found. Install pyenv to build Python.'
        action='Build with pyenv'
    fi

    [[ "$verbose" == false ]] || output=Verbose
    menu::review 'Python for IDA Pro' \
        'IDA bundle' "$app" Python "$version" 'Install path' "$prefix" \
        Action "$action" Output "$output" Register "$switch"
}

main() {
    local requested='' app_override='' verbose=false mode=menu error
    local version app switch root name prefix library build_id match=false i switched=false remove_version=''

    if [[ $# == 1 && "$1" == --status ]]; then
        common::require_mac
        ida::scan
        ida::status
        return
    fi
    (( $# == 0 )) || mode=review
    while (( $# )); do
        case "$1" in
            -h|--help) ida::usage; return 0 ;;
            -v|--verbose) verbose=true ;;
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

    error="$(ida::validate_version "$requested")" || cli::die "$error"
    common::require_mac
    if [[ "$OPERATION" == remove ]]; then
        [[ -z "$app_override" && "$verbose" == false ]] || cli::die 'Do not combine --remove with build options.'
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
        'Build or register' ida::page 3 \
        'Remove a build' ida::remove_page 1
    if [[ "$OPERATION" == remove ]]; then
        ida::remove
        return
    fi

    [[ "$(ida::root)" == "$root" && ! -L "$root/versions" ]] || cli::die 'The pyenv root changed after review.'
    mkdir -p "$root/versions"
    trap common::unlock EXIT
    common::lock "$root/versions/.$name.dotfiles-build"

    local reviewed="$library"
    if [[ -z "$reviewed" ]]; then
        cli::step "Building Python $version as $name"
        ida::build
    fi

    [[ -d "$prefix" && ! -L "$prefix" ]] || cli::die "No IDA-specific build at $prefix. Check pyenv version-alias support."
    library="$(ida::find_library "$prefix" "$version")" || cli::die "No usable Python library at $prefix. IDA registration was not changed."
    if [[ -z "$reviewed" ]]; then
        build_id="$(stat -f '%d:%i' "$prefix")"
        [[ -O "$prefix" && ! -e "$prefix/.dotfiles-ida" && ! -L "$prefix/.dotfiles-ida" ]] || cli::die 'Unexpected build record.'
        (umask 077; set -C; printf '%s %s\n' "$version" "$build_id" > "$prefix/.dotfiles-ida")
    elif [[ "$reviewed" != "$library" || "$(stat -f '%d:%i' "$prefix")" != "$build_id" ]]; then
        cli::die 'The IDA build changed after review.'
    fi

    cli::step 'Registering Python with IDA'
    cli::detail "$library"
    if ! "$switch" --force-path "$library"; then
        cli::warn 'Check the tool output and verify that the Python and IDA architectures match.'
        cli::die 'Registration failed. The IDA-specific Python is still available.'
    fi
    cli::summary "IDA Pro registered with Python $version"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
