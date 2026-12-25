"""Checks a repository's Markdown against the repository: what it names must be there, and rule files must stay short.

    python3 checks/docs.py [--since <commit>] [<repository>]

It reports links to a missing file or heading, files named in code that are gone, and rule files that are too long. With
--since it also lists the documents that name a file changed after that commit: read those, their words may be wrong now.
Records of the past (changelogs, plans, specs, releases) are left out, as is what a `.docsignore` at the root lists, one
glob a line. Web addresses are not visited: `lychee` does that. The exit code is 1 when something must be fixed.
"""
import argparse
import fnmatch
import os
import re
import subprocess
import sys

RULE_FILES = {"CLAUDE.md", "AGENTS.md", "GEMINI.md"}
RULE_LINES = 200   # read whole at the start of every session
RECORDS = re.compile(r"(^|/)(CHANGELOG[^/]*|[^/]*history[^/]*|(plans|specs|archive|releases|audits|adr|node_modules)/.*)$", re.IGNORECASE)
LINK = re.compile(r"!?\[(?:[^\]\\]|\\.)*\]\(\s*<?((?:[^()\s<>]|\([^()\s]*\))+)>?(?:\s+[\"'][^)]*)?\)")
DEFINITION = re.compile(r"\s{0,3}\[[^\]^][^\]]*\]:\s*<?([^\s>]+)>?\s*(?:[\"'(].*)?$")   # [name]: target
CODE = re.compile(r"(`+)(.+?)\1")
# A path as somebody would type it: no blank, no placeholder, no pattern.
PATH = re.compile(r"(?:\./)?[\w.@+-]+(?:/[\w.@+-]+)+/?")
WORD = re.compile(r"[\w.@+-]+")   # a file beside the document or at a root, only looked up among the changed ones
BRANCH = re.compile(r"\bgit\s+(switch|checkout|branch|merge|push|worktree)\b")   # what follows may be a branch
FENCE = re.compile(r"\s*(```+(?=[^`]*$)|~~~+)")


def git(folder, *args):
    done = subprocess.run(["git", "-C", folder, *args], check=False, capture_output=True, text=True,
                          errors="surrogateescape")
    if done.returncode:
        sys.exit(f"docs: {done.stderr.strip()}")
    return done.stdout


def names(folder, *args):
    return [name for name in git(folder, args[0], "-z", *args[1:]).split("\0") if name]


def slug(heading):
    """The anchor GitHub gives a heading."""
    parts = re.split(r"(`+.+?`+)", re.sub(r"!?\[([^\]]*)\]\([^)]*\)", r"\1", heading))
    for at in range(0, len(parts), 2):   # tags and emphasis count outside code only
        parts[at] = re.sub(r"(?<!\w)(__?)(?=\S)(.+?)\1(?!\w)", r"\2", re.sub(r"</?[a-zA-Z][^>]*>", "", parts[at]))
    return re.sub(r"[^\w\- ]", "", "".join(parts).strip().lower()).replace(" ", "-")


def changes(root, since):
    """The files changed after a commit, under their old and new names, those inside submodules too."""
    found = set()
    fields = names(root, "diff", "--no-renames", "--raw", "--no-abbrev", since)
    for about, name in zip(fields[::2], fields[1::2]):
        old_mode, _, old = about.lstrip(":").split()[:3]
        inner = os.path.join(root, name)
        if old_mode == "160000" and os.path.exists(os.path.join(inner, ".git")) and has(inner, old):
            found |= {f"{name}/{path}" for path in changes(inner, old)}
        else:
            found.add(name)
    return found


def has(folder, commit):
    return subprocess.run(["git", "-C", folder, "cat-file", "-e", commit], check=False,
                          stderr=subprocess.DEVNULL).returncode == 0


def ignored(path):
    """What a build makes is named rightly, and is not there before one."""
    folder = os.path.dirname(path)
    while not os.path.isdir(folder):   # the innermost one there is may be a submodule, with rules of its own
        folder = os.path.dirname(folder)
    return subprocess.run(["git", "-C", folder, "check-ignore", "-q", "--", path], check=False,
                          stderr=subprocess.DEVNULL).returncode == 0


class Document:
    def __init__(self, root, name):
        self.name = name
        self.folder = os.path.dirname(name)
        with open(os.path.join(root, name), encoding="utf-8", errors="replace") as file:
            self.lines = file.read().splitlines()
        self.anchors, self.links, self.paths, self.words = set(), [], [], set()
        self.headings = {}
        fence, comment, before = "", False, ""
        for number, line in enumerate(self.lines, 1):
            if comment:
                _, closed, line = line.partition("-->")
                comment = not closed
            if not fence:
                line = re.sub(r"<!--.*?-->", "", line)
                if "<!--" in CODE.sub("", line):
                    line, comment = line.split("<!--")[0], True
            mark = FENCE.match(line)
            if mark and (not fence or mark[1].startswith(fence)):
                fence = "" if fence else mark[1]
                continue
            if fence:
                self.name_files(number, line.split("#")[0])
                continue
            if heading := re.match(r"#{1,6}\s+(.*?)\s*#*$", line):
                self.add_heading(heading[1])
            elif re.match(r"\s{0,3}(=+|-+)\s*$", line) and re.match(r"\s{0,3}[^\s#>|-]", before):
                self.add_heading(before)   # underlined
            before = line
            self.anchors.update(re.findall(r"<a\s[^>]*(?:id|name)=\"([^\"]+)\"", line))
            for code in CODE.finditer(line):
                self.name_files(number, re.sub(r":\d+(-\d+)?$", "", code[2].strip()))   # path:line
            text = CODE.sub("", line)
            self.links += [(number, link) for link in LINK.findall(text) + DEFINITION.findall(text)]

    def add_heading(self, heading):
        anchor = slug(heading)
        count = self.headings[anchor] = self.headings.get(anchor, -1) + 1
        self.anchors.add(f"{anchor}-{count}" if count else anchor)

    def name_files(self, number, code):
        if BRANCH.search(code):
            return
        self.paths += [(number, word) for word in code.split() if PATH.fullmatch(word)]
        self.words.update(word for word in code.split() if WORD.fullmatch(word))


class Repository:
    def __init__(self, folder):
        self.root = git(folder, "rev-parse", "--show-toplevel").rstrip("\n")
        # A submodule's documents also name files of the repository that holds it.
        above = git(self.root, "rev-parse", "--show-superproject-working-tree").rstrip("\n")
        self.roots = [self.root, *[above] * bool(above)]
        skipped = []
        if os.path.isfile(os.path.join(self.root, ".docsignore")):
            with open(os.path.join(self.root, ".docsignore"), encoding="utf-8") as file:
                skipped = [line.strip() for line in file if line.strip() and not line.startswith("#")]
        self.documents = {}
        for name in names(self.root, "ls-files", "--cached", "--others", "--exclude-standard", "--", "*.md"):
            path = os.path.join(self.root, name)
            if (not RECORDS.search(name) and not any(fnmatch.fnmatch(name, glob) for glob in skipped)
                    and os.path.isfile(path) and not os.path.islink(path)):
                self.documents[name] = Document(self.root, name)

    def find(self, document, path):
        """Where a named path is, from the document's folder or a root; None when nothing is there."""
        for folder in self.places(document):
            found = os.path.normpath(os.path.join(folder, path))
            if os.path.lexists(found):
                return os.path.relpath(found, self.root)
        return None

    def places(self, document):
        return [os.path.join(self.root, document.folder), *self.roots]

    def gone(self, document, path):
        """Only a path whose first folder is there counts: any other is an example, or a file somewhere else."""
        first = path.removeprefix("./").split("/")[0]
        if self.find(document, path) or first in (".", ".."):
            return False
        holders = [folder for folder in self.places(document) if os.path.isdir(os.path.join(folder, first))]
        return bool(holders) and not any(ignored(os.path.join(folder, path)) for folder in holders)

    def problems(self, document):
        for number, link in document.links:
            target, _, anchor = link.partition("#")
            if re.match(r"[a-z][a-z0-9+.-]*:|//", target, re.IGNORECASE) or target.startswith("/"):
                continue
            found = self.find(document, target.replace("%20", " ")) if target else document.name
            if not found:
                yield number, f"the link to {target} leads nowhere"
            elif anchor and found in self.documents and anchor.lower() not in self.documents[found].anchors:
                yield number, f"{found} has no heading #{anchor}"
        for number, path in document.paths:
            if self.gone(document, path):
                yield number, f"{path} is not there"
        if os.path.basename(document.name) in RULE_FILES and len(document.lines) > RULE_LINES:
            yield len(document.lines), f"over {RULE_LINES} lines, and every session reads it whole: move detail elsewhere"

    def touched(self, since):
        """The documents to read again: each with the changed files it names, unless it changed too."""
        changed = changes(self.root, since)
        for document in self.documents.values():
            if document.name in changed:
                continue
            named = {path for _, path in document.paths} | document.words
            named |= {link.partition("#")[0].replace("%20", " ") for _, link in document.links if link[0] != "#"}
            # Compared by name, not looked up: a file that was moved or deleted is one of the changes.
            named = {os.path.relpath(os.path.join(folder, path), self.root)
                     for folder in self.places(document) for path in named}
            if about := sorted(changed & named):
                yield document.name, about


def main():
    parser = argparse.ArgumentParser(description="Checks a repository's Markdown against the repository.")
    parser.add_argument("--since", metavar="COMMIT", help="also list the documents that name a file changed since then")
    parser.add_argument("repository", nargs="?", default=".")
    given = parser.parse_args()
    repository = Repository(given.repository)
    count = 0
    for document in repository.documents.values():
        for number, problem in sorted(set(repository.problems(document))):
            print(f"{document.name}:{number}: {problem}")
            count += 1
    if given.since:
        for name, about in repository.touched(given.since):
            print(f"read again: {name} names {', '.join(about)}")
    print(f"docs: {len(repository.documents)} documents, {count or 'no'} problem{'s' * (count != 1)}")
    return bool(count)


if __name__ == "__main__":
    sys.exit(main())
