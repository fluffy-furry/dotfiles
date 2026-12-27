#!/usr/bin/env bash

# Add and remove one marked block in .zshrc.

ZSHRC="${ZDOTDIR:-${HOME:?}}/.zshrc"
ZSHRC_START='# >>> dotfiles starship >>>'
ZSHRC_END='# <<< dotfiles starship <<<'
ZSHRC_STATE=absent

# Older versions added the line without markers and kept it in this record.
ZSHRC_RECORD="starship/zsh-$(printf '%s' "$ZSHRC" | state::hash)"

# Unlike $(<file), this keeps trailing newlines.
zshrc::read() {
    CONTENT=''

    if [[ -f "$ZSHRC" ]]; then
        IFS= read -r -d '' CONTENT < "$ZSHRC" || true
    fi
}

# Split CONTENT around the lines from START to END into BEFORE and AFTER.
zshrc::split() {
    local start="$1" end="$2" text=$'\n'"$CONTENT"$'\n'

    [[ "$text" == *$'\n'"$start"$'\n'* ]] || return 1

    BEFORE="${text%%$'\n'"$start"$'\n'*}"$'\n'
    BEFORE="${BEFORE#$'\n'}"

    AFTER="${text#*$'\n'"$start"$'\n'}"

    if [[ -n "$end" ]]; then
        AFTER=$'\n'"$AFTER"

        [[ "$AFTER" == *$'\n'"$end"$'\n'* ]] || return 1
        AFTER="${AFTER#*$'\n'"$end"$'\n'}"
    fi

    AFTER="${AFTER%$'\n'}"
}

zshrc::loader() {
    local binary="$1"

    printf 'eval "$(%q init zsh)"' "$binary"
}

zshrc::find() {
    local binary

    if zshrc::split "$ZSHRC_START" "$ZSHRC_END"; then
        return 0
    fi

    [[ -f "$STATE_DIR/$ZSHRC_RECORD" ]] || return 1

    binary="$(sed -n 2p "$STATE_DIR/$ZSHRC_RECORD")"
    zshrc::split "$(zshrc::loader "$binary")" ''
}

zshrc::scan() {
    zshrc::read
    ZSHRC_STATE=absent

    if zshrc::find; then
        ZSHRC_STATE=managed
    elif grep -Eq '^[^#]*(eval|source|\. <\().*(starship|\$bin).*init.*zsh' <<< "$CONTENT"; then
        ZSHRC_STATE=personal
    fi
}

zshrc::check_syntax() {
    zshrc::read

    if ! printf '%s' "$CONTENT" | /bin/zsh -fn 2>/dev/null; then
        cli::die ".zshrc has a syntax error. To find it: zsh -n $(cli::tidy "$ZSHRC")"
    fi
}

# Write through the existing file, which keeps its permissions and any symlink.
zshrc::write() {
    local content="$1"

    mkdir -p -- "$(dirname -- "$ZSHRC")"

    if [[ -f "$ZSHRC" ]]; then
        cp -p -- "$ZSHRC" "$ZSHRC.dotfiles-backup"
    fi

    printf '%s' "$content" > "$ZSHRC" || cli::die "Could not write $ZSHRC."
}

zshrc::install() {
    local binary="$1" updated

    if [[ "$ZSHRC_STATE" == personal ]]; then
        cli::step "$ZSHRC" 'already set up'

        return
    fi

    zshrc::read

    if ! zshrc::find; then
        BEFORE="$CONTENT"
        AFTER=''

        if [[ -n "$BEFORE" && "$BEFORE" != *$'\n' ]]; then
            BEFORE+=$'\n'
        fi

        if [[ -n "$BEFORE" ]]; then
            BEFORE+=$'\n'
        fi
    fi

    updated="$BEFORE$ZSHRC_START"$'\n'
    updated+="$(zshrc::loader "$binary")"$'\n'
    updated+="$ZSHRC_END"$'\n'
    updated+="$AFTER"

    if [[ "$updated" == "$CONTENT" ]]; then
        cli::step "$ZSHRC" 'no change'

        return
    fi

    zshrc::write "$updated"
    state::forget "$ZSHRC_RECORD"
    cli::step "$ZSHRC" ok
}

zshrc::remove() {
    [[ "$ZSHRC_STATE" == managed ]] || return 0

    zshrc::read
    zshrc::find

    # Drop the blank line that separated the block from what came before.
    if [[ "$BEFORE" == *$'\n\n' ]]; then
        BEFORE="${BEFORE%$'\n'}"
    fi

    # Nothing else in it means the file only existed for Starship.
    if [[ -z "$BEFORE$AFTER" && ! -L "$ZSHRC" ]]; then
        rm -f -- "$ZSHRC"
        cli::step "$ZSHRC" deleted
    else
        zshrc::write "$BEFORE$AFTER"
        cli::step "$ZSHRC" cleaned
    fi

    state::forget "$ZSHRC_RECORD"
}
