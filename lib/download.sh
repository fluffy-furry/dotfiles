#!/usr/bin/env bash

# A curl status record has 12 fields. Its byte counts already include unit suffixes.
download::panel() {
    local percent="$1" total="$2" received="$3" speed="$4" eta="$5"
    local width=$((UI_WIDTH - 7)) bar fill rest line stats

    printf -v line '%*s' "$width" ''
    line="${line// /─}"

    cli::paint '90' "  ╭─ transfer ${line:11}╮"
    printf '\n  │ '

    if [[ "$total" == 0 ]]; then
        printf '%-*s' "$((width - 2))" 'Waiting for transfer size'
    else
        bar=$((width - 7))
        fill=$((bar * 10#$percent / 100))

        printf -v rest '%*s' "$((bar - fill))" ''
        printf -v fill '%*s' "$fill" ''

        cli::paint '36' "${fill// /█}"
        cli::paint '90' "${rest// /░}"
        printf ' %3s%%' "$percent"
    fi

    printf ' │\n  │ '
    printf -v stats '%s / %s   %s/s   ETA %s' "$received" "$total" "$speed" "$eta"
    printf '%-*s │\n' "$((width - 2))" "$stats"

    cli::paint '90' "  ╰${line}╯"
    printf '\n'
}

download::meter() {
    local record line visible=false
    local -a fields

    while IFS= read -r -d $'\r' record || [[ -n "$record" ]]; do
        while IFS= read -r line; do
            case "$line" in
                ''|*'% Total    % Received'*|*'Dload  Upload   Total'*) continue ;;
            esac

            if [[ "$visible" == true ]]; then
                printf '\033[4A\033[J'
                visible=false
            fi

            read -ra fields <<< "$line"

            if [[ ${#fields[@]} == 12 && ${fields[2]} =~ ^([0-9]{1,2}|100)$ && ${fields[9]} == *:* ]]; then
                download::panel "${fields[2]}" "${fields[1]}" "${fields[3]}" "${fields[11]}" "${fields[10]}"
                visible=true
            else
                printf '%s\n' "$line"
            fi
        done <<< "$record"
    done

    if [[ "$visible" == true ]]; then
        printf '\033[4A\033[J'
    fi
}

common::curl_https() {
    local -a flags=(-q --fail --location --retry 2 --connect-timeout 15 --max-time 180 --proto '=https' --proto-redir '=https')
    local UI_WIDTH

    cli::measure >&2

    if ! cli::terminal >&2; then
        curl "${flags[@]}" --silent --show-error "$@"
    elif ! cli::color >&2 || ! cli::utf8 || (( UI_WIDTH < 60 )); then
        curl "${flags[@]}" --progress-bar "$@"
    else
        # Keep the payload on the original stdout. Only curl's stderr enters the meter.
        {
            LC_ALL=C curl "${flags[@]}" "$@" 2>&1 >&3 | download::meter >&2
        } 3>&1
    fi
}

download::verified() {
    local url="$1" archive="$2" expected="$3" digest

    common::curl_https "$url" --output "$archive" || cli::die "Download failed: ${url##*/}"
    digest="$(shasum -a 256 < "$archive")" || cli::die 'Could not calculate SHA-256.'
    [[ "${digest%% *}" == "$expected" ]] || cli::die "SHA-256 mismatch: ${url##*/}"
}
