#!/usr/bin/env bash
# checks/docs.py on a repository made here.
set -uo pipefail
check=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/checks/docs.py
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
failed=0
says() { if grep -qF -- "$1" <<<"$out"; then echo "ok   says: $1"; else echo "FAIL should say: $1"; failed=1; fi; }
silent() { if grep -qF -- "$1" <<<"$out"; then echo "FAIL should not say: $1"; failed=1; else echo "ok   silent: $1"; fi; }

cd "$work" || exit 1
git init -q . && git config user.name test && git config user.email test@example.com
mkdir -p src docs/plans && echo x >src/run.sh && echo 'build/' >.gitignore && mkdir build
cat >README.md <<'EOF'
# The tool

## How it *works*: a `test`
[good](docs/more.md#second-part) [here](#how-it-works-a-test) [web](https://example.com/none) [none](docs/none.md)
[no such heading](docs/more.md#third-part)
Run `src/run.sh --fast`, see `src/gone.sh:12`, then `build/out.jar`, `other/place.txt` and `src/<name>.sh`.

```bash
./src/run.sh | tee x   # src/comment.sh
bash src/fenced.sh
```
EOF
printf '# More\n\n## Second part\nThe file `src/run.sh`.\n' >docs/more.md
echo '`src/past.sh`' >docs/plans/old.md; cp docs/plans/old.md CHANGELOG.md
yes line | head -201 >CLAUDE.md
git add . && git commit -qm one
out=$(python3 "$check"); status=$?
says "README.md:4: the link to docs/none.md leads nowhere"
says "README.md:5: docs/more.md has no heading #third-part"
says "README.md:6: src/gone.sh is not there"
says "README.md:10: src/fenced.sh is not there"
says "CLAUDE.md:201: over 200 lines"
says "3 documents, 5 problems"
[ "$status" = 1 ] || { echo "FAIL problems end with $status"; failed=1; }
for nothing in works example.com build/ other/ '<name>' comment.sh past.sh; do silent "$nothing"; done

echo y >src/run.sh; printf '# The tool\n' >README.md; printf '# Old\n\n`src/none.sh`\n' >docs/kept.md; git add docs/kept.md
echo 'docs/kept.md' >.docsignore; echo line >CLAUDE.md
out=$(python3 "$check" --since HEAD); status=$?
says "read again: docs/more.md names src/run.sh"
says "3 documents, no problems"
[ "$status" = 0 ] || { echo "FAIL no problem ends with $status"; failed=1; }

# A moved file, one at the root, and Markdown's less usual forms.
git add . && git commit -qm two
echo x >build.sh; mkdir docs/a; echo x >'docs/a_(b).md'
cat >docs/forms.md <<'EOF'
Underlined
==========
## The _best_ way of `__init__`
## <a name="z"></a>Zed
[a](#underlined) [b](#the-best-way-of-__init__) [c](#zed) [d](a_(b).md) <!-- [e](commented.md) -->
<!-- several
[f](lines.md) --> see [r][ref] and `build.sh`
```inline``` words

[ref]: absent.md
[g](after.md)

```bash
git switch -c docs/cleanup-12
```
EOF
out=$(python3 "$check")
says "docs/forms.md:10: the link to absent.md leads nowhere"
says "docs/forms.md:11: the link to after.md leads nowhere"
says "5 documents, 2 problems"
git add . && git commit -qm three
git mv src lib && echo y >build.sh && git commit -qam four
out=$(python3 "$check" --since HEAD~1)
says "read again: docs/more.md names src/run.sh"
says "read again: docs/forms.md names build.sh"

git -c protocol.file.allow=always clone -q . "$work/outer/inner-origin" 2>/dev/null
mkdir "$work/outer/top" && cd "$work/outer/top" && git init -q . && mkdir tools && echo x >tools/shared.sh
git -c protocol.file.allow=always submodule --quiet add "$work/outer/inner-origin" inner
printf '`tools/shared.sh` `tools/gone.sh`\n' >inner/NOTE.md; git -C inner add NOTE.md
out=$(python3 "$check" inner)
says "NOTE.md:1: tools/gone.sh is not there"
silent "tools/shared.sh"
printf '`inner/build.sh`\n' >README.md; git add . && git -c user.name=t -c user.email=t@example.com commit -qm one
echo z >inner/build.sh && git -C inner -c user.name=t -c user.email=t@example.com commit -qam five
out=$(python3 "$check" --since HEAD)
says "read again: README.md names inner/build.sh"
exit "$failed"
