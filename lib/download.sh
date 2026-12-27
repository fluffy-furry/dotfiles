#!/usr/bin/env bash

# Print bytes as megabytes with one decimal.
download::megabytes() {
    local bytes="$1"

    printf '%s.%s' "$((bytes / 1048576))" "$((bytes % 1048576 * 10 / 1048576))"
}

download::size() {
    local file="$1"

    if [[ -f "$file" ]]; then
        echo "$(($(wc -c < "$file")))"
    else
        echo 0
    fi
}

# Read the size from the last response. Earlier ones are redirects and retries.
download::total() {
    local headers="$1"

    if [[ ! -f "$headers" ]]; then
        echo 0

        return
    fi

    awk '
        { sub(/\r$/, "") }
        /^HTTP\// { total = 0 }
        tolower($1) == "content-length:" { total = $2 }
        END { print total + 0 }
    ' "$headers"
}

# Watch the size of the file, because the columns of curl's own meter change between releases.
download::draw() {
    local received total stats line width filled done_part rest

    received="$(download::size "$file")"
    total="$(download::total "$file.headers")"
    line="  $(cli::paint 90 "$UI_SIDE") $label  "

    if (( total == 0 )); then
        printf '\r\033[K%s%s MB' "$line" "$(download::megabytes "$received")"

        return
    fi

    # A redirect body or a restarted transfer can briefly disagree with the total.
    if (( received > total )); then
        received=$total
    fi

    printf -v stats '%3s%%  %s/%s MB' \
        "$((received * 100 / total))" \
        "$(download::megabytes "$received")" \
        "$(download::megabytes "$total")"

    width=$((UI_WIDTH - ${#label} - ${#stats} - 6))

    if (( width >= 8 )); then
        filled=$((width * received / total))

        cli::repeat "$UI_BLOCK" "$filled"
        done_part="$REPEATED"

        cli::repeat "$UI_BLOCK_EMPTY" "$((width - filled))"
        rest="$REPEATED"

        line+="$(cli::paint '1;32' "$done_part")$(cli::paint 90 "$rest")  "
    fi

    printf '\r\033[K%s%s' "$line" "$stats"
}

# Retry here, because --retry makes the curl in macOS 27 report success after a failure.
download::fetch() {
    local attempt rc=0

    for attempt in 1 2 3; do
        rc=0

        curl -q --fail --location --silent --show-error \
            --proto '=https' --proto-redir '=https' \
            --dump-header "$file.headers" --output "$file" "$url" 2> "$file.errors" || rc=$?

        (( rc != 0 )) || return 0

        sleep "$attempt"
    done

    return "$rc"
}

# Download one file and check it.
download::verified() {
    local label="$1" url="$2" file="$3" checksum="$4" rc=0

    if cli::terminal; then
        cli::draw_during download::draw download::fetch || rc=$?
    else
        download::fetch || rc=$?
    fi

    if (( rc != 0 )); then
        cli::die "$label download failed. $(tail -n 1 "$file.errors")"
    fi

    [[ "$(shasum -a 256 < "$file")" == "$checksum "* ]] || cli::die "$label has the wrong checksum."

    cli::step "$label" "$(download::megabytes "$(download::size "$file")") MB"
}
