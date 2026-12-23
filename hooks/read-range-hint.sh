#!/usr/bin/env bash
# PreToolUse(Read|Bash): the first whole read of a long text file is stopped once per file and session, with a hint to
# search first and read a range: every later call reads again what lands in the conversation. Asking again passes.
set -uo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
project_has_own read-range-hint.sh && exit 0

LIMIT=300
input=$(cat)
session=$(jq -r '.session_id // "none" | gsub("[^A-Za-z0-9_-]"; "_")' <<<"$input")
state="${TMPDIR:-/tmp}/harness-read-hints-$UID/$session"

files=()
case $(jq -r '.tool_name // empty' <<<"$input") in
    Read)
        # A range, or an explicit whole read, is a choice already made.
        jq -e '.tool_input | (.offset != null or .limit != null or .allow_large == true or .pages != null)' \
            <<<"$input" >/dev/null && exit 0
        files=("$(jq -r '.tool_input.file_path // empty' <<<"$input")")
        ;;
    Bash)
        # Only a plain `cat FILE…`: anything fancier reads a part.
        while read -r f; do files+=("$f"); done < <(jq -r '.tool_input.command // empty' <<<"$input" \
            | grep -Eo '(^|[;&|] *)cat( +[^ ;&|<>$`]+)+' | sed -E 's/^[;&| ]*cat +//' | tr ' ' '\n' | grep -v '^-')
        ;;
    *) exit 0 ;;
esac

cwd=$(jq -r '.cwd // empty' <<<"$input")
for f in "${files[@]}"; do
    [[ -n $f ]] || continue
    [[ $f == /* || -z $cwd ]] || f=$cwd/$f
    [[ -f $f ]] || continue
    grep -Iq . "$f" 2>/dev/null || continue   # text only: images and PDFs are read whole by design
    lines=$(wc -l <"$f")
    (( lines > LIMIT )) || continue
    key=$(printf '%s' "$f" | cksum | tr ' ' '-')
    [[ -e $state/$key ]] && continue
    mkdir -p "$state" && touch "$state/$key" || exit 0   # no memory of the hint: never block twice
    deny "Hint from the harness: $f has $lines lines. Search for the part and read a range. If the whole file is needed, ask again: the next read passes."
done
exit 0
