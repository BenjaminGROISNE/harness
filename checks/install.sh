#!/usr/bin/env bash
# Puts the checks before each commit in one repository, or takes them out.
#   checks/install.sh [--uninstall] [<repository>]
# It writes only in the repository's .git folder. A pre-commit hook that is already there is kept, and runs first.
set -euo pipefail

here=$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)
install=true
if [[ ${1:-} == --uninstall ]]; then install=false; shift; fi
cd "${1:-.}"

mark='# Written by the harness (checks/install.sh).'
if [[ -n $(git config core.hooksPath || true) ]]; then
    echo "This repository runs its hooks from $(git config core.hooksPath): add this line there instead:" >&2
    echo "  python3 '$here/pre_commit.py'" >&2
    exit 1
fi
hooks=$(git rev-parse --path-format=absolute --git-common-dir)/hooks
hook=$hooks/pre-commit own=$hooks/pre-commit.own

ours() { grep -qxF "$mark" "$hook" 2>/dev/null; }

if ! $install; then
    ours || { echo "Not installed here."; exit 0; }
    if [[ -e $own ]]; then mv -- "$own" "$hook"; echo "Removed; the earlier hook is back."; else rm -- "$hook"; echo "Removed."; fi
    exit 0
fi

if [[ -e $hook || -L $hook ]] && ! ours; then
    [[ ! -e $own ]] || { echo "Both $hook and $own exist: look at them first." >&2; exit 1; }
    mv -- "$hook" "$own"
    echo "The hook that was there runs first, from $own."
fi
mkdir -p "$hooks"
# A script, not a link: a link to a harness that has moved would switch every check off without a word.
cat >"$hook" <<EOF
#!/usr/bin/env bash
$mark
own="\$(dirname "\$0")/pre-commit.own"
if [[ -x \$own ]]; then "\$own" "\$@" || exit; fi
checks=$(printf %q "$here/pre_commit.py")
if [[ ! -f \$checks ]] || ! command -v python3 >/dev/null; then
    echo "pre-commit: the harness's checks did not run: \$checks or python3 is missing" >&2
    exit 0
fi
exec python3 "\$checks"
EOF
chmod +x "$hook"
echo "Installed in $hook."
