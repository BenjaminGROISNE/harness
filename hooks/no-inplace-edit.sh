#!/usr/bin/env bash
# PreToolUse(Bash): files in a repository change through the edit tools only, so every change shows as a diff.
# Refuses sed -i, perl -i, a python heredoc that writes, and a shell redirect into a source file of a repository.
# Files outside a repository, ignored by git, or under /tmp are left alone. A path held in a variable is not checked.
set -uo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
project_has_own no-inplace-edit.sh && exit 0

input=$(cat)
cmd=$(jq -r '.tool_input.command // empty' <<<"$input")
cwd=$(jq -r '.cwd // empty' <<<"$input")
[[ -z $cmd ]] && exit 0
[[ -d $cwd ]] || cwd=$PWD

refuse() { deny "Blocked by the harness hook no-inplace-edit: $1. Change files with the edit tools."; }

# The command without heredoc bodies: a commit message that mentions `sed -i` runs nothing. `<<<` is no heredoc.
shell=$(awk '
    end != "" { if ($0 ~ "^[ \t]*" end "[ \t]*$") end = ""; next }
    { print }
    match($0, /(^|[^<])<<-?[ ]*["\x27]?[A-Za-z_]+/) {
        end = substr($0, RSTART, RLENGTH); gsub(/^[^<]*<<-?[ ]*["\x27]?/, "", end)
    }' <<<"$cmd")

# -i / --in-place, in any flag cluster.
grep -Eq '(^|[;&|(` ]|\$\()sed( +-[a-zA-Z]+)* +(-[a-zA-Z]*i|--in-place)' <<<"$shell" && refuse 'sed in-place edit'
grep -Eq '(^|[;&|(` ]|\$\()perl( +-[a-zA-Z]+)* +-[a-zA-Z]*i' <<<"$shell" && refuse 'perl in-place edit'

if grep -Eq 'python3?[^|;&]*<<' <<<"$cmd" && grep -Eq "write_text|\.write\(|open\([^)]*, *['\"][wa]" <<<"$cmd"; then
    refuse 'python heredoc writing a file'
fi

in_repository() { # $1: a path as written in the command
    local path=$1 dir
    [[ $path == *'$'* || $path == /tmp/* || $path == /dev/* ]] && return 1
    # The tilde is text from the command, expanded here on purpose.
    # shellcheck disable=SC2088
    [[ $path == '~/'* ]] && path=$HOME/${path:2}
    [[ $path == /* ]] || path=$cwd/$path
    dir=$(dirname "$path")
    [[ -d $dir ]] || return 1
    safe_git -C "$dir" rev-parse --is-inside-work-tree >/dev/null 2>&1 || return 1
    ! safe_git -C "$dir" check-ignore -q "$path"
}

src='[^ ;&|<>]*\.(java|md|xml|json|ya?ml|toml|properties|css|html|fxml|kt|py|ts|tsx|js|sh|env)'
while read -r target; do
    [[ -n $target ]] && in_repository "$target" && refuse "shell write into $target"
done < <(grep -Eo "(>>?|tee( -a)?) *$src" <<<"$shell" | sed -E 's/^(>>?|tee( -a)?) *//' | tr -d "\"'")

exit 0
