#!/usr/bin/env bash
# PostToolUse(Bash), Claude Code only: after a command started in the background, a reminder to keep working.
set -uo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
project_has_own background-work.sh && exit 0

[[ $(jq -r '.tool_input.run_in_background // false') == true ]] || exit 0
add_context PostToolUse "A long command now runs in the background. Don't wait idle on it, and don't start a second copy: go on with what doesn't need its result. Stop only when nothing is left."
