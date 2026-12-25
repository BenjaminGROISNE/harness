// Runs the harness hooks for an AI that has no shell hooks of its own (opencode, Pi).
import { spawnSync } from "node:child_process"
import { realpathSync } from "node:fs"
import { dirname, join } from "node:path"
import { fileURLToPath } from "node:url"

const hooks = join(dirname(realpathSync(fileURLToPath(import.meta.url))), "..", "hooks")

// The hook's reason for refusing, or undefined. A hook that cannot run never blocks the work.
function refusal(script, call) {
  // Set only inside Claude Code, where the guard may ask. Here nobody would be asked, so it must refuse.
  const { CLAUDE_PROJECT_DIR, ...env } = process.env
  const run = spawnSync("bash", [join(hooks, script)], { input: JSON.stringify(call), encoding: "utf8", timeout: 5000, env })
  try {
    const answer = JSON.parse(run.stdout).hookSpecificOutput
    return answer.permissionDecision === "deny" ? answer.permissionDecisionReason : undefined
  } catch {
    return undefined
  }
}

// Why the harness refuses this tool call, or undefined when it may run.
export function check(tool, input, session, cwd = process.cwd()) {
  const base = { session_id: session, cwd }
  if (typeof input?.command === "string") {
    const call = { ...base, tool_name: "Bash", tool_input: { command: input.command } }
    return refusal("guard.sh", call) ?? refusal("no-inplace-edit.sh", call) ?? refusal("read-range-hint.sh", call)
  }
  const path = input?.filePath ?? input?.path
  if (tool === "grep") {
    return refusal("guard.sh", { ...base, tool_name: "Grep", tool_input: { path, glob: input?.glob ?? input?.include } })
  }
  if (tool === "read" && typeof path === "string") {
    const { offset, limit } = input
    const call = { ...base, tool_name: "Read", tool_input: { file_path: path, offset, limit } }
    return refusal("guard.sh", call) ?? refusal("read-range-hint.sh", call)
  }
  return undefined
}
