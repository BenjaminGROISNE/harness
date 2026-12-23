"""Decides for guard.sh whether a tool call must be refused: prints the reason, or nothing.

Three things are refused: printing a file that holds secrets, a force push, and deleting outside the project. The command
is read, never run. What can't be known from its text (a path in a variable, a script's content) goes through.
"""
import json
import os
import re
import shlex
import sys
import tempfile

HOME = os.path.expanduser("~")
SECRET_NAME = re.compile(
    r"\.env(\.(?!(example|sample|template|dist|defaults)$).+)?|.+\.(key|p12|pfx|jks|keystore)|id_(rsa|dsa|ecdsa|ed25519)(_sk)?"
    r"|\.netrc|\.pgpass|\.git-credentials|\.credentials\.json|secrets?\.(json|ya?ml|toml|properties)")
SECRET_PATH = re.compile(r"/(\.codex|\.pi/agent)/auth\.json$|/\.aws/credentials$|/\.config/gh/hosts\.yml$")
PRINTERS = {"cat", "bat", "tac", "nl", "head", "tail", "less", "more", "cut", "sort", "uniq", "base64", "xxd", "od",
            "hexdump", "strings", "diff", "cmp"}
# Their first plain argument is a pattern or a program: `jq .env package.json` reads no secret.
PATTERN_FIRST = {"grep", "egrep", "fgrep", "rg", "ugrep", "sed", "awk", "gawk", "jq", "yq"}
PREFIXES = {"sudo", "rtk", "proxy", "command", "exec", "time", "nohup", "env", "then", "do", "else", "if", "while", "!", "{"}
SSH_WITH_VALUE = set("-b -c -D -E -e -F -I -i -J -L -l -m -O -o -p -Q -R -S -W -w".split())
USER_CAN = "If it is really needed, ask the user to run it."


class Refused(Exception):
    pass


def absolute(path, folder):
    """The file a word names, or None when the text does not say."""
    path = re.sub(r"^(~|\$HOME|\$\{HOME\})(?=/|$)", lambda _: HOME, path)
    if "$" in path or "`" in path or (folder is None and not path.startswith("/")):
        return None
    path = os.path.normpath(os.path.join(folder or "/", path))
    # A link is deleted, not followed; the folders above it are.
    return os.path.join(os.path.realpath(os.path.dirname(path)), os.path.basename(path))


def check_secret(word, folder):
    names = {word, absolute(word, folder) or word}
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
    # A pattern is judged by the folder it searches.
    plain = re.split(r"[*?\[{]", word)[0]
    target = absolute(plain if plain == word else os.path.join(os.path.dirname(plain) or ".", "x"), folder)
    if target is None:
        return
    allowed = [root, "/tmp", "/var/tmp", tempfile.gettempdir(), os.path.join(HOME, ".cache")]
    allowed = [os.path.realpath(place) for place in allowed]
    if not any(target.startswith(place + "/") for place in allowed if place not in ("/", HOME)):
        raise Refused(f"it deletes {word}, which is not inside the project ({root}). {USER_CAN}")


def split(command):
    """The simple commands of a shell text, each as (words, files read with <)."""
    # Heredoc bodies are data. `<<<` is no heredoc.
    command = re.sub(r"(?<!<)<<-?\s*(['\"]?)(\w+)\1([^\n]*)\n.*?(^\s*\2\s*$|\Z)", r"\3\n", command, flags=re.S | re.M)
    lexer = shlex.shlex(command.replace("\\\n", " "), posix=True, punctuation_chars=";&|()<>\n")
    lexer.whitespace, lexer.whitespace_split, lexer.commenters = " \t\r", True, ""
    words, reads, redirect = [], [], None
    for token in lexer:
        if redirect is not None:
            if redirect == "<":
                reads.append(token)
            redirect = None
        elif token and not token.strip(";&|()<>\n"):
            if set(token) <= set("<>&") and set(token) & set("<>"):
                redirect = token
            else:
                yield words, reads
                words, reads = [], []
        else:
            words.append(token)
    yield words, reads


def check_push(words):
    rest = iter(words[1:])
    for word in rest:
        if word in ("-C", "-c"):
            next(rest, None)
        elif not word.startswith("-"):
            break
    else:
        return
    if word == "push" and any(re.fullmatch(r"--force.*|--mirror|-[a-zA-Z]*f[a-zA-Z]*|\+.+", w) for w in rest):
        raise Refused(f"a force push can erase commits on the server. {USER_CAN}")


def check_command(command, folder, root, remote=False):
    for words, reads in split(command):
        for word in reads:
            check_secret(word, folder)
        for word in words:
            for inner in re.findall(r"\$\((.*)\)", word, flags=re.S):
                check_command(inner, folder, root, remote)
        while words and (words[0] in PREFIXES or words[0].startswith("-") or re.match(r"\w+=", words[0])):
            words = words[1:]
        if not words:
            continue
        name, plain = os.path.basename(words[0]), [w for w in words[1:] if not w.startswith("-")]
        if name == "cd":
            folder = absolute(plain[0], folder) if plain else HOME
        elif name in PRINTERS or name in PATTERN_FIRST:
            for word in plain[name in PATTERN_FIRST:]:
                check_secret(word, folder)
        elif name == "git":
            check_push(words)
        elif name in ("rm", "rmdir", "unlink", "shred") and not remote:
            for word in plain:
                check_delete(word, folder, root)
        elif name == "find" and not remote and ("-delete" in words or "rm" in words):
            for word in words[1:]:
                if word.startswith("-") or word in ("(", "!"):
                    break
                check_delete(word + "/x", folder, root)  # what it holds, not the folder itself
        elif name in ("bash", "sh", "zsh", "eval"):
            for word in plain:
                if " " in word:
                    check_command(word, folder, root, remote)
        elif name == "ssh":
            rest = words[1:]
            while rest and rest[0].startswith("-"):
                rest = rest[2 if rest[0] in SSH_WITH_VALUE else 1:]
            check_command(" ".join(rest[1:]), None, root, remote=True)
        elif name in ("docker", "podman") and "exec" in words:
            for at, word in enumerate(words):
                if word in PRINTERS or word in PATTERN_FIRST:
                    check_command(shlex.join(words[at:]), None, root, remote=True)
                    break


def main():
    call = json.load(sys.stdin)
    asked = call.get("tool_input") or {}
    folder = call.get("cwd") or os.getcwd()
    root = project_root(os.environ.get("CLAUDE_PROJECT_DIR") or folder)
    try:
        if call.get("tool_name") == "Bash":
            check_command(asked.get("command") or "", folder, root)
        elif asked.get("file_path") or asked.get("path"):
            check_secret(asked.get("file_path") or asked["path"], folder)
    except Refused as why:
        print(why)
    except ValueError:
        pass  # an unfinished quote: the shell will say so itself


main()
