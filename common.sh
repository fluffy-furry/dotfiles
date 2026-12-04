#!/usr/bin/env bash

common::use_color() {
    [[ -z "${NO_COLOR+x}" && -z "${DOTFILES_NO_COLOR:-}" ]] || return 1

    [[ -n "${DOTFILES_COLOR:-}" || ( -t 1 && -n "${TERM:-}" && "$TERM" != dumb ) ]]
}

common::message() {
    local prefix="$1" style="$2" message="$3"

    if common::use_color; then
        printf '\033[%sm%s\033[0m %s\n' "$style" "$prefix" "$message"
    else
        printf '%s %s\n' "$prefix" "$message"
    fi
}

common::step() {
    common::message '==>' '1;36' "$*"
}

common::detail() {
    local line

    while IFS= read -r line; do
        if [[ -n "$line" ]]; then
            printf '    %s\n' "$line"
        else
            printf '\n'
        fi
    done <<< "$*"
}

common::field() {
    if common::use_color; then
        printf '    \033[1m%-11s\033[0m  %s\n' "$1" "$2"
    else
        printf '    %-11s  %s\n' "$1" "$2"
    fi
}

common::warn() {
    common::message 'warning:' '1;33' "$*" >&2
}

common::error() {
    common::message 'error:' '1;31' "$*" >&2
}

common::die() {
    common::error "$*"
    exit 1
}

common::require_linux() {
    [[ "$(uname -s)" == Linux ]] || common::die 'This script supports Linux only.'
}

common::curl_https() {
    curl --fail --location --silent --show-error --retry 3 \
        --proto '=https' --proto-redir '=https' "$@"
}

common::usage() {
    local synopsis="$1" description="$2" index width=0
    shift 2
    local -a options=("$@" '-h, --help' 'show this help')

    for (( index=0; index<${#options[@]}; index+=2 )); do
        if (( ${#options[index]} > width )); then
            width=${#options[index]}
        fi
    done

    printf 'Usage: %s\n\n%s\n\nOptions:\n' "$synopsis" "$description"
    for (( index=0; index<${#options[@]}; index+=2 )); do
        printf '  %-*s  %s\n' "$width" "${options[index]}" "${options[index+1]}"
    done
}

common::parse_no_options() {
    local synopsis="$1" description="$2"
    shift 2

    (( $# )) || return 0

    case "$1" in
        -h|--help)
            common::usage "$synopsis" "$description"
            exit 0
        ;;

        *) common::die "Unknown option: $1" ;;
    esac
}

common::summary() {
    common::message '    Finished' '1;32' "$*"
}

common::outcome() {
    common::message "    $1" '1' "$2"
}

common::resolve_target_user() {
    local account uid

    if [[ "$EUID" -eq 0 ]]; then
        TARGET_USER="${SUDO_USER:-}"
        [[ -n "$TARGET_USER" ]] || return 1

        account="$(getent passwd "$TARGET_USER")" || return 1
        IFS=: read -r TARGET_USER _ uid _ _ TARGET_HOME _ <<< "$account"
        [[ "$uid" =~ ^[1-9][0-9]*$ && "$TARGET_HOME" == /* ]] || return 1
        AS_ROOT=true
    else
        TARGET_USER="$(id -un)"
        TARGET_HOME="$HOME"
        AS_ROOT=false
    fi
}

common::require_target_user() {
    common::resolve_target_user ||
        common::die 'Refusing to run as root without an invoking user. Run as your user or with sudo from your account.'
}

common::run_as_target() {
    common::exec_as_target bash -lc "$1"
}

common::exec_as_target() {
    if [[ "${AS_ROOT:-false}" == true ]]; then
        sudo -u "$TARGET_USER" env HOME="$TARGET_HOME" "$@"
    else
        HOME="$TARGET_HOME" "$@"
    fi
}

common::run_privileged() {
    if [[ "$EUID" -eq 0 ]]; then
        "$@"
    else
        sudo -- "$@"
    fi
}

common::zsh_config_dir() {
    local directory="${ZDOTDIR:-$TARGET_HOME}"

    if command -v zsh >/dev/null 2>&1; then
        directory="$(common::exec_as_target zsh -c 'builtin print -r -- "${ZDOTDIR:-$HOME}"')" || return

        directory="${directory##*$'\n'}"
    fi

    printf '%s\n' "${directory:-$TARGET_HOME}"
}

common::target_path_exists() {
    common::exec_as_target test -e "$1" || common::exec_as_target test -L "$1"
}

common::config_mode() {
    local path="$1" mode=0644 owner

    if common::exec_as_target test -L "$path"; then
        common::die "Expected a regular config file: $path"
    fi

    if common::exec_as_target test -e "$path"; then
        common::exec_as_target test -f "$path" || common::die "Expected a regular config file: $path"
        read -r owner mode < <(common::exec_as_target stat -c '%U %a' -- "$path") || return 1
        [[ "$owner" == "$TARGET_USER" ]] ||
            common::die "$path is owned by $owner, not $TARGET_USER. Refusing to replace it."
    fi

    printf '%s\n' "$mode"
}

# Replace marked blocks and exact snippets emitted by previous installers.
common::update_shell_config() (
    local file="$1" begin="$2" end="$3" settings="$4" line_pattern="$5"
    shift 5

    local directory="${file%/*}" mode temporary source=/dev/null
    local legacy="$settings" snippet

    for snippet in "$@"; do
        legacy+=$'\034'"$snippet"
    done

    mode="$(common::config_mode "$file")" || return

    if common::exec_as_target test -e "$file"; then
        source="$file"
    fi

    common::exec_as_target mkdir -p -- "$directory"
    temporary="$(common::exec_as_target mktemp "$directory/.${file##*/}.dotfiles.XXXXXXXX")"
    trap 'common::exec_as_target rm -f -- "$temporary" || true' EXIT

    if ! common::exec_as_target env DOTFILES_BEGIN="$begin" DOTFILES_END="$end" \
        DOTFILES_SETTINGS="$settings" DOTFILES_LEGACY="$legacy" DOTFILES_LINE_PATTERN="$line_pattern" \
        awk '
        BEGIN {
            begin = ENVIRON["DOTFILES_BEGIN"]
            end = ENVIRON["DOTFILES_END"]
            settings = ENVIRON["DOTFILES_SETTINGS"]
            line_pattern = ENVIRON["DOTFILES_LINE_PATTERN"]
            variants = split(ENVIRON["DOTFILES_LEGACY"], legacy, "\034")

            for (v = 1; v <= variants; v++) {
                lengths[v] = split(legacy[v], parts, "\n")
                for (n = 1; n <= lengths[v]; n++) old[v,n] = parts[n]
            }
        }

        function emit_block() {
            if (!emitted++) print begin "\n" settings "\n" end
        }

        function legacy_length(i, v, n, longest) {
            for (v = 1; v <= variants; v++) {
                if (lengths[v] <= longest || i + lengths[v] - 1 > NR) continue

                for (n = 1; n <= lengths[v]; n++) {
                    if (lines[i+n-1] != old[v,n]) break
                }

                if (n > lengths[v]) longest = lengths[v]
            }

            return longest + 0
        }

        { lines[NR] = $0 }

        END {
            for (i = 1; i <= NR; i++) {
                if (lines[i] == begin) has_marker = 1
            }

            for (i = 1; i <= NR; i++) {
                if (lines[i] == begin) {
                    while (++i <= NR && lines[i] != end) {
                        if (lines[i] == begin) exit 1
                    }

                    if (i > NR) exit 1
                    emit_block()
                } else if (lines[i] == end) {
                    exit 1
                } else if ((n = legacy_length(i)) > 0) {
                    if (!has_marker) emit_block()
                    i += n - 1
                } else if (line_pattern != "" && lines[i] ~ line_pattern) {
                    if (!has_marker) emit_block()
                } else {
                    print lines[i]
                }
            }

            if (!emitted) {
                if (NR && lines[NR] != "") print ""
                emit_block()
            }
        }
    ' "$source" | common::exec_as_target tee -- "$temporary" >/dev/null; then
        common::die "Could not stage $file. Check for incomplete or nested managed block markers."
    fi

    if ! common::exec_as_target cmp -s -- "$source" "$temporary"; then
        common::exec_as_target chmod "$mode" -- "$temporary"
        common::exec_as_target mv -fT -- "$temporary" "$file"
    fi
)
