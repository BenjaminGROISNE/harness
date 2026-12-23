#!/usr/bin/env bash
# install.sh in a throwaway home folder: `bash tests/install.test.sh`. The real one is never touched.
set -uo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
home=$(mktemp -d); trap 'rm -rf "$home"' EXIT
export HOME=$home
unset CLAUDE_CONFIG_DIR CODEX_HOME XDG_CONFIG_HOME PI_CODING_AGENT_DIR
cd "$home" || exit 1
fail=0
is() { if [[ $1 == "$2" ]]; then echo "ok   $3"; else echo "FAIL $3: want '$1', got '$2'"; fail=1; fi; }
# Everything the AIs read, as one text: files by content, links by target. The date copies are not part of it.
state() {
    (cd "$home" && find .claude .codex .config .pi .agents \( -type f -o -type l \) \
        ! -name '*.bak-*' ! -path '.claude/plugins/*' ! -path '.claude/backups/*' ! -name '.claude.json*' | sort | while read -r f; do
        if [[ -L $f ]]; then echo "$f -> $(readlink "$f")"
        # Claude Code itself leaves these two entries behind, empty, when its last plugin goes.
        elif [[ $f == *.json ]]; then
            echo "$f $(jq -cS 'if .enabledPlugins == {} then del(.enabledPlugins) else . end
                | if .extraKnownMarketplaces == {} then del(.extraKnownMarketplaces) else . end' "$f")"
        else echo "$f $(cksum <"$f")"; fi
    done)
}
run() { "$here/install.sh" "$@" >"$home/out.txt" 2>&1 || { echo "FAIL install.sh $*"; cat "$home/out.txt"; fail=1; }; }

mkdir -p .claude .codex .config/opencode/plugins .pi/agent/extensions .agents/skills/test
echo '{"theme":"dark","hooks":{"Stop":[{"hooks":[{"type":"command","command":"mine"}]}]}}' >.claude/settings.json
echo '@RTK.md' >.codex/AGENTS.md
echo '{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"mine"}]}]}}' >.codex/hooks.json
echo 'my own skill' >.agents/skills/test/SKILL.md
before=$(state)

run --dry-run
is "$before" "$(state)" "a dry run changes nothing"
run --only rules
is 0 "$(find .agents/skills -type l | wc -l)" "--only rules links no skill"
is 1 "$(grep -c mine .codex/hooks.json)" "--only rules leaves the hooks"
run
is "# Working rules (shared harness)" "$(head -1 .claude/rules/harness.md)" "Claude reads the rules"
is "@RTK.md" "$(head -1 .codex/AGENTS.md)" "Codex keeps its own line"
is 1 "$(grep -c '^# Working rules' .codex/AGENTS.md)" "Codex has the rules once"
is 1 "$(grep -c '^# Working rules' .config/opencode/AGENTS.md)" "opencode has the rules"
is 1 "$(grep -c '^# Working rules' .pi/agent/AGENTS.md)" "Pi has the rules"
is "2 1" "$(jq -r '"\(.hooks.PreToolUse | length) \(.hooks.SessionStart | length)"' .codex/hooks.json)" "Codex has both hook lists"
is "my own skill" "$(cat .agents/skills/test/SKILL.md)" "a skill that is not ours stays"
is 1 "$(grep -c 'skipped' out.txt)" "and the installer says so"
is "name: handoff" "$(sed -n 2p .agents/skills/handoff/SKILL.md)" "the handoff skill is linked"
is "pass" "$(jq -n '{tool_input:{command:"ls"}}' | bash -c "$(jq -r '.hooks.PreToolUse[1].hooks[0].command' .codex/hooks.json)" && echo pass)" \
    "the command written for Codex runs"
if command -v claude >/dev/null; then
    is "true true" "$(jq -r '.enabledPlugins | "\(."harness@harness") \(."harness-hooks@harness")"' .claude/settings.json)" "both Claude plugins are on"
    is "mine" "$(jq -r '.hooks.Stop[0].hooks[0].command' .claude/settings.json)" "Claude's own hooks stay"
fi
once=$(state)
run
is "$once" "$(state)" "installing twice changes nothing"
is "" "$(grep -E 'write|install the|  link ' out.txt)" "and says nothing was written"
run --uninstall
after=$(state)
is "$before" "$after" "uninstalling restores everything"
[[ $before == "$after" ]] || diff <(echo "$before") <(echo "$after")
exit $fail
