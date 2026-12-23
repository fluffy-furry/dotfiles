#!/usr/bin/env bash

fonts::page() {
    local i id label emoji=false
    local -a labels=() MENU_DETAILS=() review=()

    if (( $1 == 0 )); then
        for id in "${FONT_IDS[@]}"; do
            labels+=("${FONT_LABEL[$id]}")
            case "${FONT_GLOB[$id]}" in
                *.otf) MENU_DETAILS+=(OTF) ;;
                *.ttf) MENU_DETAILS+=(TTF) ;;
            esac
        done

        menu::page multi Fonts "$MENU_INDEX" '' "${labels[@]}"
        return
    fi

    # Rebuild in catalog order so going back can remove a family as well as add it.
    SELECTED_FONTS=()
    for i in "${!FONT_IDS[@]}"; do
        [[ "${MENU_CHECKED[i]:-0}" == 1 ]] || continue
        id="${FONT_IDS[i]}"
        SELECTED_FONTS+=("$id")
        review+=(Family "${FONT_LABEL[$id]}")
        [[ "$id" != apple-emoji ]] || emoji=true
    done

    if (( $1 == 1 )); then
        [[ "$emoji" == true ]] || MENU_FOCUS[2]=0
        menu::page select 'Install fonts for' "$MENU_INDEX" '' 'My account' 'All users with sudo'
        return
    fi

    if [[ "$emoji" == true && "$1" == 2 ]]; then
        menu::page select 'Emoji preference' "$MENU_INDEX" '' 'Leave fontconfig alone' 'Prefer Apple Color Emoji'
        return
    fi

    SCOPE=user
    label='Current user'
    if (( MENU_FOCUS[1] == 1 )); then
        SCOPE=system
        label='All users (sudo)'
    fi
    fonts::destinations
    review+=(Scope "$label" Destination "$INSTALL_ROOT")

    EMOJI_CONFIG=false
    if [[ "$emoji" == true ]]; then
        if [[ "${MENU_FOCUS[2]:-0}" == 1 ]]; then
            EMOJI_CONFIG=true
            review+=(Fontconfig 'Prefer Apple Color Emoji' 'Config dir' "$FONTCONFIG_ROOT")
        else
            review+=(Fontconfig 'Leave unchanged')
        fi
    fi
    menu::review Fonts "${review[@]}"
}
