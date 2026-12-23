#!/usr/bin/env bash

MENU_INDEX=0
MENU_ACTION=''
MENU_PENDING=''
MENU_BACK_LABEL=Back
MENU_LINES=()

menu::require_terminal() {
    [[ -t 0 && -t 2 && ( -t 1 || "${2:-}" == review ) ]] || cli::die "The menu needs a terminal. $1"
}

# Keep echo off between keystrokes. Restore the original mode even if a reader is interrupted.
menu::start_input() {
    MENU_TTY="$(stty -g)" || cli::die 'Cannot read terminal settings.'
    trap 'stty "$MENU_TTY" || true' EXIT
    trap 'exit 129' HUP
    trap 'exit 130' INT
    trap 'exit 131' QUIT
    trap 'exit 143' TERM
    # A Ctrl+C arriving while the next reader starts must not be lost between processes.
    stty -icanon -echo min 1 time 0 intr undef susp undef
}

menu::stop_input() {
    if [[ "$MENU_ACTION" == apply ]]; then
        # Restore interrupts before checking for a Ctrl+C queued with the final Enter.
        stty "$MENU_TTY" -icanon -echo min 1 time 0 susp undef
        while menu::character -t 0.01; do :; done
    fi
    stty "$MENU_TTY"
    trap - EXIT HUP INT QUIT TERM
}

menu::character() {
    IFS= read -rsn1 -d '' "$@" MENU_CHAR || return 1
    [[ "$MENU_CHAR" != $'\003' ]] || exit 130
}

menu::key() {
    local key sequence='' i

    if [[ -n "$MENU_PENDING" ]]; then
        key="$MENU_PENDING"
        MENU_PENDING=''
    elif menu::character; then
        key="$MENU_CHAR"
    else
        MENU_KEY=eof
        return
    fi

    case "$key" in
        $'\r'|$'\n') MENU_KEY=enter ;;
        $'\004'|$'\032') MENU_KEY=quit ;;
        $'\177'|$'\b') MENU_KEY=backspace ;;
        $'\025') MENU_KEY=clear ;;
        $'\033')
            MENU_KEY=back
            menu::character -t 0.08 || return 0
            if [[ "$MENU_CHAR" != '[' && "$MENU_CHAR" != O ]]; then
                MENU_PENDING="$MENU_CHAR"
                return 0
            fi

            MENU_KEY=ignore
            for (( i=0; i<12; i++ )); do
                menu::character -t 0.08 || return 0
                sequence+="$MENU_CHAR"
                [[ "$MENU_CHAR" == [0-9\;] ]] || break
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
        ;;
        *) MENU_KEY="$key" ;;
    esac
}

menu::begin() {
    local size length count=0 rows columns

    size="$(stty size <&2 2>/dev/null || true)"
    MENU_SIZE="$size"
    rows="${size%% *}"
    columns="${size##* }"
    [[ "$rows" =~ ^[1-9][0-9]*$ ]] || rows="${LINES:-24}"
    [[ "$columns" =~ ^[1-9][0-9]*$ ]] || columns="${COLUMNS:-80}"
    [[ "$rows" =~ ^[1-9][0-9]*$ ]] || rows=24
    [[ "$columns" =~ ^[1-9][0-9]*$ ]] || columns=80

    MENU_HEIGHT=$((rows > 1 ? rows - 1 : 1))
    MENU_WIDTH=$((columns > 72 ? 71 : columns - 1))
    (( MENU_WIDTH > 0 )) || MENU_WIDTH=1
    MENU_BUFFER=''
    cli::panel_colors >&2

    # Recount wrapped lines at the current width in case the window was resized.
    if (( ${#MENU_LINES[@]} )) && cli::terminal >&2; then
        for length in "${MENU_LINES[@]}"; do
            count=$((count + (length > 0 ? (length - 1) / columns + 1 : 1)))
        done
        (( count <= MENU_HEIGHT )) || count=$MENU_HEIGHT
        printf -v MENU_BUFFER '\r\033[%dA\033[J' "$count"
    fi
    MENU_LINES=()
}

menu::row() {
    cli::panel_row "$MENU_WIDTH" "$@"
    MENU_BUFFER+="$UI_ROW"
    MENU_LINES+=("$UI_ROW_LENGTH")
}

menu::show() {
    printf '%s' "$MENU_BUFFER" >&2
}

menu::close() {
    menu::begin
    menu::show
}

menu::heading() {
    local title="$1" color="${2:-1;33}" rule='' char='-'
    local width=$((MENU_WIDTH - ${#title} - 5))

    if (( width > 2 )) && cli::terminal >&2; then
        cli::utf8 && char='─'
        printf -v rule '%*s' "$width" ''
        rule=" ${rule// /$char}"
    fi
    menu::row '1;35' ' :: ' "$color" "$title" '90' "$rule"
}

menu::item() {
    local mode="$1" i="$2" title="$3" width="$4" last="$5" extra="$6"
    local pointer='  ' prefix="$((i + 1)))  " detail='' result='' gap padding
    local color="${UI_COLORS[i % ${#UI_COLORS[@]}]}" prefix_color status_color

    (( i != MENU_INDEX )) || pointer='> '
    prefix_color="$color"

    case "$mode" in
        home)
            if (( i == last )); then
                color='1;31'
                prefix_color="$color"
                prefix='q)  '
            else
                detail="${MENU_DETAILS[i]:-}"
                result="${MENU_RESULTS[i]:-}"
            fi
        ;;
        confirm)
            if [[ "$OPERATION" == remove && "$i" == 1 ]]; then
                color='1;31'
                prefix_color="$color"
            fi
        ;;
        multi)
            if [[ "${MENU_CHECKED[i]:-0}" == 1 ]]; then
                prefix='[x]  '
                prefix_color='1;32'
            else
                prefix='[ ]  '
                prefix_color='90'
            fi
            detail="${MENU_DETAILS[i]:-}"
        ;;
    esac

    local room=$((MENU_WIDTH - 2 - ${#prefix}))
    if [[ "$mode" == multi ]] && (( width - 4 > room )); then
        title="${title% Nerd Font}"
    fi

    if [[ "$mode" == home ]] && (( room > 3 && ${#title} > room )); then
        title="${title:0:room-3}..."
    fi

    if [[ -n "$result" ]] && (( ${#title} + ${#result} + 5 > room )); then
        result="${result%% *}"
        if (( room >= ${#result} + 10 && ${#title} + ${#result} + 5 > room )); then
            title="${title:0:room-${#result}-8}..."
        fi
    fi

    local -a row=('1;33' "$pointer" "$prefix_color" "$prefix" "$color" "$title")
    local reserve=0
    if [[ -n "$result" ]]; then reserve=$((${#result} + 6)); fi
    if [[ "$mode" == home ]] && (( width + ${#detail} + reserve > room )); then
        detail="${detail%%,*}"
    fi

    if [[ -n "$detail" ]] && (( width + ${#detail} + reserve <= room )); then
        local detail_color=''
        if [[ "$mode" == home ]]; then
            case "$detail" in
                *protected*|*partial*|*edited*|*missing*|Unavailable|Check*) detail_color='1;33' ;;
                'Not installed'|'No IDA builds'|'0/4 installed'|'pyenv not found') detail_color='90' ;;
                *) detail_color="${UI_COLORS[1]}" ;;
            esac
        fi
        printf -v padding '%*s' "$((width - ${#title}))" ''
        row+=("$detail_color" "$padding$detail")
        room=$((room - ${#padding} - ${#detail}))
    fi

    if [[ -n "$result" ]]; then
        case "$result" in
            ok*)     status_color='1;32' ;;
            failed*) status_color='1;31' ;;
            *)       status_color='1;33' ;;
        esac
        gap=$((room - ${#title} - ${#result} - 4))
        if (( gap > 0 )); then
            printf -v padding '%*s' "$gap" ''
            row+=('90' "${padding//  / .}" "$status_color" "[ $result ]")
        fi
    fi
    menu::row "${row[@]}"

    if (( i == MENU_INDEX && extra )); then
        printf -v padding '%*s' "$((MENU_WIDTH - room))" ''
        while (( extra > 0 )); do
            title="${title:room}"
            menu::row '' "$padding" "$color" "$title"
            extra=$((extra - 1))
        done
    fi
}

menu::draw() {
    local mode="$1" title="$2" warning="$3" selected="$4"
    shift 4
    local -a items=("$@")
    local n=$# i width=0 footer=1 groups=false spare visible first last help
    local number=$((MENU_INDEX + 1)) extra=0 room

    menu::begin
    if [[ "$mode" == confirm ]]; then
        menu::review_panel "${review_fields[@]}"
        if (( review_next != 0 )); then
            menu::show
            return
        fi
    fi
    if [[ "$mode" == multi ]] && (( MENU_HEIGHT >= 3 )); then
        footer=2
    fi
    (( MENU_HEIGHT > 1 )) || footer=0
    spare=$((MENU_HEIGHT - ${#MENU_LINES[@]} - n - footer))

    if [[ "$mode" == home ]]; then
        (( spare < 8 )) || groups=true
    elif (( spare >= 1 )); then
        if (( spare >= 4 )); then menu::row; fi
        menu::heading "$title"
        if (( spare >= 3 )); then menu::row; fi
    fi

    for i in "${!items[@]}"; do
        (( ${#items[i]} <= width )) || width=${#items[i]}
    done

    visible=$((MENU_HEIGHT - ${#MENU_LINES[@]} - footer - (spare >= 2)))

    # Fit wrapped lines for the focused choice before laying out adjacent choices.
    room=$((MENU_WIDTH - 5 - ${#number}))
    if [[ "$mode" == select || "$mode" == confirm ]] && (( room > 0 )); then
        extra=$(( (${#items[MENU_INDEX]} - 1) / room ))
        (( extra < visible )) || extra=$((visible - 1))
        visible=$((visible - extra))
    fi

    first=$((MENU_INDEX >= visible ? MENU_INDEX - visible + 1 : 0))
    last=$((first + visible < n ? first + visible : n))
    for (( i=first; i<last; i++ )); do
        if [[ "$groups" == true ]]; then
            if [[ -n "${MENU_GROUPS[i]:-}" ]]; then
                menu::row
                menu::heading "${MENU_GROUPS[i]}" "${MENU_GROUP_COLORS[i]}"
            elif (( i == n - 1 )); then
                menu::row
            fi
        fi
        menu::item "$mode" "$i" "${items[i]}" "$((width + 4))" "$((n - 1))" "$extra"
    done

    if (( spare >= 2 )); then menu::row; fi
    if (( footer == 2 )); then
        if [[ -n "$warning" ]]; then
            menu::row '1;33' "  $warning"
        else
            menu::row '1;36' "  $selected of $n selected"
        fi
    fi

    if (( footer )); then
        case "$mode" in
            home)
                help='Enter Open   Esc Quit'
                if (( MENU_WIDTH >= 36 )); then help='Enter Open   R Refresh   Esc Quit'; fi
            ;;
            multi)
                help='Space Toggle   A All/none   Enter Next   Esc Back'
                (( MENU_WIDTH >= 51 )) || help='Space  Enter Next  Esc Back'
                (( MENU_WIDTH >= 29 )) || help='Space  Enter  Esc'
            ;;
            *) help="Enter Select   Esc $MENU_BACK_LABEL" ;;
        esac
        if (( MENU_WIDTH >= ${#help} + 17 )); then help="Up/Down Move   $help"; fi
        if (( footer == 1 )) && [[ -n "$warning" ]]; then help="$warning"; fi
        menu::row "${UI_COLORS[3]}" "  $help"
    fi
    menu::show
}

# Only Space and A change the checklist. The focused row lives independently.
menu::page() {
    local mode="$1" title="$2" i selected warning='' answer=''
    MENU_INDEX="$3"
    shift 3
    local n=$#
    (( n > 0 )) || cli::die 'No menu entries available.'
    (( MENU_INDEX < n )) || MENU_INDEX=0

    if [[ "$mode" == confirm ]]; then
        # No keystroke queued on a setup page may approve a review.
        MENU_INDEX=0
        MENU_PENDING=''
        while menu::character -t 0.08; do :; done
    fi

    while true; do
        selected=0
        if [[ "$mode" == multi ]]; then
            for (( i=0; i<n; i++ )); do
                selected=$((selected + ${MENU_CHECKED[i]:-0}))
            done
        fi
        menu::draw "$mode" "$title" "$warning" "$selected" "$@"
        menu::key
        warning=''
        if [[ "$mode" == confirm ]]; then
            if [[ "$MENU_KEY" == enter && "$(stty size <&2 2>/dev/null || true)" != "$MENU_SIZE" ]]; then
                review_size=''
                continue
            fi
            menu::review_key
        fi

        case "$MENU_KEY" in
            up)   MENU_INDEX=$(((MENU_INDEX + n - 1) % n)) ;;
            down) MENU_INDEX=$(((MENU_INDEX + 1) % n)) ;;
            home) MENU_INDEX=0 ;;
            end)  MENU_INDEX=$((n - 1)) ;;
            [1-9]) (( MENU_KEY > n )) || MENU_INDEX=$((MENU_KEY - 1)) ;;
            ' ')
                if [[ "$mode" == multi ]]; then
                    MENU_CHECKED[MENU_INDEX]=$((1 - ${MENU_CHECKED[MENU_INDEX]:-0}))
                fi
            ;;
            a|A)
                if [[ "$mode" == multi ]]; then
                    for (( i=0; i<n; i++ )); do MENU_CHECKED[i]=$((selected != n)); done
                fi
            ;;
            r|R)
                if [[ "$mode" == home ]]; then MENU_ACTION=refresh; break; fi
            ;;
            back) MENU_ACTION=back; break ;;
            q|Q|quit|eof) MENU_ACTION=quit; break ;;
            enter)
                if [[ "$mode" == multi && "$selected" == 0 ]]; then
                    warning='Select at least one item.'
                    continue
                fi
                MENU_ACTION=next
                break
            ;;
        esac
    done
    menu::close
}

# The two free-form IDA values must stay literal, including spaces and shell punctuation.
menu::input() {
    local title="$1" placeholder="$2" kind="$4" warning='' before after offset room
    MENU_VALUE="$3"
    local cursor=${#MENU_VALUE}

    while true; do
        menu::begin
        if (( MENU_HEIGHT >= 3 )); then menu::heading "$title"; fi
        if (( MENU_HEIGHT >= 5 )); then menu::row '' "  Empty: $placeholder"; fi

        room=$((MENU_WIDTH > 3 ? MENU_WIDTH - 3 : 1))
        offset=$((cursor > room ? cursor - room : 0))
        before="${MENU_VALUE:0:cursor}"
        after="${MENU_VALUE:cursor}"
        menu::row '1;33' '> ' '' "${before:offset}" '1;36' '|' '' "$after"

        if [[ -n "$warning" ]] && (( MENU_HEIGHT > ${#MENU_LINES[@]} )); then
            menu::row '1;33' "  $warning"
        fi
        if (( MENU_HEIGHT > ${#MENU_LINES[@]} )); then
            menu::row "${UI_COLORS[3]}" '  Enter Next   Esc Back   Ctrl+U Clear   Ctrl+D Quit'
        fi
        menu::show
        menu::key
        warning=''

        case "$MENU_KEY" in
            back) MENU_ACTION=back; break ;;
            quit|eof) MENU_ACTION=quit; break ;;
            enter)
                if [[ "$kind" == version && -n "$MENU_VALUE" && ! "$MENU_VALUE" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]]; then
                    warning='Use 3.12 or 3.12.5.'
                elif [[ "$kind" == path && "$MENU_VALUE" == -* ]]; then
                    warning='Use a path, not a flag.'
                else
                    MENU_ACTION=next
                    break
                fi
            ;;
            left)  (( cursor == 0 )) || cursor=$((cursor - 1)) ;;
            right) (( cursor == ${#MENU_VALUE} )) || cursor=$((cursor + 1)) ;;
            home)  cursor=0 ;;
            end)   cursor=${#MENU_VALUE} ;;
            clear) MENU_VALUE=''; cursor=0 ;;
            delete) MENU_VALUE="$before${after:1}" ;;
            backspace)
                if (( cursor > 0 )); then
                    cursor=$((cursor - 1))
                    MENU_VALUE="${before:0:cursor}$after"
                fi
            ;;
            [[:print:]])
                MENU_VALUE="$before$MENU_KEY$after"
                cursor=$((cursor + 1))
            ;;
        esac
    done
    menu::close
}

# Explicit arguments skip the picker, not the review. Only --yes skips confirmation.
menu::wizard() {
    local mode="$1" title="$2" render review_step step choice=0 manage=false
    local MENU_BACK_LABEL=Back MENU_AUTO=false
    local -a MENU_CHECKED=() MENU_FOCUS=()

    if [[ "$mode" == yes ]]; then
        MENU_AUTO=true
    else
        menu::require_terminal 'Use --yes with explicit settings to skip confirmation.' "$mode"
        menu::start_input
    fi
    if [[ "$mode" == menu && "$OPERATION" == install && "$CAN_REMOVE" == true ]]; then manage=true; fi

    while true; do
        if [[ "$manage" == true ]]; then
            menu::page select "$title" "$choice" "$3" "$6"
            [[ "$MENU_ACTION" == next ]] || break
            choice=$MENU_INDEX
            if (( choice )); then OPERATION=remove; else OPERATION=install; fi
        fi

        if [[ "$OPERATION" == remove ]]; then
            render="$7"
            review_step="$8"
        else
            render="$4"
            review_step="$5"
        fi
        if [[ "$mode" != menu ]]; then
            MENU_BACK_LABEL=Cancel
            "$render" "$review_step"
            break
        fi

        # Install and remove may show different subsets of the same catalog.
        MENU_FOCUS=()
        MENU_CHECKED=()
        step=0
        while true; do
            MENU_INDEX="${MENU_FOCUS[step]:-0}"
            "$render" "$step"
            MENU_FOCUS[step]=$MENU_INDEX
            case "$MENU_ACTION" in
                next) step=$((step + 1)) ;;
                back)
                    (( step > 0 )) || break
                    step=$((step - 1))
                ;;
                *) break ;;
            esac
        done
        [[ "$manage" == true && "$MENU_ACTION" == back ]] || break
    done
    menu::finish
}

# An installer returns to its caller only after explicit approval.
menu::finish() {
    [[ "$MENU_AUTO" == true ]] || menu::stop_input

    case "$MENU_ACTION" in
        apply)
            if [[ "$UI_EMBEDDED" == true ]]; then exec 3>&-; fi
            SECONDS=0
            return 0
        ;;
        cancel) cli::outcome Cancelled 'No settings changed.' >&2 ;;
        back|quit) ;;
        *) cli::die 'No review decision.' ;;
    esac

    [[ "$UI_EMBEDDED" == true ]] || exit 0
    case "$MENU_ACTION" in
        cancel) exit 20 ;;
        back)
            if [[ -n "$MENU_PENDING" ]]; then printf '%s' "$MENU_PENDING" >&3; fi
            exit 21
        ;;
        quit) exit 22 ;;
    esac
}

menu::review_key() {
    case "$MENU_KEY" in
        back|q|Q|quit|eof) return ;;
    esac

    if (( review_next != 0 )); then
        if [[ "$MENU_KEY" == enter ]] && (( review_next > 0 )); then
            review_start=$review_next
            while menu::character -t 0.08; do :; done
        fi
        MENU_KEY=ignore
        return
    fi

    # A shortcut inside a typed sentence must never select Apply.
    case "$MENU_KEY" in
        up|down|home|end) answer='' ;;
        1|2)
            if [[ -n "$answer" ]]; then
                answer=invalid
                MENU_INDEX=0
                MENU_KEY=ignore
            else
                answer=number
            fi
        ;;
        enter) ;;
        *)
            answer+="$MENU_KEY"
            MENU_INDEX=0
            case "$answer" in
                [yY]|[yY][eE][sS]) MENU_INDEX=1 ;;
                [yY][eE]) ;;
                *) answer=invalid ;;
            esac
            MENU_KEY=ignore
        ;;
    esac
}

menu::review_row() {
    cli::panel_row "$MENU_WIDTH" "$@"
    review_rows+=("$UI_ROW")
    lengths+=("$UI_ROW_LENGTH")
}

menu::review_panel() {
    local label value color field=0 indent width i count remaining
    local -a review_rows=() lengths=()

    if [[ "$review_size" != "$MENU_HEIGHT:$MENU_WIDTH" ]]; then
        review_size="$MENU_HEIGHT:$MENU_WIDTH"
        review_start=0
        MENU_INDEX=0
        answer=''
    fi
    if (( MENU_HEIGHT < 6 || MENU_WIDTH < 20 )); then
        review_next=-1
        menu::row '1;33' ' Resize to review'
        if (( MENU_HEIGHT > 1 )); then menu::row '' " Esc $MENU_BACK_LABEL"; fi
        return
    fi

    while (( $# )); do
        printf -v label '  %-13s ' "$1:"
        value="${2//[[:cntrl:]]/?}"
        color="${UI_COLORS[field % ${#UI_COLORS[@]}]}"
        field=$((field + 1))
        shift 2

        width=$((MENU_WIDTH - ${#label}))
        (( width > 0 )) || width=1
        menu::review_row "$color" "$label" '' "${value:0:width}"
        value="${value:width}"
        indent='    '
        width=$((MENU_WIDTH - ${#indent}))
        while [[ -n "$value" ]]; do
            menu::review_row '' "$indent${value:0:width}"
            value="${value:width}"
        done
    done

    # Budget for both headings, both choices and the footer in the same frame.
    remaining=$(( ${#review_rows[@]} - review_start ))
    count=$remaining
    review_next=0
    if (( remaining + 5 > MENU_HEIGHT )); then
        count=$((MENU_HEIGHT - 2))
        (( count < remaining )) || count=$((remaining - 1))
        review_next=$((review_start + count))
    elif (( remaining + 9 <= MENU_HEIGHT )); then
        menu::row
    fi

    menu::heading "$review_title / Review"
    for (( i=review_start; i<review_start+count; i++ )); do
        MENU_BUFFER+="${review_rows[i]}"
        MENU_LINES+=("${lengths[i]}")
    done
    if (( review_next )); then
        menu::row "${UI_COLORS[3]}" " Enter More  Esc $MENU_BACK_LABEL"
    fi
}

menu::review() {
    local review_title="$1" review_start=0 review_next=0 review_size='' MENU_INDEX=0
    shift
    local -a review_fields=("$@")

    if [[ "$MENU_AUTO" == true ]]; then
        {
            cli::measure
            cli::section "$review_title"
            while (( $# )); do
                cli::field "$1:" "$2"
                shift 2
            done
        } >&2
        MENU_ACTION=apply
        return
    fi

    if [[ "$OPERATION" == remove ]]; then
        menu::page confirm 'Remove these items?' 0 'Cancel' 'Remove'
    else
        menu::page confirm "${MENU_QUESTION:-Apply these changes?}" 0 'Cancel' "${MENU_ACCEPT:-Apply changes}"
    fi
    if [[ "$MENU_ACTION" == next ]]; then
        if (( MENU_INDEX == 1 )); then MENU_ACTION=apply; else MENU_ACTION=cancel; fi
    fi
}
