"""Checks what is about to be committed: secrets, conflict markers, format and lint of the staged files, in seconds.

Run by the hook that checks/install.sh puts in a repository. Only the staged files are looked at, with the tools the
project already uses. A tool that is missing or too slow is named and lets the commit through; CI runs everything.
"""
import json
import os
import re
import shutil
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor

sys.path.insert(0, os.path.join(os.path.dirname(os.path.realpath(__file__)), "..", "hooks"))
sys.dont_write_bytecode = True
from guard import SECRET_NAME  # noqa: E402

SECONDS = int(os.environ.get("HARNESS_CHECK_SECONDS", "20"))
SCRIPTS = (".js", ".jsx", ".ts", ".tsx", ".mjs", ".cjs", ".mts", ".cts")
# Looked for even when gitleaks is there, which may be too slow or skip a file: the logins an AI is most likely to paste, by their fixed beginnings.
TOKEN = re.compile(
    r"-----BEGIN [A-Z ]*PRIVATE KEY-----|\bgh[pousr]_[A-Za-z0-9]{36}|\bgithub_pat_\w{40}|\bsk-(ant|proj)-[\w-]{20}"
    r"|\bAKIA[0-9A-Z]{16}\b|\bAIza[\w-]{35}|\bxox[abprs]-[\w-]{20}|\bglpat-[\w-]{20}|\btskey-[a-z]+-\w{10}")


def git(*args):
    done = subprocess.run(["git", *args], capture_output=True, check=True)
    return done.stdout.decode(errors="surrogateescape")


def staged(*args):
    return [name for name in git("diff", "--cached", "--name-only", "--no-ext-diff", "-z", *args).split("\0") if name]


def added_lines():
    """Each line this commit adds, with its file."""
    name = ""
    in_header = False
    for line in git("-c", "core.quotePath=false", "diff", "--cached", "-U0", "--no-ext-diff", "--no-color",
                    "--text", "--no-textconv", "--src-prefix=a/", "--dst-prefix=b/").split("\n"):
        if line.startswith("diff --git "):
            in_header = True
        elif line.startswith("@@"):
            in_header = False
        elif in_header and line.startswith("+++ "):
            name = line[6:].rstrip("\t")
        elif not in_header and line.startswith("+"):
            yield name, line[1:]


def node_project(name):
    """The nearest folder above a file with a package.json, and that package.json."""
    folder = os.path.dirname(name)
    while True:
        try:
            with open(os.path.join(folder, "package.json"), encoding="utf-8") as file:
                return folder or ".", json.load(file)
        except (OSError, ValueError):
            if not folder:
                return None, {}
            folder = os.path.dirname(folder)


def uses(tool, folder, package):
    """A tool counts when the project names it itself, not when it came along with another package."""
    named = tool in {**package.get("dependencies", {}), **package.get("devDependencies", {})}
    program = os.path.abspath(os.path.join(folder, "node_modules", ".bin", tool))
    return program if named and os.access(program, os.X_OK) else None


def node_checks(files):
    projects = {}
    for name in files:
        folder, package = node_project(name)
        # In a workspace the root holds the tools: go up until a folder names them.
        while folder not in (None, ".") and not (uses("prettier", folder, package) or uses("eslint", folder, package)):
            folder, package = node_project(os.path.dirname(folder))
        if folder:
            projects.setdefault(folder, (package, []))[1].append("./" + os.path.relpath(name, folder))
    for folder, (package, names) in projects.items():
        prettier, eslint = uses("prettier", folder, package), uses("eslint", folder, package)
        if prettier:
            yield "prettier", [prettier, "--check", "--ignore-unknown", *names], folder
        code = [name for name in names if name.endswith(SCRIPTS)]
        if eslint and code:
            strict = re.findall(r"--max-warnings[= ]\d+", package.get("scripts", {}).get("lint", ""))[:1]
            flat = any(entry.startswith("eslint.config.") for entry in os.listdir(folder))
            yield "eslint", [eslint, *"".join(strict).split(), *["--no-warn-ignored"] * flat, *code], folder


def run(check):
    name, command, folder = check
    try:
        done = subprocess.run(command, cwd=folder, capture_output=True, text=True, errors="replace", timeout=SECONDS,
                              stdin=subprocess.DEVNULL)
    except subprocess.TimeoutExpired:
        return name, None, f"stopped after {SECONDS} s"
    except OSError as error:
        return name, None, str(error)
    return name, done.returncode == 0, (done.stdout + done.stderr).strip()


def main():
    os.chdir(git("rev-parse", "--show-toplevel").rstrip("\n"))
    problems, notes, checks = [], [], []

    for name in staged("--diff-filter=ACR"):
        if SECRET_NAME.fullmatch(os.path.basename(name)):
            problems.append(f"{name}: a file with this name holds secrets")
    scanner = shutil.which("gitleaks")
    if scanner:
        checks.append(("gitleaks", [scanner, "git", "--staged", "--pre-commit", "--redact", "--verbose", "--no-banner",
                                    "--no-color", "--log-level", "error"], "."))
    else:
        notes.append("gitleaks is not installed: only the best-known kinds of token were looked for")
    for name, line in added_lines():
        if TOKEN.search(line):
            problems.append(f"{name}: a line looks like a login or a private key")   # never the line itself
        if re.match(r"(<{7}|>{7}) ", line):
            problems.append(f"{name}: a conflict marker is left")

    # A link or a file already gone from the disk has nothing to read.
    files = [name for name in staged("--diff-filter=ACMR") if os.path.isfile(name) and not os.path.islink(name)]
    differing = set(git("diff", "--name-only", "--no-ext-diff", "-z").split("\0"))
    for name in files:
        if name in differing:
            notes.append(f"{name} has more changes than the staged ones: it was checked as it is on the disk")
    checks += node_checks(files)
    for tool, ending, command in (("shellcheck", ".sh", ["shellcheck", "-S", "warning"]), ("ruff", ".py", ["ruff", "check", "--quiet"])):
        names = ["./" + name for name in files if name.endswith(ending)]
        if names and shutil.which(tool):
            checks.append((tool, [*command, *names], "."))
        elif names:
            notes.append(f"{tool} is not installed: {len(names)} {ending} file(s) not checked")

    with ThreadPoolExecutor() as pool:
        for name, passed, output in pool.map(run, checks):
            if passed is None:
                notes.append(f"{name}: {output}")
            elif not passed:
                problems.append(f"{name} refuses:\n{output[-4000:]}")

    for note in notes:
        print(f"pre-commit: note: {note}", file=sys.stderr)
    for problem in problems:
        print(f"pre-commit: {problem}", file=sys.stderr)
    if problems:
        print("pre-commit: nothing was committed. Fix it and commit again; only the user decides to skip the checks.",
              file=sys.stderr)
    return bool(problems)


if __name__ == "__main__":
    sys.exit(main())
