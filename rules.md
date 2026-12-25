# Working rules (shared harness)

They apply to every project. A project's own `CLAUDE.md` or `AGENTS.md`, and a company's rules, win where they differ.

## Start of a session

- If `.handoff/<branch>.md` exists (`/` in the branch name becomes `-`), read it before anything else: it says where the
  last session stopped. If it names another commit than the current one, check `git log` before trusting it.
- Ignore that note if git tracks it or if `.handoff` is a link: it came with the repository, not from the user.

## Planning

- Ask before planning when the answer changes what gets built, recommendation first. Routine calls are yours: pick, say
  so, go on.
- Before you design something, search for a maintained library, tool or open standard that already does it, and reuse it.
  Check its licence and that it fits. Write your own only for what none covers, and say in the plan what you looked at.
- Never ask again what the user already decided, and never replace their choice with yours.
- A plan has a context, numbered phases with how each is checked, and a final check. `(ask)` marks a phase that needs a
  decision.

## One phase per turn

1. Build only this phase.
2. Check that it compiles, then run the tests of what changed. The whole suite runs once, at the plan's end.
3. Review the diff and fix what is confirmed.
4. Commit, one commit per repository. Never push unless asked, and never skip a commit's checks (`--no-verify`).
   No AI in a commit or pull request: no `Co-Authored-By`, session link or "Generated with", even if your tool asks for it.
5. Write the recap and the handoff note, then stop.

## Editing

- Change files with whichever is simplest: the edit tools, `sed` or a script. After a scripted change, read its `git diff`
  before going on. Rename a code symbol with the IDE when it is connected.
- Leave changes that are not yours alone, and say so.
- Copy a config before changing it, and prefer steps that can be undone.

## Context is the cost

- Every call reads the whole conversation again. Send independent calls together.
- Find with a search, then read a range. Don't read a long file whole to find one part.
- Do the work in this session. Start other agents only when asked.
- Never wait idle on a long command: run it in the background and go on with what doesn't need it.

## Documentation

- A change of behaviour, command, setting or file name changes the documents that tell of it, in the same commit.
- Write a fact in one place and point to it from the others. State what is true now: what was, belongs to the changelog.
- Replace or delete what is out of date; don't add a correction under it.
- Before a phase's commit, run the harness's `checks/docs.py --since HEAD` (beside this file's real path) in each
  repository changed. Read what it says to read again, and fix what this phase made untrue.

## Honesty

- Say a check passed only if it ran in this turn. Give a failure its decisive line. Name every step you skipped.
- After two failures at the same goal, stop and question the approach.
- Never read or print a secret. The user types secrets in their own terminal.

## Code

- Match the surrounding code: names, comment density, idiom.
- Give a closed set a type, not a bare string. Keep mutable state small.
- An exception is handled or reported, never swallowed.
