#!/usr/bin/env bash
# Installs the harness for every AI found on this computer: Claude Code, Codex, opencode and Pi.
#   ./install.sh [--dry-run] [--uninstall] [--only rules,skills,hooks]
# Run it again after a `git pull`: it changes only what differs. A file it changes is copied first (<file>.bak-<date>).
set -euo pipefail

here=$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)
claude_dir=${CLAUDE_CONFIG_DIR:-$HOME/.claude}
codex_dir=${CODEX_HOME:-$HOME/.codex}
opencode_dir=${XDG_CONFIG_HOME:-$HOME/.config}/opencode
pi_dir=${PI_CODING_AGENT_DIR:-$HOME/.pi/agent}
shared_skills=$HOME/.agents/skills
begin='<!-- harness:begin (written by install.sh; edit rules.md in the harness instead) -->'
end='<!-- harness:end -->'

dry=false install=true parts=rules,skills,hooks
while (( $# )); do
    case $1 in
        --dry-run) dry=true ;;
        --uninstall) install=false ;;
        --only) parts=${2:?--only needs rules, skills or hooks}; shift ;;
        -h | --help) sed -n '2,4s/^# *//p' "$0"; exit 0 ;;
        *) echo "Unknown option: $1" >&2; exit 2 ;;
    esac
    shift
done
for part in ${parts//,/ }; do
    [[ $part =~ ^(rules|skills|hooks)$ ]] || { echo "Unknown part: $part (rules, skills, hooks)" >&2; exit 2; }
done
command -v jq >/dev/null || { echo "jq is needed: install it first." >&2; exit 1; }

wants() { [[ ,$parts, == *",$1,"* ]]; }
say() { if $dry; then echo "  would $*"; else echo "  $*"; fi; }

# put <file>: writes stdin into the file if that changes it. Empty content removes the file.
put() {
    local file=$1 new
    new=$(cat; printf x); new=${new%x}
    [[ -e $file || -n $new ]] || return 0
    [[ -f $file ]] && printf %s "$new" | cmp -s - "$file" && return 0
    if [[ -z $new ]]; then say "remove $file"; else say "write $file"; fi
    $dry && return 0
    if [[ -f $file ]]; then
        local copy
        copy=$file.bak-$(date +%F)
        [[ -e $copy ]] || cp -aL "$file" "$copy"
    fi
    if [[ -z $new ]]; then rm -- "$file"; return 0; fi
    mkdir -p "$(dirname "$file")"
    printf %s "$new" >"$file"   # written in place: a file that is a link stays one
}

# link <file in the harness> <link>: never replaces something the harness did not make.
link() {
    [[ -L $2 && $(readlink "$2") == "$1" ]] && return 0
    if [[ -e $2 || -L $2 ]]; then echo "  skipped $2: something else is there"; return 0; fi
    say "link $2"
    $dry || { mkdir -p "$(dirname "$2")"; ln -s "$1" "$2"; }
}

unlink_ours() {
    [[ -L $1 && $(readlink "$1") == "$here/"* ]] || return 0
    say "remove $1"
    $dry || rm -- "$1"
}

place() { if $install; then link "$1" "$2"; else unlink_ours "$2"; fi; }

# The file without the harness block. A block with no end is left alone rather than cut to the end of the file.
without_block() {
    [[ -f $1 ]] || return 0
    if grep -qxF "$begin" "$1" && grep -qxF "$end" "$1"; then
        awk -v b="$begin" -v e="$end" '$0 == b { skip = 1 } !skip { print } $0 == e { skip = 0 }' "$1"
    else
        cat "$1"
    fi
}

rules_block() { # $1: an AGENTS.md
    {
        without_block "$1"
        if $install; then
            [[ -s $1 && -n $(tail -c1 "$1") ]] && echo
            printf '%s\n' "$begin"; cat "$here/rules.md"; printf '%s\n' "$end"
        fi
    } | put "$1"
}

codex_hooks() {
    local file=$codex_dir/hooks.json
    [[ -f $file ]] || $install || return 0
    { if [[ -s $file ]]; then cat "$file"; else echo '{}'; fi; } | jq --arg dir "$here/hooks" --argjson add "$install" '
        def ours: any(.hooks[]?; (.command // "") | contains($dir + "/"));
        def run($script): {type: "command", command: ("bash " + ($dir + "/" + $script | @sh)), timeout: 10};
        .hooks = ((.hooks // {}) | with_entries(.value |= map(select(ours | not)) | select(.value != [])))
        | if $add then
            .hooks.PreToolUse += [{matcher: "Bash", hooks: [run("guard.sh"), run("no-inplace-edit.sh"), run("read-range-hint.sh")]}]
            | .hooks.SessionStart += [{matcher: "startup|clear", hooks: [run("handoff-load.sh")]}]
          else . end
        | if . == {hooks: {}} then empty else . end' | put "$file"
}

claude_plugin() { # $1: plugin name. A plugin keeps its skills apart from a project skill of the same name.
    local settings=$claude_dir/settings.json on=false
    [[ -f $settings ]] && on=$(jq --arg p "$1@harness" '.enabledPlugins // {} | has($p)' "$settings")
    [[ $on == "$install" ]] && return 0
    if $install; then say "install the Claude Code plugin $1"; else say "remove the Claude Code plugin $1"; fi
    $dry && return 0
    [[ ! -f $settings || -e $settings.bak-$(date +%F) ]] || cp -aL "$settings" "$settings.bak-$(date +%F)"
    if $install; then
        claude plugin marketplace list --json | jq -e 'any(.[]; .name == "harness")' >/dev/null \
            || claude plugin marketplace add "$here" >/dev/null
        claude plugin install "$1@harness" >/dev/null
    else
        claude plugin uninstall "$1@harness" >/dev/null
    fi
}

if command -v claude >/dev/null && [[ -d $claude_dir ]]; then
    echo "Claude Code"
    if wants rules; then place "$here/rules.md" "$claude_dir/rules/harness.md"; fi
    if wants skills; then claude_plugin harness; fi
    if wants hooks; then claude_plugin harness-hooks; fi
    if ! $install && ! $dry && ! jq -e '.enabledPlugins // {} | keys | any(endswith("@harness"))' \
        "$claude_dir/settings.json" >/dev/null 2>&1; then
        claude plugin marketplace remove harness >/dev/null 2>&1 || true
    fi
fi

others=false
if [[ -d $codex_dir ]]; then
    echo "Codex"; others=true
    if wants rules; then
        rules_block "$codex_dir/AGENTS.md"
        [[ ! -s $codex_dir/AGENTS.override.md ]] || echo "  note: AGENTS.override.md hides AGENTS.md, and the rules with it"
    fi
    if wants hooks; then codex_hooks; $install && echo "  note: Codex asks you to trust new hooks at its next start"; fi
fi
if [[ -d $opencode_dir ]]; then
    echo "opencode"; others=true
    if wants rules; then rules_block "$opencode_dir/AGENTS.md"; fi
    if wants hooks; then place "$here/adapters/opencode.js" "$opencode_dir/plugins/harness.js"; fi
fi
if [[ -d $pi_dir ]]; then
    echo "Pi"; others=true
    if wants rules; then rules_block "$pi_dir/AGENTS.md"; fi
    if wants hooks; then place "$here/adapters/pi.js" "$pi_dir/extensions/harness.js"; fi
fi
if wants skills && { $others || ! $install; }; then
    echo "Skills for Codex, opencode and Pi"
    for old in "$shared_skills"/*; do [[ -e $old ]] || unlink_ours "$old"; done   # a skill the harness dropped
    for skill in "$here"/skills/*/; do
        skill=${skill%/}
        place "$skill" "$shared_skills/${skill##*/}"
    done
fi
echo "Done."
