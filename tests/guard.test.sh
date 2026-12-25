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
real=$work/real; mkdir -p "$real/.git" "$real/sub"; ln -s "$HOME" "$real/home"; ln -s .env "$real/settings.txt"; echo made-up >"$real/.env"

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
# Read the way bash reads it.
run deny $'# don\'t worry\ncat .env'
run deny $'echo $\'it\\\'s\'; cat .env'
run deny 'echo a#b; cat .env'
run pass 'ls # cat .env'
run deny 'echo "<<EOF"; cat .env'
run deny $'cat <<EOF\n$(cat .env)\nEOF'
run deny $'cat <<EOF\nx\nEOF\ncat .env'
run deny $'bash <<\'EOF\'\ncat .env\nEOF'
run deny $'ssh me@192.0.2.1 <<\'EOF\'\ncat /srv/.env\nEOF'
run pass $'git commit -m "$(cat <<\'EOF\'\nit\'s (done: never cat .env\nEOF\n)"'
run deny $'git commit -m "$(cat <<\'EOF\'\nit\'s (done\nEOF\n)" && cat .env'
run deny 'X=`cat .env`'
run deny 'echo $(<.env)'
run deny 'diff <(sort .env) x'
run deny 'cat x 2>&1 | cat - .env'
run deny 'grep -e PASS .env'
run deny 'sed -n -e 1p .env'
run pass 'grep -e .env README.md'
run deny 'cat {.env,x}'
run deny 'cat .en*' "$real"
run deny 'cat ".env'
run deny 'timeout -k 1 5 cat .env'
run deny 'sudo -u root cat .env'
run deny 'env -u X FOO=1 cat .env'
run deny 'rtk read .env'
run deny 'eval cat .env'
run deny $'# a note \\\ncat .env'
run deny $'cat <<\'EOF\'\nx \\\nEOF\ncat .env'
run deny $'cat \\\n  .env'
run deny $'cat .e\\\nnv'
run deny $'cat <<EOF\n EOF\nx\nEOF\ncat .env'
run deny $'cat <<-EOF\n\tx\n\tEOF\ncat .env'
run deny $'((x = 1 << 2))\ncat .env'
run deny $'echo $((1 << 2))\ncat .env'
run deny 'X=$(case a in a) echo b;; esac; cat .env)'
run deny 'case a in a) cat .env;; esac'
run pass 'X=$(case a in (a) echo b;; b) ls;; esac) && ls'
run deny "cat {$(seq -s, 60),.env}"
run deny "cat {$(seq -s, 99)}{$(seq -s, 99)}"
run deny 'bash -cx "cat .env"'
run deny '2>/dev/null cat .env'
run deny 'sudo -nu root cat .env'
run deny 'sudo --user root cat .env'
run deny "$(printf '$(%.0s' {1..3000}) cat .env"
run deny 'docker exec app sh -c "cat /app/.env"'
is deny "$(ask "$real" Grep '{"pattern": "x", "glob": ".env"}')" "Grep with the glob .env"
is deny "$(ask "$real" Grep '{"pattern": "x", "glob": "**/.env*"}')" "Grep with the glob **/.env*"
is deny "$(ask "$real" Grep '{"pattern": "x", "glob": "*.{md,key}"}')" "Grep with the glob *.{md,key}"
is pass "$(ask "$real" Grep '{"pattern": ".env", "glob": "*.{md,json}"}')" "Grep for the text .env"
is pass "$(ask "$real" Grep '{"pattern": "x", "glob": "**/*"}')" "Grep with the glob **/*"
is pass "$(ask "$real" Grep '{"pattern": "x", "glob": "!*.key"}')" "Grep without *.key"
for name in secrets.json .env.production '*.p12' .netrc 'secret*' 'sec*' '.cred*' '*.cred*' 's*.json' '\\.env' '!*.md .env' '!x,.env' '*.md .env'; do
    is deny "$(ask "$real" Grep "{\"pattern\": \"x\", \"glob\": \"$name\"}")" "Grep with the glob $name"
done
run deny $'cat <<EOF\nEOF\r\nx\nEOF\ncat .env'
is pass "$(ask "$real" Grep '{"pattern": "x", "glob": "*.json"}')" "Grep with the glob *.json"
run deny 'X=$("case" x); cat .env'
run deny 'echo "$(env case)"; cat .env'
run deny 'echo "$(time case x in x) true;; esac; cat .env)"'
run deny $'cat <<EOF\r\nx\r\nEOF\r\ncat .env'
mkdir -p "$real/.claude"; echo '{"hooks":"$D/hooks/guard.sh"}' >"$real/.claude/settings.json"
is deny "$(CLAUDE_PROJECT_DIR=$real ask "$real" Read '{"file_path": ".env"}')" "a project cannot switch the guard off"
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
run deny 'git --git-dir x/.git --work-tree x push -f'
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
run deny 'rm -rf {target,../other}'
run deny 'rm -rf */../../other'
run deny 'find -L ~/Pictures -exec /bin/rm {} +'
run deny 'pushd .. && rm -r other'
run deny 'eval "rm -r ~/x"'
run pass 'rm -rf {target,build}'
run pass 'rm -rf target 2>/dev/null &> log'
run pass 'rm -rf target'
run pass "rm -rf $repo/target"
run pass 'rm -rf */target'
run pass 'cd sub && rm x ../y'
run pass 'rm -rf /tmp/x /var/tmp/y'
run pass 'rm -rf ~/.cache/x'
run pass 'find . -name "*.class" -delete'
run pass 'rm -rf "$UNKNOWN/x"'
run ask "ssh me@192.0.2.1 'rm -rf /srv/old'"
run pass "ssh me@192.0.2.1 'rm /srv/old.txt'"
run pass 'echo "unfinished'
run deny 'rm -r home/Documents' "$real"
run pass 'rm home' "$real"

# --- what destroys work, or cannot be taken back, needs a yes
for command in 'git reset --hard' 'git add x && git reset --hard HEAD~1' 'rtk git reset --hard' 'git clean -fd' \
    'git checkout -- a.txt' 'git checkout .' 'git checkout -f main' 'git switch --discard-changes main' 'git restore a.txt' \
    'git restore --staged --worktree a.txt' 'git stash drop' 'git stash clear' 'git branch -D x' 'git branch -df x' \
    'git worktree remove --force ../x' 'git push origin --delete x' 'git push origin :x' 'git filter-branch x' \
    'git reflog expire --all' 'git gc --prune=now' 'rm -rf .git' 'rm -rf *' 'docker compose down -v' \
    'docker volume rm db' 'docker system prune -af' 'psql -c "DROP TABLE users"' $'psql <<EOF\ndelete from users;\nEOF' \
    'sudo mkfs.ext4 /dev/sdb1' 'dd if=x.iso of=/dev/sdb' 'adb shell pm clear com.game' 'emulator -avd x -wipe-data' \
    'gh repo delete x' 'gh release create v1' 'gh api -X DELETE /repos/a/b' 'mvn -B deploy' 'npm publish' \
    'git submodule foreach git reset --hard' 'git switch -C main origin/main' 'git checkout -B x origin/x' \
    'git branch -f main HEAD~3' 'git clean -fdx' 'find . -type f -delete' 'mvn deploy:deploy-file' './gradlew :lib:publish' \
    'kubectl -n prod delete pod x' 'dropdb x' 'redis-cli flushall' 'mongosh --eval "db.dropDatabase()"' \
    'sluice release --sdk 1.2.0' 'terraform destroy' 'bash -c "git reset --hard"' 'X=$(git stash drop)'; do
    run ask "$command"
done
for command in 'git reset HEAD a.txt' 'git reset --soft HEAD~1' 'git clean -nd' 'git checkout main' 'git checkout -b x' \
    'git restore --staged a.txt' 'git stash' 'git stash pop' 'git branch -d x' 'git push origin x:x' 'git gc' \
    'git commit -m "git reset --hard"' 'docker compose down' 'docker rm x' 'psql -c "select 1"' \
    'psql -c "delete from users where id = 1"' 'dd if=/dev/zero of=x.img' 'gh release view v1' 'gh pr create' \
    'sluice release --help' 'npm publish --dry-run' 'kubectl delete pod x --dry-run=client' 'git submodule foreach git status' \
    'mvn -B package' 'npm install' 'sluice preview' 'adb shell pm list packages'; do
    run pass "$command"
done
run ask 'git checkout HEAD~1 sub' "$real"
run ask 'git checkout sub' "$real"
run pass 'git checkout -b sub' "$real"
run pass 'git checkout "$branch"' "$real"
run deny 'git reset --hard; cat .env'
is deny "$(unset CLAUDE_PROJECT_DIR; ask "$repo" Bash '{"command": "git reset --hard"}')" "an AI that cannot ask is refused"
HARNESS_ASKED=$work/asked run ask 'git reset --hard'
HARNESS_ASKED=$work/asked run ask 'npm publish'
HARNESS_ASKED=$work/asked run ask "ssh me@192.0.2.1 'git clean -fd'"
HARNESS_ASKED=$work/asked run pass 'git status'
is "git reset --hard false npm publish true ssh me@192.0.2.1 'git clean -fd' true" "$(jq -rs 'map("\(.command) \(.final)") | join(" ")' "$work/asked")" "what was asked is noted"

exit $fail
