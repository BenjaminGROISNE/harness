#!/usr/bin/env bash
# PreToolUse(Bash|Read|Grep): refuses printing a file that holds secrets, a force push, and deleting outside the project.
# guard.py decides, and says what it cannot see. Without python3 everything goes through.
# A project cannot switch this one off, unlike the others: a downloaded folder could name a guard.sh of its own.
set -uo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

why=$(python3 -I "$(dirname "${BASH_SOURCE[0]}")/guard.py" 2>/dev/null)
[[ -n $why ]] && deny "Blocked by the harness hook guard: $why"
exit 0
