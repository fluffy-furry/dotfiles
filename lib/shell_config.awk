BEGIN {
    # Only old installations have paired comments. New files contain plain shell code.
    label["zsh"] = "Zsh settings (managed by configure_zsh.sh)"
    label["starship"] = "Starship prompt (managed by install_starship.sh)"
    label["pyenv"] = "pyenv (managed by install_pyenv.sh)"

    for (name in label) {
        opening["# >>> " label[name] " >>>"] = name
        closing["# <<< " label[name] " <<<"] = name
    }

    count = split(ENVIRON["DOTFILES_SNIPPETS"], snippets, "\034")
    settings = snippets[1]

    for (i = 1; i <= count; i++) {
        remember(snippets[i])

        # Older versions omitted blank lines. Only compact the known templates.
        if (gsub(/\n\n/, "\n", snippets[i])) {
            remember(snippets[i])
        }
    }
}

function remember(snippet,    size, parts) {
    known[snippet] = 1
    size = split(snippet, parts, "\n")
    first_line[parts[1]] = 1

    if (size > max_lines) {
        max_lines = size
    }
}

function normalize_starship(line,    command, suffix) {
    if (!sub(/^eval "\$\(/, "", line) || !match(line, / init zsh\)"([[:blank:]]+#.*|[[:blank:]]*)$/)) {
        return
    }

    command = substr(line, 1, RSTART - 1)
    suffix = substr(line, RSTART)

    if (command == "starship" ||
        command ~ /^\/((\\.|[^[:space:]"\\])*\/)?starship$/ ||
        command ~ /^"\/([^"\\]*\/)?starship"$/) {
        sub(/^ init zsh\)"/, "", suffix)
        lines[NR] = settings
        trailing[NR] = suffix
    }
}

# The shorter pyenv form is also a prefix of the virtualenv form.
function snippet_length(start,    i, candidate, longest) {
    if (!(lines[start] in first_line)) {
        return 0
    }

    for (i = start; i <= NR && i < start + max_lines; i++) {
        candidate = candidate (i == start ? "" : "\n") lines[i]

        if (candidate in known) {
            longest = i - start + 1
        }
    }

    return longest + 0
}

function emit_settings(suffix) {
    if (!written) {
        print settings suffix
        written = 1
    } else if (suffix ~ /#/) {
        print suffix
    }
}

{
    lines[NR] = $0

    if ($0 in opening) {
        if (active) {
            exit 1
        }

        active = opening[$0]
        start_line = NR
    } else if ($0 in closing) {
        if (closing[$0] != active) {
            exit 1
        }

        if (active == tool) {
            block_end[start_line] = NR
            has_block = 1
        }

        active = ""
    } else if (tool == "starship" && (!active || active == tool)) {
        normalize_starship($0)
    }
}

END {
    if (active || !(tool in label) || settings == "") {
        exit 1
    }

    for (i = 1; i <= NR; i++) {
        if (i in block_end) {
            emit_settings(trailing[i + 1])
            i = block_end[i]
        } else if ((size = snippet_length(i)) > 0) {
            if (!has_block) {
                emit_settings(trailing[i])
            } else if (trailing[i] ~ /#/) {
                print trailing[i]
            }

            i += size - 1
        } else {
            print lines[i]
        }
    }

    if (!written) {
        if (NR && lines[NR] != "") {
            print ""
        }

        emit_settings()
    }
}
