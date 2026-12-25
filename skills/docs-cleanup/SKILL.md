---
name: docs-cleanup
description: Tidy a project's documentation on a branch of its own — fix what the check finds, remove what is repeated or out of date, shorten the rule files. Use for a planned cleanup session, or when asked to clean up or refactor the docs.
---

# docs-cleanup

One pass over the documents of one repository. It changes documents only, never code. Nobody may be watching: what needs the
user is asked, and waits.

## 1. A branch

If `git branch --all --no-merged <main> --list '*docs/cleanup-*'` names one, say so and stop: two of them would conflict.

Otherwise make `docs/cleanup-<date>` from the main branch, also when this session was started in a worktree of its own: the
next session finds this one by that name. With changes that are not yours in the tree, make a worktree for it.

## 2. What is wrong

```bash
python3 <harness>/checks/docs.py     # the harness's `checks` folder is two above this skill's real path
lychee --no-progress '**/*.md'       # web links; skip it when it is not installed, and say so
git log --oneline <last commit that touched the docs>..HEAD
```

Then read the rule files and the README, and look for: the same fact in two places, a fact the code contradicts, a "for now"
that has passed, a document nothing links to.

## 3. Fix it

- Check each statement against the code before you change it. When the code and the document differ, the code says what is
  true, unless the document is a rule.
- Keep one copy of a fact, where a reader looks for it first, and link to it.
- A record of the past (changelog, dated plan or spec) stays as it was written.
- A `.docsignore` at the root, one glob a line, leaves a record out of the check. Never list a living document there.

**Ask the user first**, with your question tool, before you: drop or change a decision or its reason; change what a rule asks
for; delete a whole document. Moving or rewording a rule with the same meaning needs no question. Put all of it in one
question, after everything else is committed: nobody may answer for days.

## 4. Finish

1. Run the check again, and commit in small commits, one subject each. Never merge or push them.
2. Say, in ten lines at most: the branch, what was removed or merged, what waits for the user, and what the check still
   finds.
3. Ask the one question, if there is one. Do and commit what the user agrees to; leave the rest as it is.
