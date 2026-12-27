#!/usr/bin/env bash

# Pages and key handling. Results come back in MENU_ACTION, MENU_INDEX,
# MENU_CHECKED and MENU_VALUE.

source "${BASH_SOURCE[0]%/*}/screen.sh"

MENU_INDEX=0
MENU_ACTION=''
MENU_BACK_LABEL=back
MENU_NOTE=''
MENU_SWITCH=''
MENU_AUTO=false
MENU_TICKER=''
MENU_TICKER_OFFSET=0

menu::require_terminal() {
    [[ -t 0 && -t 2 ]] || cli::die "The menu needs a terminal. $1"
}

menu::drain() {
    local character

    while IFS= read -rsn1 -d '' -t 0.05 character; do
        :
    done
}

menu::read_escape() {
    local character sequence='' index

    MENU_KEY=back
    IFS= read -rsn1 -d '' -t 0.05 character || return 0

    MENU_KEY=ignore
    [[ "$character" == '[' || "$character" == O ]] || return 0

    for (( index = 0; index < 12; index++ )); do
        IFS= read -rsn1 -d '' -t 0.05 character || return 0
        sequence+="$character"

        [[ "$character" == [0-9\;] ]] || break
    done

    case "$sequence" in
        A) MENU_KEY=up ;;
        B) MENU_KEY=down ;;
        C) MENU_KEY=right ;;
        D) MENU_KEY=left ;;
        H|1~|7~) MENU_KEY=home ;;
        F|4~|8~) MENU_KEY=end ;;
        3~) MENU_KEY=delete ;;
    esac
}

# Set MENU_KEY to a key name, or to "tick" when nothing was pressed.
menu::read_key() {
    local character='' rc=0

    IFS= read -rsn1 -d '' -t 0.12 character || rc=$?

    if (( rc > 128 )); then
        MENU_KEY=tick

        return
    fi

    if (( rc > 0 )); then
        MENU_KEY=eof

        return
    fi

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

menu::ticker_row() {
    local text="$MENU_TICKER" length=${#MENU_TICKER} width=$((SCREEN_INNER - 4))

    # Repeat the text so that any offset still fills the line.
    while (( ${#text} < width + length )); do
        text+="$MENU_TICKER"
    done

    screen::row '' '  ' '1;35' "${text:MENU_TICKER_OFFSET:width}"
    MENU_TICKER_OFFSET=$(( (MENU_TICKER_OFFSET + 1) % length ))
}

# Wait for a key or a resize. Only the main menu moves in between.
menu::wait() {
    local mode="$1"

    while true; do
        menu::read_key

        if [[ "$SCREEN_RESIZED" == true ]]; then
            SCREEN_RESIZED=false
            MENU_KEY=resize

            return
        fi

        [[ "$MENU_KEY" == tick ]] || return 0

        if [[ "$mode" == home ]]; then
            menu::ticker_row
            screen::draw_footer
        fi
    done
}

menu::add_item() {
    local mode="$1" index="$2" text="$3" width="$4"
    local padding mark='' mark_style='' state='-' state_style=90 detail_style=90
    local -a detail=()

    case "$mode" in
        select)
            detail=(90 "  ${MENU_DETAILS[index]:-}")
        ;;

        multi)
            mark='[ ] '
            mark_style=90

            if [[ "${MENU_CHECKED[index]:-0}" == 1 ]]; then
                mark="[$UI_OK] "
                mark_style='1;32'
            fi

            detail=(90 "  ${MENU_DETAILS[index]:-}")
        ;;

        home)
            case "${MENU_STATES[index]:-off}" in
                on)
                    state="$UI_OK"
                    state_style='1;32'
                ;;

                part)
                    state="$UI_PART"
                    state_style='1;33'
                ;;
            esac

            if (( index == MENU_INDEX )); then
                detail_style=''
            fi

            detail=("$state_style" "  $state " "$detail_style" "${MENU_DETAILS[index]:-}")
        ;;
    esac

    text="${text:0:width}"
    printf -v padding '%*s' "$((width - ${#text}))" ''
    text=" $text$padding "

    if (( index == MENU_INDEX )); then
        SCREEN_FOCUS=${#SCREEN_BODY[@]}

        screen::add \
            '1;33' "  $POINTER_LEFT" \
            "$mark_style" "$mark" \
            '1;7;36' "$text" \
            '1;33' "$POINTER_RIGHT" \
            "${detail[@]}"
    else
        screen::add '' '   ' "$mark_style" "$mark" '' "$text " "${detail[@]}"
    fi
}

menu::draw_page() {
    local mode="$1" title="$2" warning="$3"
    shift 3

    local -a items=("$@")
    local count=$# width=26 limit index hints

    screen::begin

    for index in "${!items[@]}"; do
        if (( ${#items[index]} > width )); then
            width=${#items[index]}
        fi
    done

    # Leave room for the pointers and the spaces around the text.
    limit=$((SCREEN_INNER - 7))

    if (( width > limit )); then
        width=$((limit > 1 ? limit : 1))
    fi

    for index in "${!items[@]}"; do
        menu::add_item "$mode" "$index" "${items[index]}" "$width"
    done

    case "$mode" in
        home)
            hints='Enter open   Q quit'
            menu::ticker_row
        ;;

        multi)
            hints="Space check   A all${MENU_SWITCH:+   S $MENU_SWITCH}   Enter next   Esc $MENU_BACK_LABEL"
            screen::row '1;33' "  ${warning:-$(menu::count_checked "$count") checked}" 90 "  $(cli::tidy "$MENU_NOTE")"
        ;;

        *)
            hints="Enter next   Esc $MENU_BACK_LABEL"
            screen::row 90 "  $(cli::tidy "$MENU_NOTE")"
        ;;
    esac

    screen::draw "$title" "$SCREEN_ROW" "$hints"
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
# MENU_NOTE adds a footer. MENU_SWITCH names an extra action on the S key.
menu::page() {
    local mode="$1" title="$2" index="$3" warning=''
    shift 3

    local count=$#

    (( count > 0 )) || cli::die 'Nothing to show.'
    MENU_INDEX=$((index < count ? index : 0))

    while true; do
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

            s|S)
                if [[ -n "$MENU_SWITCH" ]]; then
                    MENU_ACTION=switch

                    return
                fi
            ;;

            enter)
                if [[ "$mode" == multi && "$(menu::count_checked "$count")" == 0 ]]; then
                    warning='Nothing checked'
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

    screen::begin
    room=$((SCREEN_INNER > 10 ? SCREEN_INNER - 8 : 1))

    if (( cursor > room )); then
        offset=$((cursor - room))
    fi

    screen::add \
        '1;33' "  $POINTER_LEFT " \
        1 "${before:offset}" \
        7 "${under_cursor:- }" \
        1 "${after:1}"
    screen::add
    screen::add 90 "    $placeholder"

    screen::row '1;33' "  $warning"
    screen::draw "$title" "$SCREEN_ROW" "Enter next   Esc back   Ctrl+U clear"
}

# Keep typed values literal, including spaces and shell punctuation.
menu::ask_folder() {
    local title="$1" placeholder="$2" warning='' before after
    MENU_VALUE="$3"

    local cursor=${#MENU_VALUE}

    while true; do
        menu::draw_input "$title" "$placeholder" "$warning" "$cursor"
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
                # The field does not expand a leading tilde the way a shell would.
                if [[ ! -d "${MENU_VALUE/#\~\//$HOME/}" ]]; then
                    warning='No such folder'
                    continue
                fi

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

            [[:print:]])
                MENU_VALUE="$before$MENU_KEY$after"
                cursor=$((cursor + 1))
            ;;
        esac
    done
}

# Add a labeled value, wrapped under itself when it is too long.
menu::add_field() {
    local label value="$2" width

    printf -v label '  %-10s ' "$1"
    value="$(cli::tidy "${value//[[:cntrl:]]/?}")"
    width=$((SCREEN_INNER - ${#label} - 2))

    if (( width < 1 )); then
        width=1
    fi

    while true; do
        screen::add 36 "$label" '' "${value:0:width}"
        value="${value:width}"
        [[ -n "$value" ]] || break

        printf -v label '%*s' "${#label}" ''
    done
}

menu::draw_confirm() {
    local title="$1" accept="$2" accept_style="$3" accepted="$4" scroll="$5"
    shift 5

    screen::begin
    SCREEN_SCROLL=$scroll

    while (( $# )); do
        menu::add_field "$1" "$2"
        shift 2
    done

    if [[ "$accepted" == true ]]; then
        screen::row \
            '1;33' "  $POINTER_LEFT" "$accept_style" " $accept " '1;33' "$POINTER_RIGHT" \
            '' '    Cancel'
    else
        screen::row \
            '' "    $accept    " \
            '1;33' "$POINTER_LEFT" '1;7;36' ' Cancel ' '1;33' "$POINTER_RIGHT"
    fi

    screen::draw "$title" "$SCREEN_ROW" "Left/Right pick   Enter confirm   Esc $MENU_BACK_LABEL"
}

# List what will change, then ask. Removals and MENU_CAREFUL pages start on Cancel.
menu::confirm() {
    local title="$1" accept="${MENU_ACCEPT:-Install}" accept_style='1;7;32'
    local accepted=true scroll=0
    shift

    if [[ "$MENU_AUTO" == true ]]; then
        MENU_ACTION=apply

        return
    fi

    if [[ "$OPERATION" == remove ]]; then
        accept=Remove
        accept_style='1;7;31'
        accepted=false
    fi

    if [[ "${MENU_CAREFUL:-false}" == true ]]; then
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

    menu::finish
}

# Return only after approval. The launcher reads the other outcomes as exit codes.
menu::finish() {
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
