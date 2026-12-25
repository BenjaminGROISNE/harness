---
name: phase-recap
description: Write the end-of-phase recap — what changed (behaviours, commit hashes per repository), how it was verified, and what the user should test by hand. Use when a phase or a plan's last phase is finished and committed.
---

# phase-recap

Run after the phase is committed. The recap is the turn's last output; nothing is done after it. For a plan's last phase,
run the whole build first: earlier phases were committed on their own tests only.

## 0. The documents

They were checked before the phase's commit, as the rules ask. If they were not, do it now, in each repository the phase
changed, with the commit it started from (`docs.py` is in the harness's `checks` folder, two above this skill's real path):

```bash
python3 <harness>/checks/docs.py --since <commit> <repository>
```

Read each document it says to read again, where it names the changed file, and fix the words that are no longer true. This
late, the fix is a commit of its own; in a submodule, move the pointer again. Problems older than the phase go under
*Left open*.

## 1. Collect the commits

The commits this session made, in the root repository and in each submodule it moved:

```bash
cd "$(git rev-parse --show-toplevel)"
git log --format='%h %s' --since='<when the phase started>' --author="$(git config user.name)"
git submodule foreach --quiet 'git log --format="$sm_path %h %s" --since="<same>" 2>/dev/null' 2>/dev/null
git status --short
```

Uncommitted changes this session made: say so in the recap; never hide them. Uncommitted changes that are not
this session's: leave them, and list them under *Not mine*.

## 2. Write it

```markdown
Phase <N> is done. <one sentence: what the user can now do or what changed, and what was run to check it>.

**Changed**

| Repository | Commit | What |
|---|---|---|
| `<repo or module>` | `<hash>` | <behaviour, not a file list> |

- **<Behaviour>:** <what it does now, with `path:line` where useful>.
- **Verified:** <exact build and test commands and their result; a skipped check is said, with why>.
- **CI:** <the `CI` line of the handoff note, with the run's link; a red run is said even when an older commit caused it>.
- **Left open:** <review findings not fixed, follow-ups>.
- **Not mine:** <dirty files left alone>.

**To test**
- <the steps to see the change by hand: command, click path, input>.
- <what no manual step can reach, and how to reach it instead>.
```

Rules:

- Hashes are short (`%h`), one row per commit.
- Behaviours, not diffs: say what changed for the user, then where.
- Report failures and skipped steps plainly, with the decisive output line.
- The last phase of a plan restates both lists for the whole plan.

## 3. Hand over

Update the branch's note with the `handoff` skill before writing the recap: it also finds the CI result. When a next phase follows, end the recap with:

```
Next: phase <N+1>, <title>. Type /clear, then "proceed": the handoff note carries this over.
```

Every call re-reads the whole conversation, so the next phase is cheaper in an empty one. The last phase of a plan has no
such line: remove the note with `/handoff done` once its branch is merged.
