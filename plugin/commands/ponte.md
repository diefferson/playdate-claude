---
description: Show the state of the Playdate bridge; accepts "start", "stop", "pair" or "log"
argument-hint: "[start|stop|pair|log]"
allowed-tools: Bash(sh:*)
---

Run `sh "${CLAUDE_PLUGIN_ROOT}/scripts/bridge.sh" <action>`, where the action is the argument below or, with no argument, `status`. Accept only `status`, `start`, `stop`, `pair` and `log`; for any other value, say which actions are accepted and run nothing.

Argument: $ARGUMENTS

Report the result in one or two sentences, in the user's language (the script prints in Portuguese). If the bridge is down, say that `start` brings it up. Do not show the contents of `config.json` or the token.

For `pair`, show the address, port and code exactly as printed, each on its own line, and say they go into the app's "Pair" screen on the Playdate and stop working after the minutes shown.
