---
description: Show the state of the Playdate bridge; accepts "start", "stop" or "log"
argument-hint: "[start|stop|log]"
allowed-tools: Bash(sh:*)
---

Run `sh "${CLAUDE_PLUGIN_ROOT}/scripts/bridge.sh" <action>`, where the action is the argument below or, with no argument, `status`. Accept only `status`, `start`, `stop` and `log`; for any other value, say which actions are accepted and run nothing.

Argument: $ARGUMENTS

Report the result in one or two sentences, in the user's language (the script prints in Portuguese). If the bridge is down, say that `start` brings it up. Do not show the contents of `config.json` or the token.
