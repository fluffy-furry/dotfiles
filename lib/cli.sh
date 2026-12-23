#!/usr/bin/env bash

UI_WIDTH=72
UI_EMBEDDED=false
UI_FIELD=0
UI_BASE=''
UI_TEXT=''
UI_COLORS=('1;36' '1;32' '1;35' '1;34' '1;33' '1;31' '1;36')
UI_GRADIENT=('1;36' '1;36' '1;34' '1;34' '1;35')

case "${COLORTERM:-}:${TERM:-}" in
    truecolor:*|24bit:*|*:*direct*)
        UI_BASE='48;2;36;39;58'
        UI_TEXT='38;2;202;211;245'
        UI_GRADIENT=('38;2;98;234;255' '38;2;88;197;255' '38;2;114;153;255' '38;2;174;138;255' '38;2;237;135;237')
        UI_COLORS=('38;2;98;234;255' '38;2;166;227;161' '38;2;245;194;231' '38;2;180;190;254'
                   '38;2;249;226;175' '38;2;250;179;135' '38;2;148;226;213')
    ;;
    *:*256color*)
        UI_BASE='48;5;235'
        UI_TEXT='38;5;189'
        UI_GRADIENT=('38;5;87' '38;5;81' '38;5;75' '38;5;105' '38;5;213')
        UI_COLORS=('38;5;87' '38;5;156' '38;5;218' '38;5;147' '38;5;229' '38;5;215' '38;5;122')
    ;;
esac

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

# Use Macchiato only for interactive rows, never for redirected or standalone output.
cli::panel_colors() {
    UI_PANEL_COLOR=false
    UI_PANEL_START=''
    UI_PANEL_RESET=$'\033[0m'

    if cli::color; then
        UI_PANEL_COLOR=true
        if [[ -n "$UI_BASE" ]] && cli::terminal; then
            UI_PANEL_START=$'\033['"${UI_BASE};${UI_TEXT}m"
            UI_PANEL_RESET=$'\033[22;'"${UI_TEXT}m"
        fi
    fi
}

# Build a complete row, including its reset, before writing any terminal escapes.
cli::panel_row() {
    local width="$1" style text
    shift

    UI_ROW="$UI_PANEL_START"
    UI_ROW_LENGTH=0
    while (( $# >= 2 && UI_ROW_LENGTH < width )); do
        style="$1"
        text="${2:0:width-UI_ROW_LENGTH}"
        shift 2

        if [[ "$UI_PANEL_COLOR" == true && -n "$style" ]]; then
            UI_ROW+=$'\033['"${style}m$text$UI_PANEL_RESET"
        else
            UI_ROW+="$text"
        fi
        UI_ROW_LENGTH=$((UI_ROW_LENGTH + ${#text}))
    done

    if [[ -n "$UI_PANEL_START" ]]; then
        # GNU Screen normally erases with the default background, not the active one.
        if [[ "$TERM" == screen* ]]; then
            printf -v UI_ROW '%s%*s' "$UI_ROW" "$((width - UI_ROW_LENGTH))" ''
            UI_ROW_LENGTH=$width
        else
            UI_ROW+=$'\033[K'
        fi
        UI_ROW+=$'\033[0m'
    fi
    UI_ROW+=$'\n'
}

cli::logo() {
    local i color label value block='##'
    local -a row
    local -a lines=(
        '     _       _    __ _ _'
        '  __| | ___ | |_ / _(_) | ___  ___'
        ' / _` |/ _ \| __| |_| | |/ _ \/ __|'
        '| (_| | (_) | |_|  _| | |  __/\__ \'
        ' \__,_|\___/ \__|_| |_|_|\___||___/'
    )

    if ! cli::terminal || (( UI_WIDTH < 36 )); then
        return 0
    fi

    cli::panel_colors
    cli::utf8 && block='██'
    for i in "${!lines[@]}"; do
        row=("${UI_GRADIENT[i]}" "${lines[i]}")

        if (( UI_WIDTH >= 68 && $# >= 2 )); then
            printf -v label '%*s%-10s' "$((40 - ${#lines[i]}))" '' "$1:"
            value="${2//[[:cntrl:]]/}"
            row+=("${UI_COLORS[i]}" "$label" '' "$value")
            shift 2
        elif (( UI_WIDTH >= 68 && i == 4 )) && [[ "$UI_PANEL_COLOR" == true ]]; then
            printf -v label '%*s' "$((40 - ${#lines[i]}))" ''
            row+=('' "$label")
            for color in '1;31' "${UI_COLORS[5]}" "${UI_COLORS[4]}" "${UI_COLORS[1]}" "${UI_COLORS[6]}" \
                         "${UI_GRADIENT[@]}" "${UI_COLORS[2]}"; do
                row+=("$color" "$block")
            done
        fi

        cli::panel_row "$((UI_WIDTH - 1))" "${row[@]}"
        printf '%s' "$UI_ROW"
    done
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

    cli::paint "${UI_COLORS[UI_FIELD % ${#UI_COLORS[@]}]}" "$label"
    UI_FIELD=$((UI_FIELD + 1))
    printf '%s\n' "$2"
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
