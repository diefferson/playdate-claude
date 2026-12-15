#!/bin/sh
# Forwards a Claude Code hook event (JSON on stdin) to the Playdate bridge and prints the bridge's answer.
# Usage: hook.sh <seconds to wait>. With the bridge off it does nothing, and Claude carries on as usual.
DATA="${PLAYDATE_CLAUDE_HOME:-$HOME/.playdate-claude}"
# Port: the one the bridge wrote when it started; else the one in config.json; else the default.
PORT=$(cat "$DATA/port" 2>/dev/null)
case "$PORT" in '' | *[!0-9]*) PORT=$(sed -n 's/.*"port"[^0-9]*\([0-9][0-9]*\).*/\1/p' "$DATA/config.json" 2>/dev/null | head -1) ;; esac
case "$PORT" in '' | *[!0-9]*) PORT=8765 ;; esac
CURL=$(command -v curl || echo /usr/bin/curl)
"$CURL" -s -m "${1:-5}" -X POST -H 'Content-Type: application/json' --data-binary @- "http://127.0.0.1:$PORT/hook" 2>/dev/null
exit 0
