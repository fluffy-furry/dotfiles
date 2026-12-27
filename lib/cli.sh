#!/usr/bin/env bash

# Everything here has to run on Bash 3.2, the version that comes with macOS.

UI_WIDTH=68
UI_EMBEDDED=false
UI_BOX_OPEN=false

cli::terminal() {
    [[ -t 1 && -n "${TERM:-}" && "$TERM" != dumb ]]
}

# Decide once, because output captured with $(...) never looks like a terminal.
UI_COLOR=false

if [[ -z "${NO_COLOR+x}" ]] && cli::terminal; then
    UI_COLOR=true
fi

cli::utf8() {
    case "${LC_ALL:-${LC_CTYPE:-${LANG:-}}}" in
        *UTF-8*|*utf8*|*utf-8*|*UTF8*) return 0 ;;
        *) return 1 ;;
    esac
}

if cli::utf8; then
    UI_TOP='┌──┤'
    UI_TOP_END='├'
    UI_BOTTOM='└──┤'
    UI_CORNER='└──'
    UI_LINE='─'
    UI_SIDE='│'
    UI_BLOCK='▌'
    UI_BLOCK_EMPTY='▌'
    UI_CURSOR='█'
else
    UI_TOP='+--['
    UI_TOP_END=']'
    UI_BOTTOM='+--['
    UI_CORNER='+--'
    UI_LINE='-'
    UI_SIDE='|'
    UI_BLOCK='#'
    UI_BLOCK_EMPTY='.'
    UI_CURSOR='_'
fi

# Color is what tells the two halves of the bar apart.
if [[ "$UI_COLOR" == false ]]; then
    UI_BLOCK_EMPTY='.'
fi

# Use only the 16 palette colors, so output follows the terminal theme.
cli::paint() {
    local style="$1" text="$2"

    if [[ "$UI_COLOR" == true ]]; then
        printf '\033[%sm%s\033[0m' "$style" "$text"
    else
        printf '%s' "$text"
    fi
}

# Shorten a path in the home folder.
cli::tidy() {
    local text="$1"

    if [[ "${HOME:-}" == /?* && "$text" == "$HOME"/* ]]; then
        text="~${text#"$HOME"}"
    fi

    printf '%s' "$text"
}

cli::repeat() {
    local character="$1" count="$2"

    printf -v REPEATED '%*s' "$count" ''
    REPEATED="${REPEATED// /$character}"
}

# Set HEX to that many random bytes.
cli::random_hex() {
    local count="$1" byte index

    HEX=''

    for (( index = 0; index < count; index++ )); do
        printf -v byte '%02x ' "$((RANDOM % 256))"
        HEX+="$byte"
    done

    HEX="${HEX% }"
}

# Set HEX to the next of the words that spell something, three draws each.
UI_WORDS=(
    '13 37 c0 de' 'de ad be ef' '0b ad c0 de' 'ca fe ba be'
    '8b ad f0 0d' 'fe ed fa ce' 'de ad c0 de' 'd0 0d fe ed'
)
UI_WORD_DRAWS=0

cli::next_word() {
    HEX="${UI_WORDS[UI_WORD_DRAWS / 3 % ${#UI_WORDS[@]}]}"
    UI_WORD_DRAWS=$((UI_WORD_DRAWS + 1))
}

# Scripts print their progress inside a box: start, steps, finish.
cli::start() {
    local title="$1"

    cli::repeat "$UI_LINE" "$((UI_WIDTH - ${#title} - 7))"
    UI_BOX_OPEN=true

    printf '\n  '
    cli::paint 90 "$UI_TOP"
    cli::paint 1 " $title "
    cli::paint 90 "$UI_TOP_END$REPEATED"
    printf '\n'
}

cli::step() {
    local label state="$2" style="${3:-1;32}" room padding

    label="$(cli::tidy "$1")"
    room=$((UI_WIDTH - ${#state} - 4))

    # Keep the end of a long path, since that part names the file.
    if (( ${#label} > room )); then
        label="...${label:${#label} - room + 3}"
    fi

    printf -v padding '%*s' "$((room - ${#label} + 2))" ''

    printf '  '
    cli::paint 90 "$UI_SIDE"
    printf ' %s%s' "$label" "$padding"
    cli::paint "$style" "$state"
    printf '\n'
}

cli::finish() {
    UI_BOX_OPEN=false

    printf '  '
    cli::paint 90 "$UI_BOTTOM"
    cli::paint '1;32' ' done'
    printf '%s\n' "${1:+  $1}"
}

cli::error() {
    local message="$1"

    if [[ "$UI_BOX_OPEN" == true ]]; then
        UI_BOX_OPEN=false
        printf '  %s ' "$UI_BOTTOM" >&2
    else
        printf '  ' >&2
    fi

    if [[ -t 2 && "$UI_COLOR" == true ]]; then
        printf '\033[1;31merror\033[0m  %s\n' "$message" >&2
    else
        printf 'error  %s\n' "$message" >&2
    fi
}

cli::die() {
    screen::close
    cli::error "$*"

    exit 1
}

cli::stop_drawing() {
    { kill "$UI_DRAWING" && wait "$UI_DRAWING"; } 2>/dev/null || true
    printf '\r\033[K'
}

# The log of the command cli::run is running, or empty.
UI_LOG=''

cli::interrupted() {
    cli::stop_drawing
    cli::error 'Stopped.'

    if [[ -n "$UI_LOG" ]]; then
        rm -f -- "${UI_LOG:?}"
    fi

    exit 130
}

# Call a function ten times a second while a command runs.
# The command stays in the foreground, because Ctrl+C does not reach background jobs.
cli::draw_during() {
    local draw="$1" rc=0
    shift

    (
        while kill -0 $$ 2>/dev/null; do
            "$draw"
            sleep 0.1
        done
    ) &

    UI_DRAWING=$!

    trap cli::interrupted INT
    "$@" || rc=$?
    trap - INT

    cli::stop_drawing

    return "$rc"
}

cli::draw_running() {
    local elapsed=$((SECONDS - started)) state

    cli::next_word
    state="$HEX"

    if (( elapsed >= 3 )); then
        state="${elapsed}s  $HEX"
    fi

    state="$(cli::step "$label" "$state" 32)"
    printf '\r\033[K%s' "$state"
}

# The subshell keeps the log away from the Ctrl+C trap, which has to print to the terminal.
cli::run_logged() {
    ("$@") > "$UI_LOG" 2>&1 < /dev/null
}

# Run a noisy command behind one line. Show its output only if it fails.
cli::run() {
    local label="$1" rc=0 started=$SECONDS line
    shift

    UI_LOG="$(mktemp)" || return 1

    if cli::terminal; then
        cli::draw_during cli::draw_running cli::run_logged "$@" || rc=$?
    else
        cli::run_logged "$@" || rc=$?
    fi

    if (( rc == 0 )); then
        cli::step "$label" ok
    else
        cli::step "$label" failed '1;31'

        tail -n 20 "$UI_LOG" | while IFS= read -r line; do
            printf '  %s   %s\n' "$UI_SIDE" "$line"
        done
    fi

    rm -f -- "${UI_LOG:?}"
    UI_LOG=''

    return "$rc"
}

# Print one line of --status. The menu shows the same lines.
cli::detail() {
    printf '  %-8s %s\n' "$1" "$(cli::tidy "$2")"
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
