#!/usr/bin/env bash

MENU_INDEX=0
MENU_ACTION=''
MENU_PENDING=''
MENU_BACK_LABEL=Back
MENU_QUESTION='Apply these changes?'
MENU_ACCEPT='Apply changes'
MENU_LINES=()
MENU_TIMEOUT=0.08
if (( BASH_VERSINFO[0] < 4 )); then
    MENU_TIMEOUT=1
fi

menu::require_terminal() {
    [[ -t 0 && -t 1 && -t 2 ]] || cli::die "The menu needs a terminal. $1"
}

# read restores the terminal after each key, including on interruption. A lone Esc
# needs a short timeout to distinguish it from an arrow key's escape sequence.
menu::key() {
    local key part sequence='' i

    if [[ -n "$MENU_PENDING" ]]; then
        key="$MENU_PENDING"
        MENU_PENDING=''
    elif ! IFS= read -rsn1 -d '' key; then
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
            IFS= read -rsn1 -d '' -t "$MENU_TIMEOUT" part || return 0
            if [[ "$part" != '[' && "$part" != O ]]; then
                MENU_PENDING="$part"
                return 0
            fi

            MENU_KEY=ignore
            for (( i=0; i<12; i++ )); do
                IFS= read -rsn1 -d '' -t "$MENU_TIMEOUT" part || return 0
                sequence+="$part"
                [[ "$part" == [0-9\;] ]] || break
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
    elif [[ -n "$detail" ]] && (( width + ${#detail} <= room )); then
        printf -v padding '%*s' "$((width - ${#title}))" ''
        row+=('' "$padding$detail")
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
    local mode="$1" title="$2" hint="$3" warning="$4" selected="$5"
    shift 5
    local -a items=("$@")
    local n=$# i width=0 footer=1 groups=false spare visible first last help
    local number=$((MENU_INDEX + 1)) extra=0 room

    menu::begin
    if [[ "$mode" == multi ]] && (( MENU_HEIGHT >= 3 )); then
        footer=2
    fi
    (( MENU_HEIGHT > 1 )) || footer=0
    spare=$((MENU_HEIGHT - n - footer))

    if [[ "$mode" == home ]]; then
        (( spare < 8 )) || groups=true
    elif (( spare >= 1 )); then
        if (( spare >= 5 )); then menu::row; fi
        menu::heading "$title"
        if [[ -n "$hint" ]] && (( spare >= 4 && ${#hint} + 4 <= MENU_WIDTH )); then
            menu::row '' "    $hint"
        fi
        if (( spare >= 3 )); then menu::row; fi
    fi

    for i in "${!items[@]}"; do
        (( ${#items[i]} <= width )) || width=${#items[i]}
    done

    visible=$((MENU_HEIGHT - ${#MENU_LINES[@]} - footer - (spare >= 2)))

    # Wrap a focused choice, including long volume names and mount points, before fitting other rows.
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
            home) help='Enter Open   Esc Quit' ;;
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
    local mode="$1" title="$2" hint="$4" i selected warning=''
    MENU_INDEX="$3"
    shift 4
    local n=$#
    (( n > 0 )) || cli::die 'No menu entries available.'
    (( MENU_INDEX < n )) || MENU_INDEX=0

    if [[ "$mode" == confirm ]]; then
        MENU_INDEX=0
        MENU_PENDING=''
        while IFS= read -rsn1 -d '' -t "$MENU_TIMEOUT" i; do :; done
    fi

    while true; do
        selected=0
        if [[ "$mode" == multi ]]; then
            for (( i=0; i<n; i++ )); do
                selected=$((selected + ${MENU_CHECKED[i]:-0}))
            done
        fi
        menu::draw "$mode" "$title" "$hint" "$warning" "$selected" "$@"
        menu::key
        warning=''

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
            y|Y) [[ "$mode" != confirm ]] || MENU_INDEX=1 ;;
            n|N) [[ "$mode" != confirm ]] || MENU_INDEX=0 ;;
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

# The callback decides which page is visible next. Keep focus for each visited page.
menu::wizard() {
    local render="$1" step=0
    local -a MENU_CHECKED=()
    MENU_FOCUS=()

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

menu::confirm() {
    local MENU_INDEX=0

    menu::page confirm "${1:-$MENU_QUESTION}" 0 '' 'Cancel' "$MENU_ACCEPT"
    if [[ "$MENU_ACTION" == next ]]; then
        if (( MENU_INDEX == 1 )); then MENU_ACTION=apply; else MENU_ACTION=cancel; fi
    fi
}

menu::review() {
    local title="$1" label value color field=0 indent width
    local -a review
    shift

    menu::begin
    menu::row
    menu::heading "$title / Review"
    while (( $# )); do
        printf -v label '  %-13s ' "$1:"
        value="${2//[[:cntrl:]]/?}"
        color="${UI_COLORS[field % ${#UI_COLORS[@]}]}"
        field=$((field + 1))
        shift 2

        if (( ${#label} + ${#value} <= MENU_WIDTH )); then
            menu::row "$color" "$label" '' "$value"
        else
            menu::row "$color" "$label"
            indent='    '
            (( MENU_WIDTH > 4 )) || indent=''
            width=$((MENU_WIDTH - ${#indent}))
            while [[ -n "$value" ]]; do
                menu::row '' "$indent${value:0:width}"
                value="${value:width}"
            done
        fi
    done
    menu::show
    review=("${MENU_LINES[@]}")
    MENU_LINES=()

    menu::confirm
    MENU_LINES=("${review[@]}")
    menu::close
}
