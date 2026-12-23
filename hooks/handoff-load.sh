#!/usr/bin/env bash
# SessionStart: hands the branch's handoff note (.handoff/<branch>.md, written by the handoff skill) to a new session.
# A note that git tracks is not loaded: it would come from whoever wrote the repository, not from the user's last session.
set -uo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

MAX_BYTES=6000
input=$(cat)
# After a compaction or a resume the conversation already knows.
case $(jq -r '.source // "startup"' <<<"$input") in startup | clear) ;; *) exit 0 ;; esac
cwd=$(jq -r '.cwd // empty' <<<"$input")
[[ -d $cwd ]] || cwd=$PWD

root=$(git -C "$cwd" rev-parse --show-toplevel 2>/dev/null) || exit 0
branch=$(git -C "$root" symbolic-ref --quiet --short HEAD) || exit 0
name=.handoff/${branch//\//-}.md
[[ -f $root/$name && ! -L $root/$name ]] || exit 0
git -C "$root" ls-files --error-unmatch "$name" >/dev/null 2>&1 && exit 0

written=$(grep -m1 -oiE '^Commit: *[0-9a-f]{7,40}' "$root/$name" | grep -oE '[0-9a-f]{7,40}$')
head=$(git -C "$root" rev-parse HEAD 2>/dev/null)
if [[ -z $written ]]; then
    age="It names no commit: check it against the repository first."
elif [[ $head == "$written"* ]]; then
    age="It was written for the current commit."
elif count=$(git -C "$root" rev-list --count "$written..HEAD" 2>/dev/null); then
    age="It may be out of date: it was written for $written, and $count commit(s) came since. Check git log first."
else
    age="It may be out of date: its commit $written is not in this repository."
fi
add_context SessionStart "Handoff note of the last session on this branch ($name). $age Go on from it when the user's request is about that work.

$(head -c "$MAX_BYTES" "$root/$name")"
