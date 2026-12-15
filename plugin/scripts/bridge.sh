#!/bin/sh
# Controla a ponte do Playdate.
#   bridge.sh start    sobe a ponte em segundo plano, se ainda não estiver rodando
#   bridge.sh auto     o mesmo, sem imprimir nada (é o que o plugin roda quando uma sessão começa)
#   bridge.sh stop     encerra a ponte
#   bridge.sh status   diz se a ponte está no ar e se o Playdate está conectado
#   bridge.sh log      mostra o fim do registro da ponte
# Para o plugin não subir a ponte sozinho, crie o arquivo "no-autostart" na pasta de dados.
ROOT=$(cd "$(dirname "$0")/.." && pwd)
DATA="${PLAYDATE_CLAUDE_HOME:-$HOME/.playdate-claude}"
LOG="$DATA/bridge.log"
# Porta: a que a ponte gravou ao subir; senão a do config.json; senão a padrão.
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
    # Sessão própria (detached), para a ponte continuar depois que o hook e a sessão do Claude terminarem.
    "$NODE" -e 'const { spawn } = require("child_process"); const out = require("fs").openSync(process.argv[2], "a"); spawn(process.execPath, [process.argv[1]], { detached: true, stdio: ["ignore", out, out] }).unref();' "$ROOT/bridge/server.mjs" "$LOG"
}

# Espera a ponte responder (até uns 3 segundos).
wait_up() {
    for _ in 1 2 3 4 5 6 7 8 9 10; do status_json >/dev/null && return 0; sleep 0.3; done
    return 1
}

case "${1:-start}" in
    auto)
        # Espera a ponte subir para ela já receber a primeira mensagem da sessão.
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
