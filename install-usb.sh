#!/bin/sh
# Instala o app no Playdate conectado por USB (desbloqueado) e o abre.
# Feche o Playdate Simulator antes: ele ocupa a porta serial do aparelho.
set -e
cd "$(dirname "$0")"

PDUTIL="$(command -v pdutil || true)"
if [ -z "$PDUTIL" ]; then
    for dir in "$PLAYDATE_SDK_PATH" "$HOME/Developer/PlaydateSDK"; do
        if [ -n "$dir" ] && [ -x "$dir/bin/pdutil" ]; then
            PDUTIL="$dir/bin/pdutil"
            break
        fi
    done
fi
if [ -z "$PDUTIL" ]; then
    echo "Não achei o 'pdutil' do Playdate SDK." >&2
    exit 1
fi

find_device() {
    ls /dev/cu.usbmodemPD* 2>/dev/null | head -1
}

DEV="$(find_device)"
if [ -z "$DEV" ]; then
    echo "Playdate não encontrado. Conecte por USB e desbloqueie o aparelho." >&2
    exit 1
fi

[ -d build/ClaudeRemote.pdx ] || ./build.sh

echo "Colocando o Playdate em modo disco ($DEV)..."
"$PDUTIL" "$DEV" datadisk

i=0
while [ ! -d /Volumes/PLAYDATE/Games ]; do
    i=$((i + 1))
    if [ "$i" -gt 60 ]; then
        echo "O disco do Playdate não apareceu em /Volumes/PLAYDATE." >&2
        exit 1
    fi
    sleep 1
done

echo "Copiando o app..."
mkdir -p /Volumes/PLAYDATE/Games/ClaudeRemote.pdx
cp -R build/ClaudeRemote.pdx/. /Volumes/PLAYDATE/Games/ClaudeRemote.pdx/
sync
diskutil eject /Volumes/PLAYDATE

echo "Aguardando o Playdate reiniciar..."
i=0
while [ -z "$(find_device)" ]; do
    i=$((i + 1))
    if [ "$i" -gt 90 ]; then
        echo "O Playdate não voltou. Abra o app 'Claude Remote' pelo menu do aparelho." >&2
        exit 1
    fi
    sleep 1
done
sleep 4

"$PDUTIL" "$(find_device)" run /Games/ClaudeRemote.pdx
echo "Instalado e aberto. No aparelho, aceite o pedido de acesso à rede."
