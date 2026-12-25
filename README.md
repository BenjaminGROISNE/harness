# harness

One way of working for every project, on every computer, with Claude Code, Codex, opencode and Pi.

| Part | What it is | Where it goes |
|---|---|---|
| `rules.md` | Short working rules, read at the start of every session | `~/.claude/rules/harness.md` (link); a marked block in the `AGENTS.md` of the others |
| `skills/` | Commands the AI can run (below) | Claude Code: plugin `harness`; the others: links in `~/.agents/skills` |
| `hooks/` | Scripts that run by themselves around the AI's actions (below) | Claude Code: plugin `harness-hooks`; Codex: `hooks.json`; opencode and Pi: a small adapter |

A project's own rules win over these, and so do a company's.

## Install

Needs `git`, `jq` and `bash`. Only the AIs found on the computer are set up.

```bash
./install.sh --dry-run        # says what it would do
./install.sh                  # does it
./install.sh --only rules     # one part: rules, skills or hooks (or a list: rules,skills)
./install.sh --uninstall
```

- Any settings file it changes is copied first, as `<file>.bak-<date>`.
- It never replaces a skill or a link that it did not make.
- Codex asks you to trust the new hooks the next time it starts. Until then they don't run.
- After a `git pull`, run `./install.sh` again: the rules of Codex, opencode and Pi are copies.

## Skills

In Claude Code they are named `/harness:<skill>`, so a project's own `/test` keeps its name.

| Skill | What it does |
|---|---|
| `handoff` | Writes `.handoff/<branch>.md`, from which the next session, or another AI, goes on |
| `phase-recap` | End of a phase: what changed, how it was checked, what to test; then the handoff note |
| `quick-check` | Compile check of the changed files, through the IDE when it is connected |
| `test` | One module's or one test's run; totals and failures only |
| `unused-imports` | Removes the unused imports of changed Java files |
| `docs-cleanup` | One pass over a project's documents, on a branch of its own; it asks before it drops a decision or changes a rule |
| `init-rules` | Writes a project's build and test commands into its own rules file |

## Hooks

| Hook | What it does | Claude Code | Codex | opencode, Pi |
|---|---|---|---|---|
| `guard` | Refuses printing a secret file (`.env`, private keys, saved logins), a force push, and deleting outside the project (`/tmp` and `~/.cache` excepted). Asks you before a command that destroys work (`git reset --hard`, `git clean`, a stash or an unmerged branch deleted, a container's data) or cannot be taken back (a release, a delete on a server or in a database) | yes | shell only; it refuses where it would ask | yes; it refuses where it would ask |
| `read-range-hint` | Stops the first whole read of a file over 300 lines, and asks for a range | yes | shell reads | yes |
| `handoff-load` | Gives the branch's handoff note to a new session | yes | yes | the rules say to read it |
| `background-work` | Reminds the AI to keep working during a long command | yes | no | no |

A project that already runs its own copy of a hook keeps it: in Claude Code the shared one then stays quiet. `guard` is
the exception, and always runs.
It stops slips, not a command written to get around it: a secret's path in a variable, or bash syntax cut in unusual
places, goes through.
A hook that fails lets the action through. They guide an AI; they are not a security barrier.

## Checks before a commit

Hooks guide one AI; this stops a bad commit whoever makes it. It is turned on per repository (and per submodule):

```bash
checks/install.sh ~/path/to/repository
checks/install.sh --uninstall ~/path/to/repository
```

- Looks at the staged files only: secrets, conflict markers, then the project's own prettier and eslint, `shellcheck` for
  `.sh` and `ruff` for `.py`. Nothing is rewritten.
- Install [gitleaks](https://github.com/gitleaks/gitleaks) for the secret scan (`mise use -g gitleaks`). Without it, only
  secret file names and the best-known kinds of token are caught.
- A tool that is missing, or slower than 20 seconds (`HARNESS_CHECK_SECONDS`), is named and lets the commit through.
- It writes only in `.git/hooks`. A pre-commit hook that was there is kept and runs first.
- Types, builds and tests are left to CI. `git commit --no-verify` skips the checks: that is the user's decision.

## Documentation that stays true

1. The rules ask that a change and its documents go in one commit.
2. Before a phase's commit, `python3 checks/docs.py --since HEAD <repository>` runs. It finds links and file
   names that lead nowhere and rule files over 200 lines, and lists the documents that name a changed file, to be read again.
   A `.docsignore` at the repository's root leaves records of the past out.
3. A planned `docs-cleanup` session does what no check can: repeated and outdated text. With
   [Orca](https://github.com/stablyai/orca), once a week, each time in a worktree of its own:

```bash
orca-ide automations create --name "Docs cleanup" --trigger weekly --day 0 --time 06:00 --provider claude \
  --repo path:<repository> --workspace-mode new-per-run --prompt "Use the docs-cleanup skill of the harness."
```

## At work

- `--only` installs what the company allows.
- Nothing is written into a repository: handoff notes are ignored through `.git/info/exclude`.
- This repository is public. Nothing from work, and nothing personal, is ever committed to it.

## Change it

```bash
for test in tests/*.test.sh; do bash "$test" & done; wait
```

`install.test.sh` works in a throwaway home folder.
