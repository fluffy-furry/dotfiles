#!/usr/bin/env bash

# Keep the scopes that apply: any for installing, or the ones with fonts for removing.
fonts::find_scopes() {
    local scope

    MENU_SCOPES=()

    for scope in "${FONT_SCOPES[@]}"; do
        if [[ "$OPERATION" == install ]] || fonts::any_installed "$scope"; then
            MENU_SCOPES+=("$scope")
        fi
    done

    if [[ " ${MENU_SCOPES[*]} " != *" $SCOPE "* ]]; then
        fonts::use_scope "${MENU_SCOPES[0]}"
    fi
}

fonts::switch_scope() {
    if [[ "$SCOPE" == user ]]; then
        fonts::use_scope system
    else
        fonts::use_scope user
    fi

    # The remove list differs between scopes, so old checkmarks would point at other rows.
    if [[ "$OPERATION" == remove ]]; then
        MENU_CHECKED=()
        MENU_INDEX=0
    fi
}

fonts::draw_list() {
    local id count
    local title="${OPERATION^} fonts" MENU_NOTE="$INSTALL_ROOT" MENU_SWITCH=''
    local -a labels=() MENU_DETAILS=()

    LISTED_FONTS=()

    if (( ${#MENU_SCOPES[@]} > 1 )); then
        MENU_SWITCH='all users'

        if [[ "$SCOPE" == system ]]; then
            MENU_SWITCH='only me'
        fi
    fi

    for id in "${FONT_IDS[@]}"; do
        count="${FONT_COUNTS[$SCOPE:$id]}"

        if [[ "$OPERATION" == remove ]] && (( count == 0 )); then
            continue
        fi

        LISTED_FONTS+=("$id")
        labels+=("${FONT_LABEL[$id]}")

        if (( count >= ${FONT_STYLES[$id]} )); then
            MENU_DETAILS+=(installed)
        elif (( count > 0 )); then
            MENU_DETAILS+=("$count of ${FONT_STYLES[$id]}")
        else
            MENU_DETAILS+=('')
        fi
    done

    menu::page multi "$title" "$MENU_INDEX" "${labels[@]}"
}

fonts::list_page() {
    local index

    fonts::find_scopes
    fonts::draw_list

    while [[ "$MENU_ACTION" == switch ]]; do
        fonts::switch_scope
        fonts::draw_list
    done

    SELECTED_FONTS=()

    for index in "${!LISTED_FONTS[@]}"; do
        if [[ "${MENU_CHECKED[index]:-0}" == 1 ]]; then
            SELECTED_FONTS+=("${LISTED_FONTS[index]}")
        fi
    done
}

fonts::confirm_page() {
    local id label=Fonts
    local -a fields=()

    for id in "${SELECTED_FONTS[@]}"; do
        fields+=("$label" "${FONT_LABEL[$id]}")
        label=''
    done

    if [[ "$OPERATION" == remove ]]; then
        fields+=(From "$INSTALL_ROOT")
    else
        fields+=(To "$INSTALL_ROOT")

        if fonts::selected apple-emoji && [[ "$SET_DEFAULT_EMOJI" == true ]]; then
            fields+=(Emoji 'Apple as default')
        fi
    fi

    menu::confirm "${OPERATION^} fonts" "${fields[@]}"
}

fonts::page() {
    if (( $1 == 0 )); then
        fonts::list_page
    else
        fonts::confirm_page
    fi
}
