#!/usr/bin/env bash

# The full-screen box that every menu page is drawn in.

SCREEN_OPEN=false
SCREEN_COLOR=false
SCREEN_RESIZED=false
SCREEN_OWNS_TRAPS=false
SCREEN_TTY=''

# Pages are padded to this many lines, so the box keeps its size between them.
SCREEN_MIN_BODY=9

SCREEN_LOGO=(
    '█████▄ ▄████▄ ██████ ██████ ██ ██     ██████ ▄█████'
    '██  ██ ██  ██   ██   ██▄▄▄  ██ ██     ██▄▄▄  ██▄▄▄ '
    '██  ██ ██  ██   ██   ██▀▀▀  ██ ██     ██▀▀▀   ▀▀▀██'
    '█████▀ ▀████▀   ██   ██     ██ ██████ ██████ █████▀'
)
SCREEN_LOGO_COLORS=('1;36' '1;36' '1;34' '1;34')

if cli::utf8; then
    BOX_LINE='═'
    BOX_SIDE='║'
    BOX_TOP_LEFT='╔'
    BOX_TOP_RIGHT='╗'
    BOX_BOTTOM_LEFT='╚'
    BOX_BOTTOM_RIGHT='╝'
    BOX_TITLE_LEFT='╠'
    BOX_TITLE_RIGHT='╣'
    BOX_RULE='─'
    BOX_RULE_LEFT='╟'
    BOX_RULE_RIGHT='╢'
    POINTER_LEFT='►'
    POINTER_RIGHT='◄'
else
    BOX_LINE='='
    BOX_SIDE='|'
    BOX_TOP_LEFT='+'
    BOX_TOP_RIGHT='+'
    BOX_BOTTOM_LEFT='+'
    BOX_BOTTOM_RIGHT='+'
    BOX_TITLE_LEFT='+'
    BOX_TITLE_RIGHT='+'
    BOX_RULE='-'
    BOX_RULE_LEFT='+'
    BOX_RULE_RIGHT='+'
    POINTER_LEFT='>'
    POINTER_RIGHT='<'
fi

# Menus use the alternate screen, which keeps them out of the scrollback.
screen::open() {
    SCREEN_TTY="$(stty -g)" || cli::die 'Cannot read terminal settings.'
    SCREEN_OPEN=true
    SCREEN_COLOR=false

    if cli::color >&2; then
        SCREEN_COLOR=true
    fi

    # A script that already has an exit trap closes the screen from there.
    SCREEN_OWNS_TRAPS=false

    if [[ -z "$(trap -p EXIT)" ]]; then
        SCREEN_OWNS_TRAPS=true

        trap screen::close EXIT
        trap 'exit 129' HUP
        trap 'exit 130' INT
        trap 'exit 143' TERM
    fi

    trap 'SCREEN_RESIZED=true' WINCH

    stty -icanon -echo min 1 time 0 susp undef
    printf '\033[?1049h\033[?25l' >&2
}

# "keep" leaves the picture up for the next process, which avoids a flash of the shell.
screen::close() {
    local mode="${1:-}"

    [[ "$SCREEN_OPEN" == true ]] || return 0
    SCREEN_OPEN=false

    if [[ -n "$SCREEN_TTY" ]]; then
        stty "$SCREEN_TTY" || true
    fi

    if [[ "$mode" != keep ]]; then
        printf '\033[?25h\033[?1049l' >&2

        # Start script output on a clean screen when it came from the launcher.
        if [[ "$UI_EMBEDDED" == true ]]; then
            printf '\033[H\033[2J' >&2
        fi
    fi

    trap - WINCH

    if [[ "$SCREEN_OWNS_TRAPS" == true ]]; then
        trap - EXIT HUP INT TERM
    fi
}

# Start a new page. Callers add lines with screen::add, then call screen::draw.
screen::begin() {
    local size

    size="$(stty size <&2 2>/dev/null || true)"
    SCREEN_ROWS="${size%% *}"
    SCREEN_COLUMNS="${size##* }"

    [[ "$SCREEN_ROWS" =~ ^[1-9][0-9]*$ ]] || SCREEN_ROWS=24
    [[ "$SCREEN_COLUMNS" =~ ^[1-9][0-9]*$ ]] || SCREEN_COLUMNS=80

    # Leave room for both sides and one spare column.
    SCREEN_INNER=$((SCREEN_COLUMNS - 3))

    if (( SCREEN_INNER > 63 )); then
        SCREEN_INNER=63
    elif (( SCREEN_INNER < 1 )); then
        SCREEN_INNER=1
    fi

    SCREEN_BODY=()
    SCREEN_FOCUS=0
    SCREEN_SCROLL=''
}

# Build one row from pairs of style and text, cut or padded to the inner width.
screen::row() {
    local length=0 style text padding

    SCREEN_ROW=''

    while (( $# >= 2 && length < SCREEN_INNER )); do
        style="$1"
        text="${2:0:SCREEN_INNER - length}"
        shift 2

        length=$((length + ${#text}))

        if [[ "$SCREEN_COLOR" == true && -n "$style" ]]; then
            SCREEN_ROW+=$'\033['"${style}m$text"$'\033[0m'
        else
            SCREEN_ROW+="$text"
        fi
    done

    printf -v padding '%*s' "$((SCREEN_INNER - length))" ''
    SCREEN_ROW+="$padding"
}

screen::add() {
    screen::row "$@"
    SCREEN_BODY+=("$SCREEN_ROW")
}

screen::repeat() {
    local character="$1" count="$2"

    printf -v SCREEN_REPEATED '%*s' "$count" ''
    SCREEN_REPEATED="${SCREEN_REPEATED// /$character}"
}

screen::put() {
    SCREEN_BUFFER+="$SCREEN_MARGIN$1"$'\033[K\n'
}

screen::put_inside() {
    screen::put "$frame$BOX_SIDE$reset$1$frame$BOX_SIDE$reset"
}

# Drop the logo first, then the blank line above the hints, when the window is short.
screen::fit() {
    local body="$1"

    show_logo=false
    show_gap=false
    header=1
    chrome=5

    if (( SCREEN_ROWS >= body + 6 )); then
        show_gap=true
        chrome=6
    fi

    if cli::utf8 && (( SCREEN_INNER >= 61 && SCREEN_ROWS >= body + 11 )); then
        show_logo=true
        header=6
        chrome=11
    fi

    view=$((body > SCREEN_MIN_BODY ? body : SCREEN_MIN_BODY))

    if (( view > SCREEN_ROWS - chrome )); then
        view=$((SCREEN_ROWS - chrome))
    fi
}

# Repaint the whole screen from the top left corner, leaving the background to the terminal theme.
screen::draw() {
    local title="$1" footer="$2" hints="$3"
    local body=${#SCREEN_BODY[@]}
    local show_logo show_gap header chrome view
    local frame='' accent='' dim='' reset=''
    local line rule title_rule blank row index
    local first top padding left_width right_width

    screen::fit "$body"

    if (( view < 1 || SCREEN_INNER < 24 )); then
        SCREEN_FOOTER_ROW=0
        printf '\033[H\033[JMake the window bigger.' >&2

        return
    fi

    if [[ "$SCREEN_COLOR" == true ]]; then
        frame=$'\033[34m'
        accent=$'\033[1;33m'
        dim=$'\033[90m'
        reset=$'\033[0m'
    fi

    # Scroll to the focused line, or to where a review page asked to be.
    first=0

    if [[ -n "$SCREEN_SCROLL" ]]; then
        if (( body > view )); then
            hints="Up/Down scroll   $hints"
        fi

        if (( SCREEN_SCROLL > body - view )); then
            SCREEN_SCROLL=$((body > view ? body - view : 0))
        fi

        first=$SCREEN_SCROLL
    elif (( SCREEN_FOCUS >= view )); then
        first=$((SCREEN_FOCUS - view + 1))
    fi

    screen::repeat ' ' "$(( (SCREEN_COLUMNS - SCREEN_INNER - 2) / 2 ))"
    SCREEN_MARGIN="$SCREEN_REPEATED"

    screen::repeat ' ' "$SCREEN_INNER"
    blank="$SCREEN_REPEATED"

    screen::repeat "$BOX_LINE" "$SCREEN_INNER"
    line="$SCREEN_REPEATED"

    screen::repeat "$BOX_RULE" "$SCREEN_INNER"
    rule="$SCREEN_REPEATED"

    title="${title:0:SCREEN_INNER - 4}"
    left_width=$(( (SCREEN_INNER - ${#title} - 4) / 2 ))
    right_width=$((SCREEN_INNER - ${#title} - 4 - left_width))
    title_rule="${line:0:left_width}${accent}[$reset $title ${accent}]$reset$frame${line:0:right_width}"

    # Center the box vertically.
    top=$(( (SCREEN_ROWS - view - chrome) / 2 ))
    SCREEN_BUFFER=$'\033[H'

    for (( index = 0; index < top; index++ )); do
        screen::put ''
    done

    if [[ "$show_logo" == true ]]; then
        screen::put "$frame$BOX_TOP_LEFT$line$BOX_TOP_RIGHT$reset"

        for index in "${!SCREEN_LOGO[@]}"; do
            screen::row \
                90 "  $UI_SHADE " \
                "${SCREEN_LOGO_COLORS[index]}" "${SCREEN_LOGO[index]}" \
                90 " $UI_SHADE_END"
            screen::put_inside "$SCREEN_ROW"
        done

        screen::put "$frame$BOX_TITLE_LEFT$title_rule$BOX_TITLE_RIGHT$reset"
    else
        screen::put "$frame$BOX_TOP_LEFT$title_rule$BOX_TOP_RIGHT$reset"
    fi

    padding=$((view > body ? (view - body) / 2 : 0))

    for (( index = 0; index < view; index++ )); do
        row=$((first + index - padding))

        if (( row >= 0 && row < body )); then
            screen::put_inside "${SCREEN_BODY[row]}"
        else
            screen::put_inside "$blank"
        fi
    done

    screen::put "$frame$BOX_RULE_LEFT$rule$BOX_RULE_RIGHT$reset"
    screen::put_inside "$footer"
    screen::put "$frame$BOX_BOTTOM_LEFT$line$BOX_BOTTOM_RIGHT$reset"

    if [[ "$show_gap" == true ]]; then
        screen::put ''
    fi

    SCREEN_BUFFER+="$SCREEN_MARGIN  $dim${hints:0:SCREEN_INNER}$reset"$'\033[K\033[J'
    printf '%s' "$SCREEN_BUFFER" >&2

    SCREEN_FOOTER_ROW=$((top + header + view + 2))
}

# Replace the footer line without repainting anything else.
screen::draw_footer() {
    (( SCREEN_FOOTER_ROW > 0 )) || return 0

    printf '\033[%s;%sH%s' "$SCREEN_FOOTER_ROW" "$((${#SCREEN_MARGIN} + 2))" "$SCREEN_ROW" >&2
}
