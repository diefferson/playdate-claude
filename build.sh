#!/bin/sh
# Compila o app do Playdate. Precisa do Playdate SDK (https://play.date/dev/).
set -e
cd "$(dirname "$0")"

PDC="$(command -v pdc || true)"
if [ -z "$PDC" ]; then
    for dir in "$PLAYDATE_SDK_PATH" "$HOME/Developer/PlaydateSDK"; do
        if [ -n "$dir" ] && [ -x "$dir/bin/pdc" ]; then
            PDC="$dir/bin/pdc"
            break
        fi
    done
fi
if [ -z "$PDC" ]; then
    echo "Não achei o compilador 'pdc'. Instale o Playdate SDK em https://play.date/dev/" >&2
    echo "e rode de novo (ou defina PLAYDATE_SDK_PATH)." >&2
    exit 1
fi

# Grava o IP deste computador e o token em playdate/Source/config.lua.
node plugin/bridge/server.mjs --write-config "$@"

mkdir -p build
"$PDC" playdate/Source build/ClaudeRemote.pdx
(cd build && rm -f ClaudeRemote.pdx.zip && zip -qr ClaudeRemote.pdx.zip ClaudeRemote.pdx)

echo "Pronto: build/ClaudeRemote.pdx"
echo "Para instalar, envie build/ClaudeRemote.pdx.zip em https://play.date/account/sideload/"
