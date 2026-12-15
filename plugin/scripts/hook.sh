#!/bin/sh
# Repassa à ponte do Playdate o evento do Claude Code (JSON na entrada padrão) e devolve a resposta dela.
# Uso: hook.sh <segundos de espera>. Com a ponte desligada não faz nada, e o Claude segue normalmente.
DATA="${PLAYDATE_CLAUDE_HOME:-$HOME/.playdate-claude}"
# Porta: a que a ponte gravou ao subir; senão a do config.json; senão a padrão.
PORT=$(cat "$DATA/port" 2>/dev/null)
case "$PORT" in '' | *[!0-9]*) PORT=$(sed -n 's/.*"port"[^0-9]*\([0-9][0-9]*\).*/\1/p' "$DATA/config.json" 2>/dev/null | head -1) ;; esac
case "$PORT" in '' | *[!0-9]*) PORT=8765 ;; esac
CURL=$(command -v curl || echo /usr/bin/curl)
"$CURL" -s -m "${1:-5}" -X POST -H 'Content-Type: application/json' --data-binary @- "http://127.0.0.1:$PORT/hook" 2>/dev/null
exit 0
