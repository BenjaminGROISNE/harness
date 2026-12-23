// The harness hooks inside Pi: linked into <agent folder>/extensions/harness.js by install.sh.
import { check } from "./run-hooks.js"

export default function (pi) {
  pi.on("tool_call", async (event, ctx) => {
    const reason = check(event.toolName, event.input, ctx?.sessionManager?.getSessionId?.(), ctx?.cwd)
    return reason ? { block: true, reason } : undefined
  })
}
