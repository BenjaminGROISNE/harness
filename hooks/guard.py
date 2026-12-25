"""Decides for guard.sh whether a tool call must be refused, or needs the user's yes: prints "deny" or "ask" and, on the
next line, the reason; or nothing.

Three things are refused: printing a file that holds secrets, a force push, and deleting outside the project. A command
that destroys work, or does what cannot be taken back, needs a yes (risk). The command is read, never run. What its text
does not say goes through: a path in a variable, what a script or a program does inside, a search through a whole folder
that happens to hold a secret file.

HARNESS_ASKED may name a file: each command that needs a yes is added to it as a line of JSON, for a program that runs
the AI and answers its permission requests. "final" is true for what only the user may allow.
"""
import fnmatch
import glob
import json
import os
import re
import sys
import tempfile
import time

HOME = os.path.expanduser("~")
SECRET_NAME = re.compile(
    r"\.env(\.(?!(example|sample|template|dist|defaults)$).+)?|.+\.(key|p12|pfx|jks|keystore)|id_(rsa|dsa|ecdsa|ed25519)(_sk)?"
    r"|\.netrc|\.pgpass|\.git-credentials|\.credentials\.json|secrets?\.(json|ya?ml|toml|properties)")
SECRET_PATH = re.compile(r"/(\.codex|\.pi/agent)/auth\.json$|/\.aws/credentials$|/\.config/gh/hosts\.yml$")
# `read` is rtk's own cat; the shell's `read` takes no file name.
PRINTERS = set("cat bat tac nl head tail less more cut sort uniq base64 xxd od hexdump strings diff cmp read".split())
# Their first plain argument is a pattern or a program: `jq .env package.json` reads no secret.
PATTERN_FIRST = set("grep egrep fgrep rg ugrep sed awk gawk jq yq".split())
DELETERS = {"rm", "rmdir", "unlink", "shred"}
SHELLS = {"bash", "sh", "zsh", "dash", "ksh"}
# Words that come before the real command, each with its options that take a value.
WRAPPERS = {
    "sudo": "-u -g -h -p -C -D -R -T -U --user --group --host --prompt --chdir", "env": "-u -C --unset --chdir",
    "nice": "-n --adjustment", "ionice": "-c -n -p", "timeout": "-s -k --signal --kill-after",
    "xargs": "-I -n -P -d -a -L -s -E", "stdbuf": "-i -o -e", "time": "-f -o", "exec": "-a",
    **dict.fromkeys("rtk proxy command builtin nohup setsid then do else elif if while until ! {".split(), ""),
}
SSH_VALUES = "-b -c -D -E -e -F -I -i -J -L -l -m -O -o -p -Q -R -S -W -w".split()
GIT_VALUES = "-C -c --git-dir --work-tree --namespace --config-env --exec-path".split()
USER_CAN = "If it is really needed, ask the user to run it."
# Names a search pattern is tried on. The second list does not count for a pattern that only names a kind of file: *.json
# is no search for secrets.json.
SEARCHED = (".env .env.local id_rsa id_dsa id_ecdsa id_ed25519 x.key x.p12 x.pfx x.jks x.keystore .netrc .pgpass "
            ".git-credentials").split()
SAID = ".credentials.json secrets.json secrets.yaml secrets.yml secrets.toml secrets.properties secret.json".split()
# After these, bash still reads a word such as `case` as its own.
KEYWORDS = set("then else do elif if while until ! { time coproc".split())
MOST = 5000   # names a pattern may stand for


class Refused(Exception):
    pass


RISKS = []   # what the command does that needs a yes, as (reason, only the user may allow it)


def risky(why, final=False):
    RISKS.append((why, final))


class Command:
    """One simple command: its words, the files it reads with <, the text it is fed, and the commands inside it."""

    def __init__(self):
        self.words, self.reads, self.fed, self.inner = [], [], [], []


class Reader:
    """Cuts a shell text into its simple commands the way bash does. A quote left open runs to the end."""

    def __init__(self, text):
        self.text, self.at, self.sum_end = text, 0, 0

    def ahead(self, what):
        return self.text.startswith(what, self.at)

    def until(self, mark):
        """The raw text up to a mark, and past it."""
        end = self.text.find(mark, self.at)
        start, self.at = self.at, len(self.text) if end < 0 else end + len(mark)
        return self.text[start:end if end >= 0 else None]

    def substitution(self, command):
        """At $( or a backtick: the commands inside are kept. Its value is unknown, so it stands as a variable."""
        if self.ahead("`"):
            self.at += 1
            inside = re.match(r"(?:\\.|[^`\\])*", self.text[self.at:], flags=re.S).group()
            self.at += len(inside) + 1
            command.inner += Reader(re.sub(r"\\([`\\$])", r"\1", inside)).commands()
        else:
            self.at += 2
            command.inner += self.commands(nested=True)
        return "$_"

    def double(self, command, end='"'):
        """The inside of double quotes, up to the closing one; a heredoc's body has no closing one."""
        value = ""
        while self.at < len(self.text) and not (end and self.ahead(end)):
            if self.ahead("$(") or self.ahead("`"):
                value += self.substitution(command)
                continue
            if self.ahead("\\\n"):
                self.at += 2
                continue
            if self.ahead("\\") and self.text[self.at + 1:self.at + 2] in ('"', "\\", "$", "`"):
                self.at += 1
            value += self.text[self.at:self.at + 1]
            self.at += 1
        self.at += 1
        return value

    def word(self, command):
        value, quoted = "", False
        while self.at < len(self.text) and self.text[self.at] not in " \t\n;&|()<>":
            if self.ahead("$(") or self.ahead("`"):
                value += self.substitution(command)
            elif self.ahead("\\\n"):
                self.at += 2
            elif self.ahead("$'"):
                self.at += 2
                inside = re.match(r"(?:\\.|[^'\\])*", self.text[self.at:], flags=re.S).group()
                self.at += len(inside) + 1
                value, quoted = value + re.sub(r"\\(['\"\\])", r"\1", inside), True
            elif self.ahead("'"):
                self.at += 1
                value, quoted = value + self.until("'"), True
            elif self.ahead('"') or self.ahead('$"'):
                self.at += 1 + self.ahead("$")
                value, quoted = value + self.double(command), True
            else:
                if self.ahead("\\"):
                    self.at, quoted = self.at + 1, True
                value += self.text[self.at:self.at + 1]
                self.at += 1
        return value, quoted

    def redirect(self, command, heredocs):
        operator = re.match(r"<<<|<<-?|<>|<&|>>|>&|>\||[<>]", self.text[self.at:]).group()
        self.at += len(operator)
        if self.ahead("(") and operator in "<>":   # <(command)
            self.at += 1
            command.inner += self.commands(nested=True)
            return
        if operator == "<<" and self.at < self.sum_end:   # a shift inside ((…))
            return
        self.at += len(re.match(r"(?:[ \t]|\\\n)*", self.text[self.at:]).group())
        value, quoted = self.word(command)
        if operator in ("<<", "<<-"):
            heredocs.append((command, value, quoted, operator == "<<-"))
        elif operator == "<<<":
            command.fed.append(value)
        elif operator in ("<", "<>"):
            command.reads.append(value)

    def heredoc(self, command, mark, quoted, tabs):
        lines = []
        while self.at < len(self.text):
            line = self.until("\n")
            if (line.lstrip("\t") if tabs else line) == mark:
                break
            lines.append(line)
        body = "\n".join(lines)
        command.fed.append(body)
        if not quoted:
            Reader(body).double(command, end="")

    def commands(self, nested=False):
        """Every simple command up to the end, or up to the ) that closes a substitution."""
        done, current, heredocs, depth, cases = [], Command(), [], 0, []
        while self.at < len(self.text):
            char = self.text[self.at]
            if char in " \t":
                self.at += 1
            elif self.ahead("\\\n"):
                self.at += 2
            elif char == "#":   # a word starts here, so it is a comment
                self.at += len(re.match(r"[^\n]*", self.text[self.at:]).group())
            elif self.ahead("&>"):
                self.at += 1
            elif char in "\n;&|()":
                if self.ahead("(("):
                    self.sum_end = max(self.sum_end, self.text.find("))", self.at))
                self.at += 1
                done.append(current)
                current = Command()
                if char == "\n":
                    for heredoc in heredocs:
                        self.heredoc(*heredoc)
                    heredocs = []
                if char == ")" and cases and depth == cases[-1]:
                    continue   # the end of a case's pattern
                depth += (char == "(") - (char == ")")
                if nested and depth < 0:
                    break
            elif char in "<>":
                self.redirect(current, heredocs)
            else:
                word, quoted = self.word(current)
                if re.fullmatch(r"\d+|\{\w+\}", word) and self.text[self.at:self.at + 1] in ("<", ">"):
                    continue   # the number of a redirect: 2>
                if not quoted and all(before in KEYWORDS for before in current.words):
                    if word == "case":
                        cases.append(depth)
                    elif word == "esac" and cases:
                        cases.pop()
                current.words.append(word)
        return [*done, current]


def braces(word):
    """{a,b} written out."""
    done, left = [], [word]
    while left:
        if len(done) + len(left) > MOST:
            raise Refused(f"{word[:80]} stands for too many names to check. Name fewer.")
        path = left.pop()
        found = re.search(r"\{([^{}]*,[^{}]*)\}", path)
        if found:
            left += [path[:found.start()] + part + path[found.end():] for part in found[1].split(",")]
        else:
            done.append(path)
    return done


def matches(pattern):
    """The files a pattern stands for."""
    names, stop = set(), time.monotonic() + 3
    for name in glob.iglob(pattern):
        names.add(name)
        if len(names) > MOST or time.monotonic() > stop:
            raise Refused(f"{pattern} stands for too many files to check. Name fewer.")
    return names


def absolute(path, folder):
    """The file a word names, or None when the text does not say."""
    path = re.sub(r"^(~|\$HOME|\$\{HOME\})(?=/|$)", lambda _: HOME, path)
    if "$" in path or (folder is None and not path.startswith("/")):
        return None
    path = os.path.normpath(os.path.join(folder or "/", path))
    # A link is deleted, not followed; the folders above it are.
    return os.path.join(os.path.realpath(os.path.dirname(path)), os.path.basename(path))


def check_secret(word, folder):
    for path in braces(word.rstrip("\r")):
        full = absolute(path, folder)
        names = {path, full or path}
        if full and re.search(r"[*?\[]", path):
            names |= matches(full)
        names |= {os.path.realpath(name) for name in names if name.startswith("/")}
        if any(SECRET_NAME.fullmatch(os.path.basename(name)) or SECRET_PATH.search(name) for name in names):
            raise Refused(f"{word} holds secrets, and an AI does not read them. {USER_CAN}")


def project_root(folder):
    start = folder
    while folder != os.path.dirname(folder):
        if os.path.exists(os.path.join(folder, ".git")):
            return folder
        folder = os.path.dirname(folder)
    return start


def check_delete(word, folder, root):
    allowed = [root, "/tmp", "/var/tmp", tempfile.gettempdir(), os.path.join(HOME, ".cache")]
    allowed = [os.path.realpath(place) for place in allowed]
    for path in braces(word):
        # A pattern is judged by the folder it searches.
        plain = re.split(r"[*?\[]", path)[0]
        climbs = ".." in path[len(plain):].split("/")
        target = absolute(path if plain == path else os.path.join(os.path.dirname(plain), "x"), folder)
        inside = target and any(target.startswith(place + "/") for place in allowed if place not in ("/", HOME))
        if climbs or (target and not inside):
            raise Refused(f"it deletes {word}, which is not inside the project ({root}). {USER_CAN}")


def after_options(words, with_value):
    while words and words[0].startswith("-") and words[0] != "-":
        option = words[0]
        # -nu root: the last letter of a cluster can take a value too.
        cluster = re.fullmatch(r"-[a-zA-Z]{2,}", option) and not any("-" + letter in with_value for letter in option[1:-1])
        words = words[2 if option in with_value or (cluster and "-" + option[-1] in with_value) else 1:]
    return words


def unwrapped(words):
    """The words from the real command on."""
    while words:
        name = os.path.basename(words[0])
        if re.match(r"\w+\+?=", words[0]):
            words = words[1:]
        elif name in WRAPPERS:
            words = after_options(words[1:], WRAPPERS[name].split())
            if name == "timeout":
                words = words[1:]
        else:
            break
    return words


def files_read(name, words):
    """The arguments of a printing command that can be files."""
    if name not in PATTERN_FIRST:
        return [word for word in words if not word.startswith("-")]
    files, given = [], False
    words = iter(words)
    for word in words:
        if name != "jq" and re.fullmatch(r"-[a-zA-Z]*e|--regexp|--expression", word):
            given = True
            next(words, None)
        elif re.match(r"--(regexp|expression)=", word):
            given = True
        elif re.fullmatch(r"-[a-zA-Z]*f|--(from-)?file", word):
            given = True   # the next word is a file
        elif not word.startswith("-"):
            files.append(word)
    return files if given else files[1:]


def has(words, *options):
    """Whether an option is there: a long one with or without its value, a letter also inside a cluster (-fd)."""
    for word in words:
        for option in options:
            if word == option or (option.startswith("--") and word.startswith(option + "=")):
                return True
            if len(option) == 2 and re.fullmatch(r"-[a-zA-Z]+", word) and option[1] in word:
                return True
    return False


def git_risk(rest, folder):
    verb, rest = rest[0], rest[1:]
    plain = [word for word in rest if not word.startswith("-")]
    first = plain[0] if plain else ""
    # `git checkout notes.txt` takes a file back, `git checkout main` a branch: only the folder says which.
    files = verb == "checkout" and folder and not has(rest, "-b", "-B", "--orphan") \
        and any(os.path.exists(absolute(word, folder) or "") for word in plain)
    if verb == "reset" and has(rest, "--hard"):
        risky("git reset --hard drops uncommitted changes")
    elif verb == "clean" and has(rest, "-f", "--force") and not has(rest, "-n", "--dry-run"):
        # What git ignores is what nobody sees in its status: a .env, a local configuration, data.
        risky("git clean deletes files git does not have", final=has(rest, "-x", "-X"))
    elif verb == "submodule" and first == "foreach" and len(plain) > 2 and plain[1] == "git":
        git_risk(rest[rest.index("git") + 1:], None)
    elif (verb == "checkout" and has(rest, "-B")) or (verb == "switch" and has(rest, "-C", "--force-create")) \
            or (verb == "branch" and has(rest, "-f", "--force", "-M") and not has(rest, "-d", "--delete")):
        risky("it moves a branch, whose own commits may be lost")
    elif (verb == "checkout" and ("--" in rest or "." in rest or files or has(rest, "-f", "--force"))) \
            or (verb == "switch" and has(rest, "-f", "--force", "--discard-changes")) \
            or (verb == "restore" and not (has(rest, "--staged", "-S") and not has(rest, "--worktree", "-W"))):
        risky(f"git {verb} drops uncommitted changes")
    elif verb == "stash" and first in ("drop", "clear"):
        risky(f"git stash {first} deletes stashed work")
    elif verb == "branch" and (has(rest, "-D") or (has(rest, "-d", "--delete") and has(rest, "-f", "--force"))):
        risky("it deletes a branch that may not be merged")
    elif verb == "worktree" and first == "remove" and has(rest, "-f", "--force"):
        risky("it deletes a worktree with its uncommitted changes")
    elif verb == "push" and (has(rest, "-d", "--delete", "--prune", "--mirror") or any(word.startswith(":") for word in plain[1:])):
        risky("it deletes a branch or a tag on the server", final=True)
    elif verb in ("filter-branch", "filter-repo") or (verb == "reflog" and first in ("expire", "delete")) \
            or (verb == "gc" and has(rest, "--prune")) or (verb == "update-ref" and has(rest, "-d")):
        risky(f"git {verb} can lose commits for good", final=True)


SQL_LOSS = re.compile(r"\b(drop\s+(table|database|schema|view|index)|truncate\s+(table\s+)?\w|delete\s+from\s+[\w.\"`]+\s*(;|$))",
                      re.I)
SQL_CLIENTS = {"psql", "mysql", "mariadb", "sqlite3", "mongosh", "duckdb"}
PUBLISHERS = {("npm", "publish"), ("pnpm", "publish"), ("yarn", "publish"), ("bun", "publish"), ("cargo", "publish"),
              ("twine", "upload"), ("gem", "push"), ("docker", "push"), ("podman", "push")}
DISK_TOOLS = {"wipefs", "fdisk", "sfdisk", "parted", "blkdiscard"}


def risk(name, words, plain, fed, folder, remote):
    """What needs a yes: it destroys work, or cannot be taken back."""
    rest, first = words[1:], plain[0] if plain else ""
    second = plain[1] if len(plain) > 1 else ""
    if "--help" in rest or any(word in ("--dry-run", "--dry-run=client", "--dry-run=server") for word in rest):
        return
    if name == "git":
        rest = after_options(rest, GIT_VALUES)
        if rest:
            git_risk(rest, folder)
    elif name == "rm":
        if remote and has(rest, "-r", "-R", "--recursive"):
            risky("it deletes a folder on another machine")
        elif any(word.rstrip("/").endswith(".git") for word in plain):
            risky("it deletes a git repository's history", final=True)
        elif has(rest, "-r", "-R", "--recursive") and any(word in ("*", "./*") for word in plain):
            risky("it deletes everything in the folder")
    elif name in ("docker", "podman", "docker-compose"):
        if ("prune" in plain and first in ("system", "volume")) or (first == "volume" and second in ("rm", "remove")) \
                or ("down" in plain and has(rest, "-v", "--volumes")):
            risky("it deletes a container's stored data", final=True)
    elif name in SQL_CLIENTS:
        if any(SQL_LOSS.search(text) or "dropDatabase(" in text for text in [*rest, *fed]):
            risky("it deletes data from a database", final=True)
    elif name == "dropdb" or (name == "redis-cli" and any(word.lower() in ("flushall", "flushdb") for word in plain)):
        risky("it deletes data from a database", final=True)
    elif name == "find" and "-delete" in rest and not any(re.match(r"-i?(name|path|regex|wholename)$", w) for w in rest):
        risky("it deletes every file it finds")
    elif name.startswith("mkfs") or name in DISK_TOOLS or (name == "dd" and any(w.startswith("of=/dev/") for w in rest)):
        risky("it writes over a disk", final=True)
    elif name == "adb" and re.search(r"\bpm clear\b", " ".join(rest)):
        risky("it erases an app's data, such as a game's progress", final=True)
    elif name == "emulator" and has(rest, "-wipe-data"):
        risky("it erases an emulator's data", final=True)
    elif name == "gh":
        deletes = second in ("delete", "archive", "delete-asset")
        if deletes or (first == "release" and second in ("create", "edit")) \
                or (first == "repo" and second == "edit" and has(rest, "--visibility")) \
                or (first == "api" and re.search(r"(-X|--method)[ =]?DELETE\b", " ".join(rest), re.I)):
            risky("it deletes or publishes something on GitHub", final=True)
    elif (name in ("mvn", "mvnw") and any(re.match(r"deploy($|:)", word) for word in plain)) \
            or (name in ("gradle", "gradlew") and any(word.split(":")[-1] == "publish" for word in plain)) or (name, first) in PUBLISHERS or (name, first) == ("sluice", "release"):
        risky("it publishes, which cannot be taken back", final=True)
    elif (name == "terraform" and first in ("destroy", "apply")) or (name == "kubectl" and "delete" in plain[:3]):
        risky("it changes or deletes what runs on a server", final=True)


def check_words(words, folder, root, remote, fed=()):
    name = os.path.basename(words[0])
    plain = [word for word in words[1:] if not word.startswith("-")]
    known = len(RISKS)
    risk(name, words, plain, fed, folder, remote)
    if remote:   # nobody here can see what would be lost there
        RISKS[known:] = [(why, True) for why, _ in RISKS[known:]]
    if name in PRINTERS or name in PATTERN_FIRST:
        for word in files_read(name, words[1:]):
            check_secret(word, folder)
    elif name == "git":
        rest = after_options(words[1:], GIT_VALUES)
        if rest[:1] == ["push"] and any(re.fullmatch(r"--force.*|--mirror|-[a-zA-Z]*f[a-zA-Z]*|\+.+", w) for w in rest):
            raise Refused(f"a force push can erase commits on the server. {USER_CAN}")
    elif name in DELETERS and not remote:
        for word in plain:
            check_delete(word, folder, root)
    elif name == "find" and not remote and ("-delete" in words or DELETERS & {os.path.basename(w) for w in words}):
        for word in after_options(words[1:], []) if words[1:2] and words[1] in ("-H", "-L", "-P") else words[1:]:
            if word.startswith("-") or word in ("(", "!"):
                break
            check_delete(word + "/x", folder, root)  # what it holds, not the folder itself
    elif name == "eval":
        check_text(" ".join(words[1:]), folder, root, remote)
    elif name in SHELLS and any(re.fullmatch(r"-[a-zA-Z]*c[a-zA-Z]*", word) for word in words):
        for word in plain:
            check_text(word, folder, root, remote)
    elif name == "ssh":
        check_text(" ".join(after_options(words[1:], SSH_VALUES)[1:]), None, root, remote=True)
    elif name in ("docker", "podman") and "exec" in words:
        for at, word in enumerate(words):
            if word in PRINTERS or word in PATTERN_FIRST or word in SHELLS:
                check_words(words[at:], None, root, remote=True)
                break


def check(commands, folder, root, remote):
    for command in commands:
        check(command.inner, folder, root, remote)
        for word in command.reads:
            check_secret(word, folder)
        words = unwrapped(command.words)
        if not words:
            continue
        name = os.path.basename(words[0])
        if name in ("cd", "pushd"):
            plain = after_options(words[1:], [])
            folder = absolute(plain[0], folder) if plain else HOME
            continue
        check_words(words, folder, root, remote, command.fed)
        if name in SHELLS or name == "ssh":
            for text in command.fed:
                check_text(text, None if name == "ssh" else folder, root, remote or name == "ssh")


def check_text(text, folder, root, remote=False):
    check(Reader(text).commands(), folder, root, remote)


def check_search(pattern):
    name = os.path.basename(re.sub(r"\\(.)", r"\1", pattern)).replace("[^", "[!")
    if pattern.startswith("!") or not name.strip("*"):
        return
    samples = SEARCHED + SAID * (not re.fullmatch(r"\*+\.\w+", name))
    if SECRET_NAME.fullmatch(name) or any(fnmatch.fnmatch(secret, name) for secret in samples):
        raise Refused(f"{pattern} finds files that hold secrets, and an AI does not read them. {USER_CAN}")


def note(command, why, final):
    """For the program that runs the AI, if there is one; it does without when this fails."""
    path = os.environ.get("HARNESS_ASKED")
    if not path:
        return
    try:
        with open(path, "a", encoding="utf-8") as noted:
            noted.write(json.dumps({"command": command, "why": why, "final": final}) + "\n")
    except OSError:
        pass


def main():
    call = json.load(sys.stdin)
    asked = call.get("tool_input") or {}
    folder = call.get("cwd") or os.getcwd()
    root = project_root(os.environ.get("CLAUDE_PROJECT_DIR") or folder)
    try:
        if call.get("tool_name") == "Bash":
            check_text(asked.get("command") or "", folder, root)
        else:
            for word in (asked.get("file_path"), asked.get("path")):
                if word:
                    check_secret(word, folder)
            # One glob may hold several patterns, set apart by spaces or commas.
            for pattern in re.split(r"[\s,]+", " ".join(braces(asked.get("glob") or ""))):
                check_search(pattern)
        if RISKS:
            why = "; ".join(dict.fromkeys(reason for reason, _ in RISKS))
            note(asked.get("command"), why, any(final for _, final in RISKS))
            print(f"ask\n{why}")
    except Refused as why:
        print(f"deny\n{why}")
    except Exception as problem:   # a command that cannot be read is not waved through
        print(f"deny\nthe guard could not read this command ({type(problem).__name__}). Write it more simply. {USER_CAN}")


if __name__ == "__main__":
    main()
