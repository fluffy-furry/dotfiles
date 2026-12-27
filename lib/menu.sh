#!/usr/bin/env bash

# Pages and key handling. Results come back in MENU_ACTION, MENU_INDEX,
# MENU_CHECKED and MENU_VALUE.

source "${BASH_SOURCE[0]%/*}/screen.sh"

MENU_INDEX=0
MENU_ACTION=''
MENU_BACK_LABEL=back
MENU_NOTE=''
MENU_AUTO=false
MENU_STATES=()
MENU_ADDRESSES=()
MENU_BYTES=()
MENU_PENDING=''
MENU_DECODE=0

menu::require_terminal() {
    [[ -t 0 && -t 2 ]] || cli::die "The menu needs a terminal. $1"
}

# Add the bytes that arrive within a tenth of a second to MENU_PENDING.
# Bash 3.2 has no short timeouts of its own, so the terminal settings provide them.
menu::read_pending() {
    local bytes

    # The "x" protects a trailing newline.
    bytes="$(dd bs=64 count=1 2>/dev/null; printf x)"
    MENU_PENDING+="${bytes%x}"
}

menu::drain() {
    MENU_PENDING=''
    menu::read_pending

    while [[ -n "$MENU_PENDING" ]]; do
        MENU_PENDING=''
        menu::read_pending
    done
}

menu::read_escape() {
    local pattern='^(\[|O)([0-9;]*)([^0-9;])'

    # The rest of a key can arrive late over a slow connection.
    if [[ -z "$MENU_PENDING" ]]; then
        menu::read_pending
    fi

    if [[ ! "$MENU_PENDING" =~ $pattern ]]; then
        MENU_KEY=back

        return
    fi

    MENU_PENDING="${MENU_PENDING:${#BASH_REMATCH[0]}}"

    case "${BASH_REMATCH[2]}${BASH_REMATCH[3]}" in
        A) MENU_KEY=up ;;
        B) MENU_KEY=down ;;
        C) MENU_KEY=right ;;
        D) MENU_KEY=left ;;
        H|1~|7~) MENU_KEY=home ;;
        F|4~|8~) MENU_KEY=end ;;
        3~) MENU_KEY=delete ;;
        *) MENU_KEY=ignore ;;
    esac
}

# Set MENU_KEY to a key name, or to "tick" when nothing was pressed.
menu::read_key() {
    local character

    if [[ -z "$MENU_PENDING" ]]; then
        menu::read_pending
    fi

    if [[ -z "$MENU_PENDING" ]]; then
        MENU_KEY=tick

        # A closed terminal also reads as nothing.
        if [[ ! -t 0 ]]; then
            MENU_KEY=eof
        fi

        return
    fi

    character="${MENU_PENDING:0:1}"
    MENU_PENDING="${MENU_PENDING:1}"

    case "$character" in
        $'\r'|$'\n') MENU_KEY=enter ;;
        $'\t') MENU_KEY=tab ;;
        $'\004') MENU_KEY=quit ;;
        $'\025') MENU_KEY=clear ;;
        $'\177'|$'\b') MENU_KEY=backspace ;;
        $'\033') menu::read_escape ;;
        *) MENU_KEY="$character" ;;
    esac
}

# Scramble the selected row's bytes for a moment, then settle on the real ones.
menu::draw_decode() {
    local row=$((SCREEN_LIST_ROW + MENU_INDEX)) column=$((${#SCREEN_MARGIN} + 52))

    (( MENU_DECODE > 0 && SCREEN_PROMPT_ROW > 0 && SCREEN_WIDTH == UI_WIDTH )) || return 0

    MENU_DECODE=$((MENU_DECODE - 1))
    HEX="${MENU_BYTES[MENU_INDEX]}"

    if (( MENU_DECODE > 0 )); then
        cli::random_hex 6
    fi

    screen::draw_at "$row" "$column" 32 "$HEX"
}

# Wait for a key or a resize. Blink the cursor in between.
menu::wait() {
    local mode="$1" ticks=0

    while true; do
        menu::read_key

        if [[ "$SCREEN_RESIZED" == true ]]; then
            SCREEN_RESIZED=false
            MENU_KEY=resize

            return
        fi

        [[ "$MENU_KEY" == tick ]] || return 0

        if [[ "$mode" == home ]]; then
            menu::draw_decode
        fi

        ticks=$((ticks + 1))

        case "$((ticks % 10))" in
            0) screen::draw_cursor "$UI_CURSOR" ;;
            5) screen::draw_cursor ' ' ;;
        esac
    done
}

menu::state_tag() {
    STATE_TAG=''
    STATE_STYLE=''

    case "$1" in
        on)
            STATE_TAG='[ OWNED  ]'
            STATE_STYLE='1;32'
        ;;

        part)
            STATE_TAG='[PARTIAL ]'
            STATE_STYLE='1;33'
        ;;

        off)
            STATE_TAG='[ LOCKED ]'
            STATE_STYLE=90
        ;;
    esac
}

# Rows of the main menu sit above the box. Other rows go inside it.
menu::add_item() {
    local mode="$1" index="$2" text="$3" width="$4"
    local name_style='' bytes_style=90 pointer=' '
    local STATE_TAG STATE_STYLE

    menu::state_tag "${MENU_STATES[index]:-}"
    text="${text:0:width}"
    cli::repeat ' ' "$((width - ${#text}))"
    text=" $text$REPEATED "

    if (( index == MENU_INDEX )); then
        name_style='1;7;32'
        bytes_style=32
        pointer='>'
        SCREEN_FOCUS=$index
    fi

    case "$mode" in
        home)
            screen::add_list \
                '1;32' "$pointer " 90 "${MENU_ADDRESSES[index]} " "$name_style" "$text" \
                "$STATE_STYLE" "  $STATE_TAG" "$bytes_style" "  ${MENU_BYTES[index]}"
        ;;

        multi)
            if [[ "${MENU_CHECKED[index]:-0}" == 1 ]]; then
                screen::add '1;32' "$pointer [x] " "$name_style" "$text" "$STATE_STYLE" "  $STATE_TAG"
            else
                screen::add '1;32' "$pointer " 90 '[ ] ' "$name_style" "$text" "$STATE_STYLE" "  $STATE_TAG"
            fi
        ;;

        select)
            screen::add \
                '1;32' "$pointer " "$name_style" "$text" \
                "$STATE_STYLE" "  $STATE_TAG" "$bytes_style" "${MENU_BYTES[index]:-}"
        ;;
    esac
}

# Show the --status lines of the selected tool.
menu::add_panel() {
    local key value

    while read -r key value; do
        printf -v key '%-10s' "$key"
        screen::add 90 "$key" '' "$value"
    done <<< "${MENU_PANELS[MENU_INDEX]}"
}

menu::draw_page() {
    local mode="$1" title="$2" warning="$3"
    shift 3

    local -a items=("$@")
    local count=$# width=26 limit index style=''

    screen::begin

    for index in "${!items[@]}"; do
        if (( ${#items[index]} > width )); then
            width=${#items[index]}
        fi
    done

    # Leave room for the pointer, the checkbox, the state and the spaces between them.
    limit=$((SCREEN_WIDTH - 22))

    if (( width > limit )); then
        width=$((limit > 1 ? limit : 1))
    fi

    for index in "${!items[@]}"; do
        menu::add_item "$mode" "$index" "${items[index]}" "$width"
    done

    case "$mode" in
        home)
            SCREEN_FOCUS=0
            menu::add_panel
            screen::draw "${items[MENU_INDEX]}" 'enter=breach  q=quit'
        ;;

        multi)
            if [[ -n "$warning" ]]; then
                style='1;33'
            else
                warning="$(menu::count_checked "$count") checked"
            fi

            screen::draw "$title" "space=check  a=all  enter=next  esc=$MENU_BACK_LABEL" "$style" "$warning"
        ;;

        select)
            if [[ -n "$MENU_NOTE" ]]; then
                screen::draw "$title" "enter=next  esc=$MENU_BACK_LABEL" 90 "$MENU_NOTE"
            else
                screen::draw "$title" "enter=next  esc=$MENU_BACK_LABEL"
            fi
        ;;
    esac
}

menu::count_checked() {
    local count="$1" index checked=0

    for (( index = 0; index < count; index++ )); do
        checked=$((checked + ${MENU_CHECKED[index]:-0}))
    done

    printf '%s' "$checked"
}

menu::check_all() {
    local count="$1" index value=1

    if [[ "$(menu::count_checked "$count")" == "$count" ]]; then
        value=0
    fi

    for (( index = 0; index < count; index++ )); do
        MENU_CHECKED[index]=$value
    done
}

# Modes: "home", "select" to pick one, and "multi" to check several.
# MENU_STATES and MENU_BYTES add columns. MENU_NOTE goes at the end of the box.
menu::page() {
    local mode="$1" title="$2" index="$3" warning='' previous=-1
    shift 3

    local count=$#

    (( count > 0 )) || cli::die 'Nothing to show.'
    MENU_INDEX=$((index < count ? index : 0))

    while true; do
        if (( MENU_INDEX != previous )); then
            MENU_DECODE=7
            previous=$MENU_INDEX
        fi

        menu::draw_page "$mode" "$title" "$warning" "$@"
        menu::wait "$mode"
        warning=''

        case "$MENU_KEY" in
            up) MENU_INDEX=$(( (MENU_INDEX + count - 1) % count )) ;;
            down|tab) MENU_INDEX=$(( (MENU_INDEX + 1) % count )) ;;
            home) MENU_INDEX=0 ;;
            end) MENU_INDEX=$((count - 1)) ;;

            [1-9])
                if (( MENU_KEY <= count )); then
                    MENU_INDEX=$((MENU_KEY - 1))
                fi
            ;;

            ' ')
                if [[ "$mode" == multi ]]; then
                    MENU_CHECKED[MENU_INDEX]=$((1 - ${MENU_CHECKED[MENU_INDEX]:-0}))
                fi
            ;;

            a|A)
                if [[ "$mode" == multi ]]; then
                    menu::check_all "$count"
                fi
            ;;

            enter)
                if [[ "$mode" == multi && "$(menu::count_checked "$count")" == 0 ]]; then
                    warning='nothing checked'
                    continue
                fi

                MENU_ACTION=next

                return
            ;;

            back)
                MENU_ACTION=back

                return
            ;;

            q|Q|quit|eof)
                MENU_ACTION=quit

                return
            ;;
        esac
    done
}

menu::draw_input() {
    local title="$1" placeholder="$2" warning="$3" cursor="$4"
    local before="${MENU_VALUE:0:cursor}" after="${MENU_VALUE:cursor}"
    local under_cursor="${MENU_VALUE:cursor:1}" room offset=0
    local keys='enter=next  esc=back  ctrl+u=clear'

    screen::begin
    room=$((SCREEN_WIDTH > 10 ? SCREEN_WIDTH - 8 : 1))

    if (( cursor > room )); then
        offset=$((cursor - room))
    fi

    screen::add '1;32' '> ' 1 "${before:offset}" 7 "${under_cursor:- }" 1 "${after:1}"
    screen::add
    screen::add 90 "  $placeholder"

    if [[ -n "$warning" ]]; then
        screen::draw "$title" "$keys" '1;33' "$warning"
    else
        screen::draw "$title" "$keys"
    fi
}

# Terminal pastes a dragged folder with backslashes and a space after it. Undo both.
menu::clean_path() {
    local path="$1"

    if [[ ! -d "$path" ]]; then
        path="$(printf '%s' "$path" | sed -E 's/ +$//; s/\\(.)/\1/g')"
    fi

    # The field does not expand a leading tilde the way a shell would.
    if [[ "$path" == '~/'* ]]; then
        path="$HOME/${path#*/}"
    fi

    printf '%s' "$path"
}

menu::ask_folder() {
    local title="$1" placeholder="$2" warning='' before after folder
    MENU_VALUE="$3"

    local cursor=${#MENU_VALUE}

    while true; do
        # Draw once after a paste instead of once per character.
        if [[ -z "$MENU_PENDING" ]]; then
            menu::draw_input "$title" "$placeholder" "$warning" "$cursor"
        fi

        menu::wait input

        warning=''
        before="${MENU_VALUE:0:cursor}"
        after="${MENU_VALUE:cursor}"

        case "$MENU_KEY" in
            home) cursor=0 ;;
            end) cursor=${#MENU_VALUE} ;;
            delete) MENU_VALUE="$before${after:1}" ;;

            left)
                if (( cursor > 0 )); then
                    cursor=$((cursor - 1))
                fi
            ;;

            right)
                if (( cursor < ${#MENU_VALUE} )); then
                    cursor=$((cursor + 1))
                fi
            ;;

            clear)
                MENU_VALUE=''
                cursor=0
            ;;

            backspace)
                if (( cursor > 0 )); then
                    cursor=$((cursor - 1))
                    MENU_VALUE="${before:0:cursor}$after"
                fi
            ;;

            enter)
                folder="$(menu::clean_path "$MENU_VALUE")"

                if [[ ! -d "$folder" ]]; then
                    warning='no such folder'
                    continue
                fi

                MENU_VALUE="$folder"
                MENU_ACTION=next

                return
            ;;

            back)
                MENU_ACTION=back

                return
            ;;

            quit|eof)
                MENU_ACTION=quit

                return
            ;;

            # Everything longer than one character is the name of another key.
            ?)
                MENU_VALUE="$before$MENU_KEY$after"
                cursor=$((cursor + 1))
            ;;
        esac
    done
}

# Add a labeled value, wrapped under itself when it is too long.
menu::add_field() {
    local label value="$2" width

    printf -v label '%-10s' "$1"
    value="$(cli::tidy "$value")"
    width=$((SCREEN_WIDTH - ${#label} - 2))

    if (( width < 1 )); then
        width=1
    fi

    while true; do
        screen::add 90 "$label" '' "${value:0:width}"
        value="${value:width}"
        [[ -n "$value" ]] || break

        printf -v label '%*s' "${#label}" ''
    done
}

menu::draw_confirm() {
    local title="$1" accept="$2" accept_style="$3" accepted="$4" scroll="$5"
    local keys="left/right=move  enter=pick  esc=$MENU_BACK_LABEL"
    shift 5

    screen::begin
    SCREEN_SCROLL=$scroll

    while (( $# )); do
        menu::add_field "$1" "$2"
        shift 2
    done

    if [[ "$accepted" == true ]]; then
        screen::draw "$title" "$keys" "$accept_style" " $accept " '' '   CANCEL '
    else
        screen::draw "$title" "$keys" '' " $accept   " '1;7;32' ' CANCEL '
    fi
}

# List what will change, then ask. Removals start on Cancel.
menu::confirm() {
    local title="$1" accept="${MENU_ACCEPT:-INSTALL}" accept_style='1;7;32'
    local accepted=true scroll=0
    shift

    if [[ "$MENU_AUTO" == true ]]; then
        MENU_ACTION=apply

        return
    fi

    if [[ "$OPERATION" == remove ]]; then
        accept=REMOVE
        accept_style='1;7;31'
        accepted=false
    fi

    # Keys typed ahead on an earlier page must not approve this one.
    menu::drain

    while true; do
        menu::draw_confirm "$title" "$accept" "$accept_style" "$accepted" "$scroll" "$@"
        scroll=${SCREEN_SCROLL:-0}
        menu::wait confirm

        case "$MENU_KEY" in
            left) accepted=true ;;
            right) accepted=false ;;
            down) scroll=$((scroll + 1)) ;;

            up)
                if (( scroll > 0 )); then
                    scroll=$((scroll - 1))
                fi
            ;;

            tab)
                if [[ "$accepted" == true ]]; then
                    accepted=false
                else
                    accepted=true
                fi
            ;;

            enter)
                if [[ "$accepted" == true ]]; then
                    MENU_ACTION=apply
                else
                    MENU_ACTION=cancel
                fi

                return
            ;;

            back)
                MENU_ACTION=back

                return
            ;;

            q|Q|quit|eof)
                MENU_ACTION=quit

                return
            ;;
        esac
    done
}

# Walk through the numbered pages of one operation. Esc goes back a page.
menu::walk() {
    local render="$1" step=0
    local -a MENU_CHECKED=() MENU_FOCUS=()

    while true; do
        MENU_INDEX="${MENU_FOCUS[step]:-0}"
        "$render" "$step"
        MENU_FOCUS[step]=$MENU_INDEX

        case "$MENU_ACTION" in
            next) step=$((step + 1)) ;;

            back)
                (( step > 0 )) || return 0
                step=$((step - 1))
            ;;

            *) return 0 ;;
        esac
    done
}

# Modes: "menu" shows every page, "review" only the last one, and "yes" none.
menu::wizard() {
    local mode="$1" title="$2"
    local install_label="$3" install_page="$4" install_review="$5"
    local remove_label="$6" remove_page="$7" remove_review="$8"
    local page review choice=0 ask_operation=false
    local MENU_BACK_LABEL=back MENU_AUTO=false

    if [[ "$mode" == yes ]]; then
        MENU_AUTO=true
    else
        menu::require_terminal 'Use --yes to run without it.'
        screen::open
    fi

    if [[ "$mode" == menu && "$OPERATION" == install && "$CAN_REMOVE" == true ]]; then
        ask_operation=true
    fi

    while true; do
        if [[ "$ask_operation" == true ]]; then
            menu::page select "$title" "$choice" "$install_label" "$remove_label"
            [[ "$MENU_ACTION" == next ]] || break

            choice=$MENU_INDEX
            OPERATION=install

            if (( choice == 1 )); then
                OPERATION=remove
            fi
        fi

        page="$install_page"
        review="$install_review"

        if [[ "$OPERATION" == remove ]]; then
            page="$remove_page"
            review="$remove_review"
        fi

        if [[ "$mode" != menu ]]; then
            MENU_BACK_LABEL=cancel
            "$page" "$review"
            break
        fi

        menu::walk "$page"
        [[ "$ask_operation" == true && "$MENU_ACTION" == back ]] || break
    done

    menu::leave
}

# Return only after approval. The launcher reads the other outcomes as exit codes.
menu::leave() {
    if [[ "$MENU_ACTION" == apply ]]; then
        screen::close

        return
    fi

    if [[ "$UI_EMBEDDED" == false ]]; then
        screen::close

        exit 0
    fi

    screen::close keep

    if [[ "$MENU_ACTION" == quit ]]; then
        exit 22
    fi

    exit 21
}
