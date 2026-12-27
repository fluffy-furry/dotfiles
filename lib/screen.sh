#!/usr/bin/env bash

# The full-screen page that every menu is drawn on:
#
#   header
#   list        only on the main menu
#   box         a title, some lines and an end
#   prompt      the keys that work here

SCREEN_OPEN=false
SCREEN_COLOR=false
SCREEN_RESIZED=false
SCREEN_OWNS_TRAPS=false
SCREEN_TTY=''
SCREEN_HEADER=''
SCREEN_NODE=''

# Pages start where one of this height would be centered, so the top stays put between them.
SCREEN_HEIGHT=15

screen::load_header() {
    SCREEN_NODE="$(scutil --get LocalHostName 2>/dev/null || true)"
    SCREEN_NODE="${SCREEN_NODE:-mac}"
    SCREEN_NODE="${SCREEN_NODE:0:20}"

    SCREEN_HEADER="node $SCREEN_NODE // uid $EUID // macOS $(sw_vers -productVersion 2>/dev/null || true)"
}

# Menus use the alternate screen, which keeps them out of the scrollback.
screen::open() {
    SCREEN_TTY="$(stty -g)" || cli::die 'Cannot read terminal settings.'
    SCREEN_OPEN=true
    SCREEN_COLOR=false

    if [[ -z "${NO_COLOR+x}" ]] && cli::terminal >&2; then
        SCREEN_COLOR=true
    fi

    if [[ -z "$SCREEN_HEADER" ]]; then
        screen::load_header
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

    # "min 0 time 1" makes a read return after a tenth of a second without a key.
    stty -icanon -echo -icrnl min 0 time 1 susp undef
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

# Start a new page. Callers add lines with screen::add_list and screen::add, then call screen::draw.
screen::begin() {
    local size

    size="$(stty size <&2 2>/dev/null || true)"
    SCREEN_ROWS="${size%% *}"
    SCREEN_COLUMNS="${size##* }"

    [[ "$SCREEN_ROWS" =~ ^[1-9][0-9]*$ ]] || SCREEN_ROWS=24
    [[ "$SCREEN_COLUMNS" =~ ^[1-9][0-9]*$ ]] || SCREEN_COLUMNS=80

    # Leave one spare column, so a full line never wraps.
    SCREEN_WIDTH=$((SCREEN_COLUMNS - 1))

    if (( SCREEN_WIDTH > UI_WIDTH )); then
        SCREEN_WIDTH=$UI_WIDTH
    fi

    SCREEN_LIST=()
    SCREEN_BODY=()
    SCREEN_FOCUS=0
    SCREEN_SCROLL=''
}

# Set SCREEN_LINE from pairs of style and text, cut to the page width.
screen::line() {
    local length=0 style text

    SCREEN_LINE=''

    while (( $# >= 2 && length < SCREEN_WIDTH )); do
        style="$1"
        text="${2:0:SCREEN_WIDTH - length}"
        shift 2

        length=$((length + ${#text}))

        if [[ "$SCREEN_COLOR" == true && -n "$style" ]]; then
            SCREEN_LINE+=$'\033['"${style}m$text"$'\033[0m'
        else
            SCREEN_LINE+="$text"
        fi
    done
}

screen::add_list() {
    screen::line "$@"
    SCREEN_LIST+=("$SCREEN_LINE")
}

screen::add() {
    screen::line 90 "$UI_SIDE " "$@"
    SCREEN_BODY+=("$SCREEN_LINE")
}

screen::put() {
    SCREEN_BUFFER+="$SCREEN_MARGIN$1"$'\033[K\n'
    SCREEN_ROW=$((SCREEN_ROW + 1))
}

# Work out what fits. A short window loses the header first, then a gap, then the main menu's box.
screen::fit() {
    local list=${#SCREEN_LIST[@]} body=${#SCREEN_BODY[@]}
    local rows=$((SCREEN_ROWS - 3))

    show_header=false
    show_gap=false
    show_box=true
    view=$body

    if (( list > 0 )); then
        rows=$((rows - list - 1))
    fi

    if (( rows >= body + 1 )); then
        show_gap=true
        rows=$((rows - 1))
    fi

    if (( rows >= body + 2 )); then
        show_header=true
    fi

    if (( view > rows )); then
        view=$rows
    fi

    if (( view < 1 && list > 0 && SCREEN_ROWS > list )); then
        show_box=false
        view=0
    fi
}

# Pick the first visible line of the box, from the focused line or from a scroll position.
screen::scroll() {
    local body=${#SCREEN_BODY[@]} last

    last=$((body - view))
    first=0

    if [[ -n "$SCREEN_SCROLL" ]]; then
        if (( SCREEN_SCROLL > last )); then
            SCREEN_SCROLL=$last
        fi

        first=$SCREEN_SCROLL
    elif (( SCREEN_FOCUS >= view )); then
        first=$((SCREEN_FOCUS - view + 1))
    fi
}

screen::put_box() {
    local title="$1" index first
    shift

    title="${title:0:SCREEN_WIDTH - 8}"
    cli::repeat "$UI_LINE" "$((SCREEN_WIDTH - ${#title} - 7))"
    screen::line 90 "$UI_TOP" 1 " $title " 90 "$UI_TOP_END$REPEATED"
    screen::put "$SCREEN_LINE"

    screen::scroll

    for (( index = first; index < first + view; index++ )); do
        screen::put "${SCREEN_BODY[index]}"
    done

    if (( $# )); then
        screen::line 90 "$UI_BOTTOM " "$@"
    else
        cli::repeat "$UI_LINE" "$((SCREEN_WIDTH - 3))"
        screen::line 90 "$UI_CORNER$REPEATED"
    fi

    screen::put "$SCREEN_LINE"
}

# Repaint the whole screen from the top left corner, leaving the background to the terminal theme.
# After the title and the keys come the style and text pairs for the end of the box.
screen::draw() {
    local title="$1" keys="$2"
    local show_header show_gap show_box view index top prompt
    shift 2

    screen::fit

    if (( SCREEN_WIDTH < 24 || (view < 1 && ${#SCREEN_LIST[@]} == 0) || SCREEN_ROWS <= ${#SCREEN_LIST[@]} )); then
        SCREEN_PROMPT_ROW=0
        printf '\033[H\033[JMake the window bigger.' >&2

        return
    fi

    if [[ -n "$SCREEN_SCROLL" ]] && (( view < ${#SCREEN_BODY[@]} )); then
        keys="up/down=scroll  $keys"
    fi

    cli::repeat ' ' "$(( (SCREEN_COLUMNS - SCREEN_WIDTH) / 2 ))"
    SCREEN_MARGIN="$REPEATED"
    SCREEN_BUFFER=$'\033[H'
    SCREEN_ROW=1

    top=$(( (SCREEN_ROWS - SCREEN_HEIGHT) / 2 ))

    # A taller page moves up instead of running off the bottom.
    if (( top > SCREEN_ROWS - ${#SCREEN_LIST[@]} - view - 7 )); then
        top=$((SCREEN_ROWS - ${#SCREEN_LIST[@]} - view - 7))
    fi

    for (( index = 0; index < top; index++ )); do
        screen::put ''
    done

    if [[ "$show_header" == true ]]; then
        screen::line '1;32' 'fluffyOS 2.0' 90 " // $SCREEN_HEADER"
        screen::put "$SCREEN_LINE"
        screen::put ''
    fi

    if (( ${#SCREEN_LIST[@]} )); then
        SCREEN_LIST_ROW=$SCREEN_ROW

        for index in "${!SCREEN_LIST[@]}"; do
            screen::put "${SCREEN_LIST[index]}"
        done

        if [[ "$show_box" == true ]]; then
            screen::put ''
        fi
    fi

    if [[ "$show_box" == true ]]; then
        screen::put_box "$title" "$@"
    fi

    if [[ "$show_gap" == true ]]; then
        screen::put ''
    fi

    # The prompt may run past the box, up to the edge of the window.
    local SCREEN_WIDTH=$((SCREEN_COLUMNS - ${#SCREEN_MARGIN} - 1))

    prompt="root@$SCREEN_NODE"

    # The keys matter more than the prompt in a narrow window.
    if (( ${#prompt} + ${#keys} + 7 > SCREEN_WIDTH )); then
        prompt=''
        keys="${keys:0:SCREEN_WIDTH - 4}"
    fi

    screen::line 32 "$prompt" 90 "${prompt:+:~}" '1;32' '# ' 90 "$keys "
    SCREEN_PROMPT_ROW=$SCREEN_ROW
    SCREEN_CURSOR_COLUMN=$((${#SCREEN_MARGIN} + ${#prompt} + ${#keys} + 4))

    if [[ -n "$prompt" ]]; then
        SCREEN_CURSOR_COLUMN=$((SCREEN_CURSOR_COLUMN + 2))
    fi

    SCREEN_BUFFER+="$SCREEN_MARGIN$SCREEN_LINE"$'\033[K\033[J'
    printf '%s' "$SCREEN_BUFFER" >&2

    screen::draw_cursor "$UI_CURSOR"
}

# Replace a few characters without repainting anything else.
screen::draw_at() {
    local row="$1" column="$2"
    shift 2

    screen::line "$@"
    printf '\033[%s;%sH%s' "$row" "$column" "$SCREEN_LINE" >&2
}

screen::draw_cursor() {
    if (( SCREEN_PROMPT_ROW > 0 )); then
        screen::draw_at "$SCREEN_PROMPT_ROW" "$SCREEN_CURSOR_COLUMN" '1;32' "$1"
    fi
}
