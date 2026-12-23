#!/bin/zsh -f
set -eu

make_init() {
    local bin=$1 resolved=${1:A}
    init='eval "$('${(q)bin}' init zsh)"'

    # Starship 1.28 drops one level of path quoting when Zsh expands the prompt.
    if [[ ${(q)resolved} != "$resolved" ]]; then
        init='() {
    local bin=${1:A}
    eval "$("$bin" init zsh)"
    PROMPT=${PROMPT//"$bin"/${(q)bin}}
    RPROMPT=${RPROMPT//"$bin"/${(q)bin}}
} '${(q)bin}
    fi
}

make_init "$1"
mode=$2

# Never source a profile to inspect it. Keep its original bytes, including the final newline.
profile=''
if IFS= read -r -d '' profile; then
    print -u2 'Cannot edit a binary Zsh profile.'
    exit 1
fi
newline=$'\n'
state=absent
if [[ $profile == *"$init"* ]]; then
    before=${profile%%"$init"*}
    after=${profile#*"$init"}
    if [[ ( -z $before || $before == *$newline ) && ( -z $after || $after == $newline* ) ]]; then
        state=matched
    fi
fi

# A second loader, a changed command or a surrounding shell construct is not ours to remove.
rest=$profile
if [[ $state == matched ]]; then rest=$before$after; fi
for line in "${(@f)rest}"; do
    [[ $line =~ '^[[:blank:]]*#' ]] && continue
    if [[ ( $line == *'eval '* || $line == *'source '* || $line == *'. <('* ) &&
          ( $line == *starship*init*zsh* || $line == *'"$bin" init zsh'* ) ]]; then
        state=external
        break
    fi
done

case $mode in
    inspect) print -r -- "$state" ;;
    install)
        [[ $state == absent ]] || exit 1
        print -rn -- "$profile"
        if [[ -n $profile ]]; then
            [[ $profile == *$newline ]] || print
            print
        fi
        print -r -- "$init"
    ;;
    replace)
        [[ $state == matched ]] || exit 1
        make_init "$3"
        print -rn -- "$before$init$after"
    ;;
    remove)
        [[ $state == matched ]] || exit 1
        # The user may have deleted the separator or added commands on either side.
        if [[ ( $3 == appended || $3 == joined ) && $before == *$newline$newline ]]; then
            before=${before%$newline}
            if [[ $3 == joined && -z ${after#$newline} ]]; then before=${before%$newline}; fi
        fi
        print -rn -- "$before${after#$newline}"
    ;;
    *) exit 1 ;;
esac
