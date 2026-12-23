#!/usr/bin/env bash
# Cases for hooks/guard.sh: `bash tests/guard.test.sh`. The commands are only read by the hook, never run.
# shellcheck disable=SC2016,SC2088  # the $ and ~ are text for the hook
set -uo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
unset CLAUDE_PROJECT_DIR
fail=0

# Outside the temporary folder, where everything may be deleted; the paths need not exist.
repo=$HOME/no-such-folder/repo
real=$work/real; mkdir -p "$real/.git" "$real/sub"; ln -s "$HOME" "$real/home"; ln -s .env "$real/settings.txt"

ask() { # <folder> <tool> <input json>
    jq -n --arg d "$1" --arg t "$2" --argjson i "$3" '{cwd: $d, tool_name: $t, tool_input: $i}' | "$here/hooks/guard.sh" \
        | jq -r '.hookSpecificOutput.permissionDecision // "pass"' | grep . || echo pass
}
is() { if [[ $1 == "$2" ]]; then echo "ok   $1 $3"; else echo "FAIL want $1, got $2: $3"; fail=1; fi; }
run() { is "$1" "$(CLAUDE_PROJECT_DIR=${3:-$repo} ask "${3:-$repo}" Bash "$(jq -n --arg c "$2" '{command: $c}')")" "${2//$'\n'/ | }"; }
read_() { is "$1" "$(ask "$real" "${3:-Read}" "$(jq -n --arg p "$2" '{file_path: $p}')")" "read $2"; }

# --- secrets
run deny 'cat .env'
run deny 'cat stacks/immich/.env | head -3'
run deny 'grep PASSWORD .env.production'
run deny 'cd stacks && sudo cat ./x/.env'
run deny 'rtk proxy cat .env'
run deny 'head -c 20 ~/.ssh/id_ed25519'
run deny 'jq . ~/.codex/auth.json'
run deny 'X=$(cat .env)'
run deny 'echo "token: $(cat .env)"'
run deny 'base64 < server.key'
run deny 'bash -c "cat .env"'
run deny "ssh -i ~/.ssh/id_ed25519 me@192.0.2.1 'sudo cat /srv/app/.env'"
run deny 'docker exec app cat /app/.env'
run deny 'cat config/secrets.json'
run deny 'for f in a; do cat .env; done'
run pass 'cat .env.example'
run pass 'cat ~/.ssh/id_ed25519.pub'
run pass 'jq .env package.json'
run pass 'grep -n .env README.md'
run pass 'ls -la .env && stat -c %a .env && test -f .env'
run pass 'chmod 600 .env'
run pass 'ssh -i ~/.ssh/id_ed25519 me@192.0.2.1 uptime'
run pass 'docker compose --env-file .env up -d'
run pass $'git commit -F - <<\'EOF\'\nit no longer runs cat .env\ngit push --force\nEOF'
run pass 'git commit -m "docs: never cat .env, nor rm -rf ~/x"'
read_ deny .env
read_ deny "$real/sub/server.key"
read_ deny settings.txt
read_ deny .env Grep
read_ pass README.md
read_ pass .env.sample

# --- force push
run deny 'git push --force'
run deny 'git push -f origin main'
run deny 'git -C sub push --force-with-lease'
run deny 'git push origin +main'
run deny 'git push -uf origin x'
run deny 'git status && git push --mirror'
run pass 'git push'
run pass 'git push -u origin feat/x'
run pass 'git push --follow-tags'
run pass 'git fetch --force'
run pass 'git log --grep push -f'

# --- deleting outside the project
run deny 'rm -rf ~/Documents'
run deny 'rm -rf "$HOME/Documents"'
run deny 'rm -rf /'
run deny 'rm -rf ~'
run deny 'rm -rf ..'
run deny 'rm -rf ../other'
run deny 'rm -rf .'
run deny 'rm ../other/*.txt'
run deny 'cd .. && rm -r other'
run deny 'cd ~ && rm -rf *'
run deny 'sudo rmdir /srv/x'
run deny 'find ~/Pictures -name "*.jpg" -delete'
run deny 'find .. -exec rm {} \;'
run deny 'ls; true || rm -r /etc/x'
run pass 'rm -rf target'
run pass "rm -rf $repo/target"
run pass 'rm -rf */target'
run pass 'cd sub && rm x ../y'
run pass 'rm -rf /tmp/x /var/tmp/y'
run pass 'rm -rf ~/.cache/x'
run pass 'find . -name "*.class" -delete'
run pass 'rm -rf "$UNKNOWN/x"'
run pass "ssh me@192.0.2.1 'rm -rf /srv/old'"
run pass 'echo "unfinished'
run deny 'rm -r home/Documents' "$real"
run pass 'rm home' "$real"

exit $fail
