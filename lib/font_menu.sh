#!/usr/bin/env bash

fonts::checklist() {
    local id key i detail kept title="Fonts ($SCOPE)"
    local -a visible=() labels=() MENU_DETAILS=()

    for id in "${FONT_IDS[@]}"; do
        key="$SCOPE:$id"
        kept="${FONT_KEPT[$key]}"
        if [[ "$id" == apple-emoji ]]; then
            kept=$((kept + ${FONT_KEPT[$SCOPE:config]}))
        fi

        if [[ "$OPERATION" == remove ]]; then
            fonts::removable "$SCOPE" "$id" || continue
            title="Remove fonts ($SCOPE)"
            detail="${FONT_OWNED[$key]} removable"
            if [[ "$id" == apple-emoji && "$EMOJI_CONFIG" == true && "${FONT_OWNED[$SCOPE:config]}" == 1 ]]; then
                if [[ "${FONT_OWNED[$key]}" == 0 ]]; then
                    detail='Config only'
                else
                    detail+=' + config'
                fi
            fi
        else
            detail="${FONT_COUNTS[$key]}/${FONT_STYLES[$id]} styles"
            if (( ! kept )); then
                case "${FONT_GLOB[$id]}" in
                    *.otf) detail+='   OTF' ;;
                    *.ttf) detail+='   TTF' ;;
                esac
            fi
        fi
        if (( kept )); then detail+="   $kept protected"; fi

        labels+=("${FONT_LABEL[$id]}")
        visible+=("$id")
        MENU_DETAILS+=("$detail")
    done

    menu::page multi "$title" "$MENU_INDEX" "${labels[@]}"

    SELECTED_FONTS=()
    SELECTED_FONT_SET=()
    for i in "${!visible[@]}"; do
        if [[ "${MENU_CHECKED[i]:-0}" == 1 ]]; then
            fonts::select "${visible[i]}"
        fi
    done
}

fonts::review() {
    local id key title=Fonts label='Current user'
    local -a fields=()

    [[ "$SCOPE" != system ]] || label='All users (sudo)'
    fields+=(Scope "$label")
    for id in "${SELECTED_FONTS[@]}"; do
        key="$SCOPE:$id"
        if [[ "$OPERATION" == remove ]]; then
            title='Remove fonts'
            case "${FONT_OWNED[$key]}" in
                0) fields+=(Family "${FONT_LABEL[$id]} (preference only)") ;;
                1) fields+=(Move "${FONT_LABEL[$id]} (1 style)") ;;
                *) fields+=(Move "${FONT_LABEL[$id]} (${FONT_OWNED[$key]} styles)") ;;
            esac
        else
            fields+=(Family "${FONT_LABEL[$id]} (${FONT_COUNTS[$key]}/${FONT_STYLES[$id]} present)")
        fi
    done
    fields+=(Directory "$INSTALL_ROOT")

    if [[ -n "${SELECTED_FONT_SET[apple-emoji]:-}" ]]; then
        if [[ "$EMOJI_CONFIG" == false ]]; then
            fields+=(Fontconfig 'Leave unchanged')
        elif [[ "$OPERATION" == install ]]; then
            fields+=(Fontconfig 'Prefer Apple Color Emoji' File "$FONTCONFIG_ROOT/$APPLE_CONFIG_NAME")
        elif [[ "${FONT_OWNED[$SCOPE:config]}" == 1 ]]; then
            fields+=(Move "$FONTCONFIG_ROOT/$APPLE_CONFIG_NAME")
        else
            fields+=(Fontconfig 'Leave unchanged')
        fi
    fi

    if [[ "$OPERATION" == remove ]]; then
        fields+=(Recovery 'Keep originals in a recovery folder' Keep 'Existing, changed or linked files')
    fi

    fonts::plan
    menu::review "$title" "${fields[@]}"
}

fonts::page() {
    local step="$1" scope title='Install fonts for' checklist=0
    local -a scopes=()

    EMOJI_CONFIG="${EMOJI_PREFERENCE:-true}"
    for scope in "${FONT_SCOPES[@]}"; do
        if [[ "$OPERATION" == remove ]]; then
            [[ "${REMOVABLE[$scope]}" == true ]] || continue
            title='Remove fonts for'
        fi
        scopes+=("$scope")
    done

    # Pick the scope first so both the counts and the checkboxes reflect it.
    if (( ${#scopes[@]} > 1 )); then
        if (( step == 0 )); then
            menu::page select "$title" "$MENU_INDEX" 'My account' 'All users (sudo)'
            if [[ "$SCOPE" != "${scopes[MENU_INDEX]}" ]]; then
                MENU_CHECKED=()
                MENU_FOCUS=()
            fi
            fonts::destinations "${scopes[MENU_INDEX]}"
            return
        fi
        checklist=1
    else
        fonts::destinations "${scopes[0]}"
    fi

    if (( step == checklist )); then
        fonts::checklist
        return
    fi

    if [[ -z "${SELECTED_FONT_SET[apple-emoji]:-}" ]]; then
        EMOJI_CONFIG=false
        MENU_FOCUS[checklist+1]=0
    elif [[ "$MODE" == menu && "$OPERATION" == install && -z "$EMOJI_PREFERENCE" ]]; then
        if (( step == checklist + 1 )); then
            menu::page select 'Emoji preference' "$MENU_INDEX" 'Leave fontconfig alone' 'Prefer Apple Color Emoji'
            return
        fi
        EMOJI_CONFIG=false
        if (( MENU_FOCUS[checklist+1] == 1 )); then EMOJI_CONFIG=true; fi
    fi

    fonts::review
}
