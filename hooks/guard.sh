#!/usr/bin/env bash
# PreToolUse(Bash|Read|Grep): refuses printing a file that holds secrets, a force push, and deleting outside the project;
# asks the user before a command that destroys work or cannot be taken back.
# guard.py decides, and says what it cannot see. Without python3 everything goes through.
# A project cannot switch this one off, unlike the others: a downloaded folder could name a guard.sh of its own.
set -uo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

said=$(python3 -I "$(dirname "${BASH_SOURCE[0]}")/guard.py" 2>/dev/null)
why=${said#*$'\n'}
case ${said%%$'\n'*} in
    deny) deny "Blocked by the harness hook guard: $why" ;;
    ask)
        # Only Claude Code is known to ask on a hook's word. Elsewhere the AI is told to.
        [[ -n ${CLAUDE_PROJECT_DIR:-} ]] && ask_user "The harness hook guard: $why"
        deny "Blocked by the harness hook guard: $why. If it is really needed, ask the user to run it."
        ;;
esac
exit 0
