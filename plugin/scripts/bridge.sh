#!/bin/sh
# Controls the Playdate bridge. Its messages are printed in Portuguese.
#   bridge.sh start    starts the bridge in the background, if it is not running yet
#   bridge.sh auto     the same, printing nothing (what the plugin runs when a session begins)
#   bridge.sh stop     stops the bridge
#   bridge.sh status   says whether the bridge is up and whether the Playdate is connected
#   bridge.sh pair     opens pairing for 5 minutes and prints the address and code to enter on the Playdate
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
    pair)
        if ! start; then echo "Node não encontrado: instale o Node 18 ou mais novo." >&2; exit 1; fi
        wait_up
        JSON=$("$CURL" -s -m 5 -X POST "http://127.0.0.1:$PORT/pair" 2>/dev/null)
        field() { printf '%s' "$JSON" | sed -n "s/.*\"$1\":\"\{0,1\}\([^\",}]*\).*/\1/p"; }
        CODE=$(field code)
        if [ -z "$CODE" ]; then
            case "$JSON" in
                '') echo "A ponte não respondeu; veja $LOG." >&2 ;;
                *'sem rede'*) echo "Este computador não está numa rede: conecte ao Wi-Fi e tente de novo." >&2 ;;
                *) echo "Esta ponte é de uma versão sem pareamento: encerre-a (bridge.sh stop) e tente de novo." >&2 ;;
            esac
            exit 1
        fi
        echo "Pareamento aberto por $(field minutes) minutos. No Playdate, na tela \"Parear\" do app:"
        echo "  endereço: $(field host)"
        echo "  porta:    $(field port)"
        echo "  código:   $CODE"
        case "$JSON" in *'"usb":true'*) echo "O Playdate está na USB: enviei o endereço e o código, e o app pareia sozinho se estiver aberto." ;; esac
        ;;
    log)
        tail -n 40 "$LOG" 2>/dev/null || echo "Ainda não há registro."
        ;;
    *)
        echo "uso: bridge.sh start|stop|status|pair|log" >&2
        exit 2
        ;;
esac
