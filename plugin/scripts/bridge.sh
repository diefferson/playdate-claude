#!/bin/sh
# Controls the Playdate bridge. Its messages are printed in Portuguese.
#   bridge.sh start    starts the bridge in the background, if it is not running yet
#   bridge.sh auto     the same, printing nothing (what the plugin runs when a session begins)
#   bridge.sh stop     stops the bridge
#   bridge.sh status   says whether the bridge is up and whether the Playdate is connected
#   bridge.sh log      shows the end of the bridge's log
# To stop the plugin from starting the bridge by itself, create a "no-autostart" file in the data folder.
ROOT=$(cd "$(dirname "$0")/.." && pwd)
DATA="${PLAYDATE_CLAUDE_HOME:-$HOME/.playdate-claude}"
LOG="$DATA/bridge.log"
# Port: the one the bridge wrote when it started; else the one in config.json; else the default.
PORT=$(cat "$DATA/port" 2>/dev/null)
case "$PORT" in '' | *[!0-9]*) PORT=$(sed -n 's/.*"port"[^0-9]*\([0-9][0-9]*\).*/\1/p' "$DATA/config.json" 2>/dev/null | head -1) ;; esac
case "$PORT" in '' | *[!0-9]*) PORT=8765 ;; esac
CURL=$(command -v curl || echo /usr/bin/curl)

status_json() { "$CURL" -s -m 1 "http://127.0.0.1:$PORT/status" 2>/dev/null; }

find_node() {
    command -v node 2>/dev/null && return
    for candidate in /opt/homebrew/bin/node /usr/local/bin/node "$HOME/.volta/bin/node" "$HOME"/.nvm/versions/node/*/bin/node; do
        if [ -x "$candidate" ]; then echo "$candidate"; return; fi
    done
}

start() {
    status_json >/dev/null && return 0
    mkdir -p "$DATA"
    NODE=$(find_node)
    if [ -z "$NODE" ]; then
        echo "$(date '+%Y-%m-%d %H:%M:%S') Node não encontrado: a ponte não foi iniciada." >> "$LOG"
        return 1
    fi
    if [ -f "$LOG" ] && [ "$(wc -c < "$LOG")" -gt 1000000 ]; then : > "$LOG"; fi
    # Its own session (detached), so the bridge keeps running after the hook and the Claude session end.
    "$NODE" -e 'const { spawn } = require("child_process"); const out = require("fs").openSync(process.argv[2], "a"); spawn(process.execPath, [process.argv[1]], { detached: true, stdio: ["ignore", out, out] }).unref();' "$ROOT/bridge/server.mjs" "$LOG"
}

# Waits for the bridge to answer (up to about 3 seconds).
wait_up() {
    for _ in 1 2 3 4 5 6 7 8 9 10; do status_json >/dev/null && return 0; sleep 0.3; done
    return 1
}

case "${1:-start}" in
    auto)
        # Waits for the bridge to come up so it already receives the session's first message.
        if [ ! -f "$DATA/no-autostart" ] && start; then wait_up; fi
        exit 0
        ;;
    start)
        if start; then
            wait_up
            if status_json >/dev/null; then echo "Ponte no ar (registro em $LOG)."; else echo "A ponte não subiu; veja $LOG." >&2; exit 1; fi
        else
            echo "Node não encontrado: instale o Node 18 ou mais novo." >&2
            exit 1
        fi
        ;;
    stop)
        PID=$(cat "$DATA/pid" 2>/dev/null)
        case "$PID" in '' | *[!0-9]*) echo "A ponte não está rodando."; exit 0 ;; esac
        kill "$PID" 2>/dev/null && echo "Ponte encerrada." || echo "A ponte não está rodando."
        ;;
    status)
        JSON=$(status_json)
        if [ -z "$JSON" ]; then echo "Ponte fora do ar."; exit 1; fi
        case "$JSON" in *'"playdate":true'*) echo "Ponte no ar na porta $PORT; Playdate conectado." ;; *) echo "Ponte no ar na porta $PORT; Playdate desconectado." ;; esac
        ;;
    log)
        tail -n 40 "$LOG" 2>/dev/null || echo "Ainda não há registro."
        ;;
    *)
        echo "uso: bridge.sh start|stop|status|log" >&2
        exit 2
        ;;
esac
