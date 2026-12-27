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

if cli::utf8; then
    UI_OK='√'
    UI_PART='≈'
    UI_FULL='■'
    UI_EMPTY='□'
    UI_SHADE='░▒▓'
    UI_SHADE_END='▓▒░'
else
    UI_OK='*'
    UI_PART='~'
    UI_FULL='#'
    UI_EMPTY='-'
    UI_SHADE='==['
    UI_SHADE_END=']=='
fi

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

# Use only the 16 palette colors, so output follows the terminal theme.
cli::paint() {
    local style="$1" text="$2"

    if cli::color; then
        printf '\033[%sm%s\033[0m' "$style" "$text"
    else
        printf '%s' "$text"
    fi
}

# Shorten paths in the home folder. Root's home stays spelled out, since "~" would look like yours.
cli::tidy() {
    local text="$*"
    # shellcheck disable=SC2088
    local tilde='~/'

    if (( EUID != 0 )) && [[ "${HOME:-}" == /?* ]]; then
        text="${text//"$HOME/"/"$tilde"}"
    fi

    printf '%s' "$text"
}

cli::start() {
    printf '\n '
    cli::paint 90 "$UI_SHADE"
    cli::paint '1;36' " $1 "
    cli::paint 90 "$UI_SHADE_END"
    printf '\n\n'
}

cli::detail() {
    printf '    %s\n' "$(cli::tidy "$*")"
}

cli::success() {
    cli::paint '1;32' "  $UI_OK"
    printf ' %s\n' "$(cli::tidy "$*")"
}

cli::warn() {
    cli::paint '1;33' '  ! ' >&2
    printf '%s\n' "$*" >&2
}

cli::error() {
    cli::paint '1;31' '  ! error: ' >&2
    printf '%s\n' "$*" >&2
}

cli::die() {
    screen::close
    cli::error "$*"

    exit 1
}

# Spin until stdin closes. That happens when the command exits, including after Ctrl+C.
cli::spin() {
    local label="$1" frames='|/-\' frame=0 started=$SECONDS
    local elapsed line rc

    while true; do
        rc=0
        IFS= read -r -t 0.1 line || rc=$?

        # A status above 128 is a timeout. Anything else is the end of the input.
        (( rc > 128 )) || break

        printf '\r\033[K  '
        cli::paint '1;36' "${frames:frame:1}"
        printf ' %s' "$label"

        elapsed=$((SECONDS - started))

        if (( elapsed >= 3 )); then
            cli::paint 90 "  ${elapsed}s"
        fi

        frame=$(( (frame + 1) % 4 ))
    done

    printf '\r\033[K'
}

# Run a noisy command behind one line. Show its output only if it fails.
cli::run() {
    local label file log rc=0

    label="$(cli::tidy "$1")"
    shift

    # Delete the log while it is still open, so Ctrl+C leaves nothing behind.
    file="$(mktemp)" || return 1
    exec {log}<> "$file"
    rm -f -- "$file"

    if cli::terminal; then
        { "$@" >&"$log" 2>&1 < /dev/null; } | cli::spin "$label" || rc=$?
    else
        "$@" >&"$log" 2>&1 < /dev/null || rc=$?
    fi

    if (( rc == 0 )); then
        cli::success "$label"
    else
        cli::error "$label failed"
        tail -n 20 -- "/dev/fd/$log" >&2
    fi

    exec {log}>&-

    return "$rc"
}

cli::usage() {
    local synopsis="$1" description="$2" index width=0
    shift 2

    local -a options=("$@" '-h, --help' 'show this help')

    for (( index = 0; index < ${#options[@]}; index += 2 )); do
        if (( ${#options[index]} > width )); then
            width=${#options[index]}
        fi
    done

    printf 'Usage: %s\n\n%s\n\n' "$synopsis" "$description"

    for (( index = 0; index < ${#options[@]}; index += 2 )); do
        printf '  %-*s  %s\n' "$width" "${options[index]}" "${options[index + 1]}"
    done
}
