#!/usr/bin/env bash
# The checks before a commit, tried in throwaway repositories.
set -uo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
export GIT_CONFIG_GLOBAL=$work/gitconfig GIT_CONFIG_NOSYSTEM=1
git config --global user.name Test; git config --global user.email test@example.com
git config --global init.defaultBranch main
failed=0

# Only what a test puts here is found, besides the system's own programs.
mkdir "$work/bin"
for tool in bash git python3 cat grep dirname chmod mkdir mv rm readlink env sleep node; do
    found=$(command -v "$tool") && ln -s "$found" "$work/bin/$tool"
done
tool() { printf '#!/usr/bin/env bash\n%s\n' "$2" >"$work/bin/$1"; chmod +x "$work/bin/$1"; }

repo() { rm -rf "$work/repo"; git init -q "$work/repo"; cd "$work/repo" || exit 1; bash "$here/checks/install.sh" >/dev/null; }
# try <passes|refused> <what the message holds> <name of the test>: commits what is staged.
try() {
    local out got=passes
    out=$(PATH=$work/bin git commit -m x 2>&1) || got=refused
    if [[ $got == "$1" && $out == *"$2"* ]]; then echo "ok   $3"; else echo "FAIL $3: $got: $out"; failed=1; fi
}

token=ghp_$(printf 'a%.0s' {1..36})   # put together here, so that this file passes its own check

repo; echo hello >a.txt; git add .
try passes "gitleaks is not installed" "a plain file passes, and the missing scanner is named"
echo "key=$token" >b.txt; git add .
try refused "b.txt: a line looks like a login" "a token is refused"
out=$(PATH=$work/bin git commit -m x 2>&1); [[ $out != *"$token"* ]] && echo "ok   the token is not printed" || { echo "FAIL token printed"; failed=1; }
repo; printf 'a\0key=%s\n' "$token" >b.bin; git add .; try refused "b.bin: a line looks like a login" "a token in a binary file is refused"
tool gitleaks 'sleep 5'
repo; echo "key=$token" >b.txt; git add .
HARNESS_CHECK_SECONDS=1 try refused "b.txt: a line looks like a login" "a token is refused when gitleaks is too slow"
rm "$work/bin/gitleaks"
repo; echo A=1 >.env; git add -f .env; try refused ".env: a file with this name" ".env is refused"
repo; echo A= >.env.example; git add .; try passes "" ".env.example passes"
repo; printf 'a\n<<<<<<< HEAD\nb\n=======\nc\n>>>>>>> x\n' >a.txt; git add .
try refused "conflict marker" "a conflict marker is refused"
repo; printf 'Title\n=======\n' >a.md; git add .; try passes "" "an underlined title passes"
repo; echo x >"-a b.sh"; git add .; try passes "shellcheck is not installed: 1" "a missing linter is named"

tool shellcheck 'echo "seen $*"; exit 1'
repo; echo x >"-a b.sh"; echo y >c.txt; git add .; try refused "seen -S warning ./-a b.sh" "a linter's refusal stops the commit"
tool shellcheck 'exit 0'
echo more >>"-a b.sh"; try passes "more changes than the staged ones" "a half staged file is named"
tool shellcheck 'sleep 5'
repo; echo x >a.sh; git add .; HARNESS_CHECK_SECONDS=1 try passes "stopped after 1 s" "a slow linter lets the commit through"
rm "$work/bin/shellcheck"

# A workspace: the tools are at the root, the file in a package that has its own package.json.
node() {
    repo; mkdir -p node_modules/.bin packages/web/src; echo node_modules >.gitignore
    echo '{"devDependencies": {"prettier": "1", "eslint": "1"}, "scripts": {"lint": "eslint --max-warnings=0 ."}}' >package.json
    echo '{"name": "web"}' >packages/web/package.json; echo x >packages/web/src/a.ts; echo >eslint.config.js
    printf '#!/usr/bin/env bash\necho "prettier $*"; exit %s\n' "$1" >node_modules/.bin/prettier
    printf '#!/usr/bin/env bash\necho "eslint $*"; exit %s\n' "$2" >node_modules/.bin/eslint
    chmod +x node_modules/.bin/*; git add .
}
node 0 0; try passes "" "a clean workspace passes"
node 1 0; try refused "prettier --check --ignore-unknown" "prettier's refusal stops the commit"
node 0 1; try refused "eslint --max-warnings=0 --no-warn-ignored ./eslint.config.js ./packages/web/src/a.ts" "eslint gets the project's own strictness"
node 1 1; echo '{}' >package.json; git add .; try passes "" "tools the project does not name are not run"

# The hook that was there.
rm -rf "$work/repo"; git init -q "$work/repo"; cd "$work/repo" || exit 1
printf '#!/bin/sh\necho "own hook"; exit 1\n' >.git/hooks/pre-commit; chmod +x .git/hooks/pre-commit
before=$(cat .git/hooks/pre-commit)
bash "$here/checks/install.sh" >/dev/null; bash "$here/checks/install.sh" >/dev/null
echo x >a.txt; git add .; try refused "own hook" "the earlier hook runs first and can refuse"
bash "$here/checks/install.sh" --uninstall >/dev/null
[[ $(cat .git/hooks/pre-commit) == "$before" && ! -e .git/hooks/pre-commit.own ]] && echo "ok   uninstalling brings the earlier hook back" || { echo "FAIL uninstall"; failed=1; }

repo; git config core.hooksPath .husky
bash "$here/checks/install.sh" >/dev/null 2>&1 && { echo "FAIL a repository with its own hooks folder"; failed=1; } || echo "ok   a repository with its own hooks folder is left alone"

exit "$failed"
