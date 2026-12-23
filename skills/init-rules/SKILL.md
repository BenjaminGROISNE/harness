---
name: init-rules
description: Set up a project for the harness - find its stack, write its build, test and check commands into its CLAUDE.md or AGENTS.md, and propose the tools that stack needs. Use when a project is new to these rules, or with /init-rules.
---

# init-rules

The working rules already load in every project (`rules.md`). This adds only what is particular to one project.

## 1. Read the project

```bash
cd "$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
ls; ls CLAUDE.md AGENTS.md .claude .codex 2>/dev/null
ls pom.xml build.gradle* settings.gradle* package.json Cargo.toml go.mod pyproject.toml ansible* Makefile 2>/dev/null
git submodule status 2>/dev/null | head
```

A command the project already names wins over a guess. One you cannot find: ask, never invent it.

## 2. Propose the stack's tools

Say what you would turn on for this project alone, and wait for the user's word. Never change the settings of every
project for one of them.

| Found | Propose |
|---|---|
| `pom.xml`, `build.gradle*` | `unused-imports` in the phase loop; the IDE's MCP server if they use one |
| `package.json` | its lint and type check commands |
| Ansible, or a live server | one agent at a time, no parallel worktrees; a dry run before each change |
| video work | the video plugins, turned on in this project's `.claude/settings.json` |

## 3. Write the section

In `CLAUDE.md`, or in `AGENTS.md` if that is the one the project has. If it has neither, create `AGENTS.md`, which every
AI reads but Claude Code, and a `CLAUDE.md` holding only `@AGENTS.md`.

```markdown
## Commands

- Build: `<command>`
- Test one module, or one test: `<command>`
- Check: `<lint or type check>`
- Whole build, once at a plan's end: `<command>`
```

- Drop a line the project has nothing for.
- The section exists already: show the differences and ask before replacing it.
- Never reorder or reword the rest of the file.
- A company's or a team's repository: show the text and write it only if the user says so.

## 4. Report

The file, the commands filled in, and what was turned on. Do not commit unless asked.
