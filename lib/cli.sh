#!/usr/bin/env bash

UI_WIDTH=72
UI_EMBEDDED=false

cli::terminal() {
    [[ -t 1 && -n "${TERM:-}" && "$TERM" != dumb ]]
}

cli::color() {
    [[ -z "${NO_COLOR+x}" && -z "${DOTFILES_NO_COLOR:-}" ]] || return 1
    [[ -n "${DOTFILES_COLOR:-}" ]] || cli::terminal
}

cli::utf8() {
    case "${LC_ALL:-${LC_CTYPE:-${LANG:-}}}" in
        *UTF-8*|*utf8*|*utf-8*|*UTF8*) return 0 ;;
        *) return 1 ;;
    esac
}

# Measure the destination even when stdin is a pipe or /dev/null.
cli::measure() {
    local columns="${COLUMNS:-}"

    if [[ -z "$columns" && -t 1 ]]; then
        {
            columns="$(stty size 2>/dev/null || true)"
        } <&1

        columns="${columns##* }"
    fi

    UI_WIDTH=72

    if [[ "$columns" =~ ^[1-9][0-9]?$ ]] && (( columns < UI_WIDTH )); then
        UI_WIDTH=$columns
    fi
}

cli::paint() {
    if cli::color; then
        printf '\033[%sm%s\033[0m' "$1" "$2"
    else
        printf '%s' "$2"
    fi
}

cli::logo() {
    if ! cli::terminal || (( UI_WIDTH < 36 )); then
        return 0
    fi

    cli::paint '1;36' '     _       _    __ _ _
  __| | ___ | |_ / _(_) | ___  ___'
    printf '\n'
    cli::paint '1;34' ' / _` |/ _ \| __| |_| | |/ _ \/ __|
| (_| | (_) | |_|  _| | |  __/\__ \'
    printf '\n'
    cli::paint '1;35' ' \__,_|\___/ \__|_| |_|_|\___||___/'
    printf '\n'
}

cli::section() {
    local line char='-' width=$((UI_WIDTH - ${#1} - 6))

    if cli::terminal; then
        printf '\n'
    fi

    cli::paint '1;35' ' ::'
    cli::paint '1' " $1"

    if cli::terminal && (( width > 2 )); then
        cli::utf8 && char='─'
        printf -v line '%*s' "$width" ''
        cli::paint '90' " ${line// /$char}"
    fi

    printf '\n'
}

cli::start() {
    cli::measure

    if [[ "$UI_EMBEDDED" == false ]]; then
        cli::section "$1"
    fi
}

cli::detail() {
    local line

    while IFS= read -r line; do
        printf '%s\n' "${line:+    }$line"
    done <<< "$*"
}

cli::field() {
    local label

    if cli::terminal && (( 16 + ${#2} > UI_WIDTH )); then
        printf -v label '  %s\n    ' "$1"
    else
        printf -v label '  %-12s  ' "$1"
    fi

    cli::paint '1' "$label"
    cli::paint '36' "$2"
    printf '\n'
}

cli::step() {
    cli::paint '1;36' '  >'
    printf ' %s\n' "$*"
}

cli::status() {
    local prefix="$1" label="$2" result="$3" color="$4" dots
    local width=$((UI_WIDTH - ${#prefix} - ${#label} - ${#result} - 8))

    cli::paint "$color" "$prefix"
    printf ' %s ' "$label"

    if cli::terminal && (( width >= 2 )); then
        printf -v dots '%*s' "$width" ''
        cli::paint '90' "${dots//  /. } "
    fi

    printf '[ '
    cli::paint "$color" "$result"
    printf ' ]\n'
}

cli::success() {
    if (( $# == 1 )); then
        cli::status '  *' "$1" ok '1;32'
    else
        cli::status '  *' "$1" "$2" '36'
    fi
}

cli::option() {
    cli::paint '1;36' "  $1)"
    printf '  %s\n' "$2"
}

cli::prompt() {
    cli::paint '1;35' ' ::' >&2
    printf ' %s ' "$1" >&2
}

cli::warn() {
    cli::paint '1;33' '  ! warning:' >&2
    printf ' %s\n' "$*" >&2
}

cli::error() {
    cli::paint '1;31' '  ! error:' >&2
    printf ' %s\n' "$*" >&2
}

cli::die() {
    cli::error "$*"
    exit 1
}

cli::usage() {
    local synopsis="$1" description="$2" index width=0 flag
    shift 2

    local -a options=("$@" '-h, --help' 'show this help')

    for (( index = 0; index < ${#options[@]}; index += 2 )); do
        if (( ${#options[index]} > width )); then
            width=${#options[index]}
        fi
    done

    cli::paint '1;35' 'Usage:'
    printf ' %s\n\n%s\n\n' "$synopsis" "$description"

    cli::paint '1' 'Options:'
    printf '\n'

    for (( index = 0; index < ${#options[@]}; index += 2 )); do
        printf -v flag '  %-*s' "$width" "${options[index]}"
        cli::paint '36' "$flag"
        printf '  %s\n' "${options[index + 1]}"
    done
}

cli::parse_no_options() {
    local synopsis="$1" description="$2"
    shift 2

    (( $# )) || return 0

    case "$1" in
        -h|--help)
            cli::usage "$synopsis" "$description"
            exit 0
        ;;

        *) cli::die "Unknown option: $1" ;;
    esac
}

cli::summary() {
    cli::paint '1;32' " :: $*"

    if cli::terminal && [[ "$UI_EMBEDDED" == false ]]; then
        cli::paint '90' "  ${SECONDS}s"
    fi

    printf '\n'
}

cli::outcome() {
    cli::paint '1;33' " :: $1."
    printf ' %s\n' "$2"
}
