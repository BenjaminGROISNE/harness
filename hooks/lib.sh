# shellcheck shell=bash
# Shared by the hooks. Claude Code and Codex send the same JSON on stdin and read the same JSON answer; opencode and Pi
# go through adapters/, which speak that JSON too.

# deny <reason>: refuses the tool call and hands the reason to the AI (exit 2 would show it as a hook error).
deny() {
    jq -n --arg why "$1" \
        '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "deny", permissionDecisionReason: $why}}'
    exit 0
}

# add_context <event> <text>: tells the AI something without refusing anything.
add_context() {
    jq -n --arg event "$1" --arg text "$2" '{hookSpecificOutput: {hookEventName: $event, additionalContext: $text}}'
    exit 0
}

# A project that already runs its own copy of a hook keeps it, and the shared one stays quiet.
project_has_own() {
    [[ -n ${CLAUDE_PROJECT_DIR:-} ]] && grep -qs "/hooks/$1" "$CLAUDE_PROJECT_DIR/.claude/settings.json"
}
