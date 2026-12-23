"""Decides for guard.sh whether a tool call must be refused: prints the reason, or nothing.

Three things are refused: printing a file that holds secrets, a force push, and deleting outside the project. The command
is read, never run. What its text does not say goes through: a path in a variable, what a script or a program does
inside, a search through a whole folder that happens to hold a secret file.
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


def check_words(words, folder, root, remote):
    name = os.path.basename(words[0])
    plain = [word for word in words[1:] if not word.startswith("-")]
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
        check_words(words, folder, root, remote)
        if name in SHELLS or name == "ssh":
            for text in command.fed:
                check_text(text, None if name == "ssh" else folder, root, remote or name == "ssh")


def check_text(text, folder, root, remote=False):
    check(Reader(text).commands(), folder, root, remote)


def check_search(pattern):
    name = os.path.basename(re.sub(r"\\(.)", r"\1", pattern)).replace("[^", "[!")
    if pattern.startswith("!") or not name.strip("*"):
        return
    samples = SEARCHED + SAID * bool(name.rsplit(".", 1)[0].strip("*"))
    if SECRET_NAME.fullmatch(name) or any(fnmatch.fnmatch(secret, name) for secret in samples):
        raise Refused(f"{pattern} finds files that hold secrets, and an AI does not read them. {USER_CAN}")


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
    except Refused as why:
        print(why)
    except Exception as problem:   # a command that cannot be read is not waved through
        print(f"the guard could not read this command ({type(problem).__name__}). Write it more simply. {USER_CAN}")


if __name__ == "__main__":
    main()
