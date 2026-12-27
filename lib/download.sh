#!/usr/bin/env bash

# Print bytes as megabytes with one decimal.
download::megabytes() {
    local bytes="$1"

    printf '%s.%s' "$((bytes / 1048576))" "$((bytes % 1048576 * 10 / 1048576))"
}

# Read the size from the last response. Earlier ones are redirects and retries.
download::total() {
    local headers="$1" name value total=0

    while IFS=': ' read -r name value; do
        case "${name,,}" in
            http/*) total=0 ;;

            content-length)
                value="${value%$'\r'}"

                if [[ "$value" =~ ^[0-9]+$ ]]; then
                    total="$value"
                fi
            ;;
        esac
    done < "$headers"

    printf '%s\n' "$total"
}

download::draw() {
    local label="$1" received="$2" total="$3"
    local stats bar rest width filled

    printf '\r\033[K  %s ' "$label"

    if (( total == 0 )); then
        printf '%s MB' "$(download::megabytes "$received")"

        return
    fi

    printf -v stats '%3s%%  %s/%s MB' \
        "$((received * 100 / total))" \
        "$(download::megabytes "$received")" \
        "$(download::megabytes "$total")"

    # One spare column stops the line from wrapping, which would leave old frames behind.
    width=$((UI_WIDTH - ${#label} - ${#stats} - 8))

    if (( width >= 8 )); then
        filled=$((width * received / total))
        printf -v bar '%*s' "$filled" ''
        printf -v rest '%*s' "$((width - filled))" ''

        cli::paint '1;33' '['
        cli::paint '1;36' "${bar// /$UI_FULL}"
        cli::paint 90 "${rest// /$UI_EMPTY}"
        cli::paint '1;33' '] '
    fi

    printf '%s' "$stats"
}

# Watch the size of the file, because the columns of curl's own meter change between releases.
# Stdin carries curl's errors and closes when curl exits, including after Ctrl+C.
download::meter() {
    local label="$1" file="$2" headers="$3"
    local line='' errors='' total=0 received rc

    while true; do
        rc=0
        IFS= read -r -t 0.1 line || rc=$?

        if (( rc == 0 )); then
            errors+="$line"$'\n'
            continue
        fi

        # A status above 128 is a timeout. Anything else is the end of the input.
        (( rc > 128 )) || break

        if (( total == 0 )); then
            total="$(download::total "$headers")"
        fi

        received="$(stat -c %s -- "$file" 2>/dev/null)" || received=0

        # A redirect body or a restarted transfer can briefly disagree with the total.
        if (( total > 0 && received > total )); then
            received=$total
        fi

        download::draw "$label" "$received" "$total"
    done

    printf '\r\033[K%s' "$errors$line"
}

common::download() {
    local label="$1" url="$2" file="$3" headers="$3.headers" rc=0 UI_WIDTH
    local -a flags=(
        -q --fail --location --retry 3 --silent --show-error
        --proto '=https' --proto-redir '=https'
    )

    cli::measure

    if cli::terminal; then
        : > "$headers"

        curl "${flags[@]}" --dump-header "$headers" --output "$file" "$url" 2>&1 |
            download::meter "$label" "$file" "$headers" || rc=$?

        rm -f -- "$headers"
    else
        curl "${flags[@]}" --output "$file" "$url" || rc=$?
    fi

    (( rc == 0 )) || return "$rc"

    cli::success "$label, $(download::megabytes "$(stat -c %s -- "$file")") MB"
}
