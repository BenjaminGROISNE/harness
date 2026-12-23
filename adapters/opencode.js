// The harness hooks inside opencode 2: linked into <config>/plugins/harness.js by install.sh.
import { check } from "./run-hooks.js"

export default {
  id: "harness",
  async setup(ctx) {
    await ctx.tool.hook("execute.before", (event) => {
      const why = check(event.tool, event.input, event.sessionID)
      if (why) throw new Error(why)
    })
  },
}
