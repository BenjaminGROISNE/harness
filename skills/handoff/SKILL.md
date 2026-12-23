---
name: handoff
description: Write or update the handoff note of the current branch (.handoff/<branch>.md), so a new session, or another AI, goes on from it without this conversation. Use at the end of a phase, after a commit in the middle of a phase, before /clear, or when asked to hand over. `/handoff done` removes the note when the work is finished.
---

# handoff

One note per branch, so two agents in two worktrees never share one. It stays on this computer: git ignores it.

## 1. Where

```bash
cd "$(git rev-parse --show-toplevel)"
branch=$(git symbolic-ref --short HEAD); echo ".handoff/${branch//\//-}.md"; git rev-parse --short HEAD; git status --short
exclude=$(git rev-parse --git-path info/exclude); grep -qx '.handoff/' "$exclude" 2>/dev/null && echo "ignored already"
```

The last CI run of the branch, when the project is on GitHub and `gh` is logged in:

```bash
gh run list --branch "$(git symbolic-ref --short HEAD)" --limit 5 --json workflowName,status,conclusion,headSha,url \
    --jq '.[] | "\(.headSha[:7]) \(.workflowName): \(if .status == "completed" then .conclusion else .status end) \(.url)"'
```

A result belongs to its commit: one for an older commit says nothing about the current one. Never push to get a result,
and don't wait for a run that is still going.

Not ignored already: add the line `.handoff/` to that exclude file. Never touch the project's `.gitignore`: the harness
leaves no trace in the repository, which matters in a company's.

## 2. What

Write it with the edit tool, over the old one. Under 40 lines: a reader who knows nothing of this conversation must be
able to go on.

```markdown
# Handoff: <branch>, <date and time>
Commit: <short hash>
Plan: <plan file>, phase <N> of <M> <done | in progress>
Done: <what works now, in behaviours>
Decided: <each choice the user made, marked (user), and each of yours that matters>
CI: <passed | failed: the job and its decisive line | still running | not run: the commit is not pushed>, for <short hash>
Not checked: <what was not run or tested, and why>
Not mine: <dirty files that belong to someone else>
Next: <the first action, with its file>
```

- Leave out a line that has nothing to say, except `Not checked`: write `nothing` there only if it is true.
- Uncommitted work of this session: name the files under `Done` or `Next`.
- Never a password, token or key, nor where one is stored beyond the file's name.

## 3. Report

One line: the note's path. `/handoff done`: delete this branch's note and say so.
