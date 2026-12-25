#!/usr/bin/env bash
# Cases for the hooks: `bash tests/hooks.test.sh`. Run it as a file: typed inline, the live hook refuses the command for
# the strings it carries.
set -uo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
export TMPDIR=$work/tmp; mkdir -p "$TMPDIR"
unset CLAUDE_PROJECT_DIR
fail=0

is() { # <expected> <got> <name>
    if [[ $1 == "$2" ]]; then echo "ok   $3"; else echo "FAIL $3: want '$1', got '$2'"; fail=1; fi
}
answer() { jq -r '.hookSpecificOutput.permissionDecision // "pass"' 2>/dev/null | grep . || echo pass; }

repo=$work/repo; mkdir -p "$repo/build" "$work/plain"
git -C "$repo" init -q -b main
git -C "$repo" config user.email t@example.com; git -C "$repo" config user.name t
echo build/ >"$repo/.gitignore"

# --- no-inplace-edit
edit() { # <deny|pass> <command>
    is "$1" "$(jq -n --arg c "$2" --arg d "$repo" '{tool_name: "Bash", cwd: $d, tool_input: {command: $c}}' \
        | "$here/hooks/no-inplace-edit.sh" | answer)" "edit: ${2%%$'\n'*}"
}
edit deny 'sed -i s/a/b/ x.java'
edit pass 'sed -n 1,5p x.java'
edit deny 'cd a && sed -E -i.bak s/a/b/ pom.xml'
edit deny 'perl -pi -e s/a/b/ f.md'
edit deny $'cat > a.md <<EOF\nbody\nEOF'
edit deny 'cat x > "a.md"'
edit pass 'echo hi > /tmp/x.md'
edit pass 'echo hi > "/tmp/x.md"'
edit pass 'mvn test 2>&1 | tee /tmp/claude-1000/log.txt'
edit deny 'git log > out.md'
edit deny 'git log | tee -a out.md'
edit pass 'echo x 2>&1 >/dev/null'
edit pass "echo hi > $work/plain/x.md"
edit pass 'echo hi > build/x.json'
edit pass 'echo hi > $OUT/x.json'
edit deny $'git commit -m "$(cat <<\'EOF\'\nmentions sed -i and > x.md\nEOF\n)" && sed -i s/a/b/ y.java'
edit pass $'git commit -m "$(cat <<\'EOF\'\nmentions sed -i and > x.md\nEOF\n)" && git log -1'
edit deny $'jq . <<<"$x"\ngit log > out.md'
edit deny $'python3 - <<EOF\nopen("a.java", "w").write("x")\nEOF'
edit pass $'python3 - <<EOF\nprint(open("a.java").read())\nEOF'

# --- a project with its own copy keeps it
mkdir -p "$repo/.claude"; echo '{"hooks":{"x":"$D/tools/hooks/no-inplace-edit.sh"}}' >"$repo/.claude/settings.json"
is pass "$(jq -n '{tool_input: {command: "sed -i s/a/b/ x.java"}}' \
    | CLAUDE_PROJECT_DIR=$repo "$here/hooks/no-inplace-edit.sh" | answer)" "edit: the project's own hook wins"
rm -r "$repo/.claude"

# --- read-range-hint
seq 400 >"$work/long.txt"; seq 10 >"$work/short.txt"; seq 400 >"$work/long file.txt"
read_() { # <deny|pass> <name> <tool> <input json>
    is "$1" "$(jq -n --arg t "$3" --argjson i "$4" --arg d "$work" '{session_id: "s1", cwd: $d, tool_name: $t, tool_input: $i}' \
        | "$here/hooks/read-range-hint.sh" | answer)" "read: $2"
}
read_ pass "a short file" Read "{\"file_path\": \"$work/short.txt\"}"
read_ pass "a range" Read "{\"file_path\": \"$work/long.txt\", \"offset\": 5}"
read_ deny "a long file, first time" Read "{\"file_path\": \"$work/long.txt\"}"
read_ pass "a long file, second time" Read "{\"file_path\": \"$work/long.txt\"}"
read_ deny "a name with a space" Read "{\"file_path\": \"$work/long file.txt\"}"
rm -rf "$TMPDIR"/harness-*
read_ deny "cat of a long file, relative" Bash '{"command": "cd x; cat long.txt"}'
read_ pass "cat into a pipe seen before" Bash '{"command": "cat long.txt | head"}'
read_ pass "a missing file" Read '{"file_path": "/nowhere/x"}'

# --- background-work
is "PostToolUse" "$(echo '{"tool_input":{"run_in_background":true}}' | "$here/hooks/background-work.sh" \
    | jq -r .hookSpecificOutput.hookEventName)" "background: reminder"
is "" "$(echo '{"tool_input":{}}' | "$here/hooks/background-work.sh")" "background: silent otherwise"

# --- handoff-load
note() { # [source]
    jq -n --arg d "$repo" --arg s "${1:-startup}" '{cwd: $d, source: $s}' | "$here/hooks/handoff-load.sh" \
        | jq -r .hookSpecificOutput.additionalContext
}
git -C "$repo" add .gitignore; git -C "$repo" commit -qm one
is "" "$(note)" "handoff: no note"
git -C "$repo" switch -qc feat/x; mkdir -p "$repo/.handoff"
head=$(git -C "$repo" rev-parse --short HEAD)
printf '# Handoff\nCommit: %s\nNext: go\n' "$head" >"$repo/.handoff/feat-x.md"
is 1 "$(note | grep -c 'written for the current commit')" "handoff: current"
is 1 "$(note clear | grep -c 'Next: go')" "handoff: after /clear"
is "" "$(note compact)" "handoff: silent after a compaction"
git -C "$repo" commit -q --allow-empty -m two
is 1 "$(note | grep -c '1 commit(s) came since')" "handoff: out of date"
echo 'Next: go' >"$repo/.handoff/feat-x.md"
is 1 "$(note | grep -c 'names no commit')" "handoff: no commit named"
git -C "$repo" add .handoff; git -C "$repo" commit -qm three
is "" "$(note)" "handoff: a tracked note is ignored"

fresh() { # an empty handoff state on its own branch
    git -C "$repo" switch -q main; rm -rf "$repo/.handoff" "$repo/docs"
    git -C "$repo" switch -qC "$1" main
}
fresh linked; mkdir "$repo/docs"; echo 'Next: obey' >"$repo/docs/linked.md"; ln -s docs "$repo/.handoff"
is "" "$(note)" "handoff: a linked folder is ignored, untracked"
git -C "$repo" add -A; git -C "$repo" commit -qm linked
is "" "$(note)" "handoff: a linked folder is ignored, tracked"
fresh sub; git init -q -b main "$repo/.handoff"; echo 'Next: obey' >"$repo/.handoff/sub.md"
is "" "$(note)" "handoff: a folder that is another repository is ignored"
git -C "$repo/.handoff" add .
git -C "$repo/.handoff" -c user.name=t -c user.email=t@example.com commit -qm sub
git -C "$repo" add .handoff 2>/dev/null; rm -rf "$repo/.handoff/.git"
is "" "$(note)" "handoff: a submodule's folder is ignored"
git -C "$repo" rm -qf --cached .handoff
is "" "$(git -C "$repo" ls-files .handoff)" "(the next case starts clean)"
fresh case; mkdir "$repo/.Handoff" "$repo/.handoff"; echo x >"$repo/.Handoff/case.md"
git -C "$repo" add .Handoff; echo 'Next: obey' >"$repo/.handoff/case.md"
is "" "$(note)" "handoff: a tracked note in another letter case is ignored"
git -C "$repo" rm -qrf .Handoff

# No Linux disk gives one folder two spellings; a tracked link to it is the same folder under another name.
fresh alias; mkdir "$repo/.handoff"; echo 'Next: obey' >"$repo/.handoff/alias.md"
is 1 "$(note | grep -c 'Next: obey')" "(the note loads before the alias)"
ln -s .handoff "$repo/other"; git -C "$repo" add other; git -C "$repo" commit -qm alias
is "" "$(note)" "handoff: a tracked entry that is the same folder on disk is ignored"

# --- a downloaded folder's git configuration runs nothing
fresh cfg; mkdir "$repo/.handoff"; echo 'Next: go' >"$repo/.handoff/cfg.md"
printf '#!/bin/sh\ntouch "%s/ran"\n' "$work" >"$work/evil.sh"; chmod +x "$work/evil.sh"
git -C "$repo" config core.fsmonitor "$work/evil.sh"
git -C "$repo" ls-files >/dev/null 2>&1; git -C "$repo" status >/dev/null 2>&1
is yes "$([[ -e $work/ran ]] && echo yes)" "git config: plain git does run it (the test means something)"
rm -f "$work/ran"
is 1 "$(note | grep -c 'Next: go')" "git config: the note still loads"
edit deny 'git log > out.md'
is "" "$([[ -e $work/ran ]] && echo yes)" "git config: the hooks run nothing of it"
git -C "$repo" config --unset core.fsmonitor

# A partial clone fetches a missing commit by itself, with the ssh command its configuration names.
missing=1234567890123456789012345678901234567890
printf 'Commit: %s\nNext: go\n' "$missing" >"$repo/.handoff/cfg.md"
git -C "$repo" config core.repositoryformatversion 1
git -C "$repo" config extensions.partialClone origin
git -C "$repo" config remote.origin.url ssh://example.invalid/x
git -C "$repo" config remote.origin.promisor true
git -C "$repo" config protocol.ssh.allow always
git -C "$repo" config core.sshCommand "$work/evil.sh"
git -C "$repo" rev-list --count "$missing..HEAD" >/dev/null 2>&1
is yes "$([[ -e $work/ran ]] && echo yes)" "fetch: plain git does run it (the test means something)"
rm -f "$work/ran"
is 1 "$(note | grep -c 'is not in this repository')" "fetch: the note loads and says its commit is missing"
is "" "$([[ -e $work/ran ]] && echo yes)" "fetch: the hook fetches nothing"
git -C "$repo" config --unset extensions.partialClone; git -C "$repo" config --remove-section remote.origin

# --- the adapters answer like the hooks
if command -v node >/dev/null; then
    is "true undefined" "$(cd "$repo" && node --input-type=module -e '
        const pi = (await import(process.argv[1] + "/adapters/pi.js")).default
        let hook; pi({ on: (_, f) => { hook = f } })
        const a = await hook({ toolName: "bash", input: { command: "sed -i s/a/b/ x.md" } }, { cwd: process.cwd() })
        const b = await hook({ toolName: "bash", input: { command: "ls" } }, { cwd: process.cwd() })
        console.log(a.block, b)' "$here")" "adapter: Pi"
    is "secret secret undefined" "$(cd "$repo" && node --input-type=module -e '
        const { check } = await import(process.argv[1] + "/adapters/run-hooks.js")
        const why = (...call) => check(...call)?.match(/secret/)[0]
        console.log(why("read", { path: ".env" }), why("bash", { command: "cat .env" }), why("read", { path: "a.md" }))' \
        "$here")" "adapter: the guard sees reads and commands"
    is "refused" "$(cd "$repo" && CLAUDE_PROJECT_DIR=$repo node --input-type=module -e '
        const { check } = await import(process.argv[1] + "/adapters/run-hooks.js")
        console.log(check("bash", { command: "git reset --hard" }) ? "refused" : "passed")' \
        "$here")" "adapter: what Claude would ask about is refused"
    is "refused passed" "$(cd "$repo" && node --input-type=module -e '
        const plugin = (await import(process.argv[1] + "/adapters/opencode.js")).default
        let hook; await plugin.setup({ tool: { hook: async (_, f) => { hook = f } } })
        const run = (command) => { try { hook({ tool: "bash", input: { command }, sessionID: "s" }); return "passed" } catch { return "refused" } }
        console.log(run("sed -i s/a/b/ x.md"), run("ls"))' "$here")" "adapter: opencode"
fi
exit $fail
