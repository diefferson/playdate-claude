#!/usr/bin/env python3
"""Conversa com o Playdate conectado por USB, pela porta serial.

    python3 test/device.py shot saida.png   captura a tela (400x240, 1 bit) em PNG
    python3 test/device.py btn a            simula um botão: a, b, up, down, left, right
    python3 test/device.py log 5            mostra por 5 s o que o app imprime

Feche o Playdate Simulator antes, pois ele ocupa a porta serial.
"""
import glob
import os
import select
import struct
import sys
import termios
import time
import tty
import zlib

W, H = 400, 240
ROW = W // 8
SIZE = ROW * H


def read_for(fd, seconds):
    data = b""
    end = time.time() + seconds
    while time.time() < end:
        ready, _, _ = select.select([fd], [], [], 0.1)
        if ready:
            chunk = os.read(fd, 65536)
            if chunk:
                data += chunk
    return data


def png(bits):
    raw = b"".join(b"\x00" + bits[y * ROW:(y + 1) * ROW] for y in range(H))

    def chunk(kind, body):
        return struct.pack(">I", len(body)) + kind + body + struct.pack(">I", zlib.crc32(kind + body))

    header = struct.pack(">IIBBBBB", W, H, 1, 0, 0, 0, 0)   # 1 bit, tons de cinza: 1 = branco
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b"")


def open_port():
    ports = sorted(glob.glob("/dev/cu.usbmodemPD*"))
    if not ports:
        sys.exit("Playdate não encontrado na USB.")
    fd = os.open(ports[0], os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
    tty.setraw(fd)
    termios.tcflush(fd, termios.TCIOFLUSH)
    read_for(fd, 0.3)                          # descarta o que estiver na fila
    return fd


def shot(out):
    fd = open_port()
    try:
        os.write(fd, b"screen\n")
        data = read_for(fd, 2.0)
    finally:
        os.close(fd)
    marker = data.find(b"~screen:\n")
    start = marker + len(b"~screen:\n") if marker >= 0 else max(0, len(data) - SIZE)
    bits = data[start:start + SIZE]
    if len(bits) < SIZE:
        sys.exit(f"Resposta curta do aparelho ({len(data)} bytes): {data[:60]!r}")
    with open(out, "wb") as f:
        f.write(png(bits))
    print(f"{out} gravado")


def button(name):
    fd = open_port()
    try:
        os.write(fd, f"btn {name}\n".encode())
        reply = read_for(fd, 0.4)
    finally:
        os.close(fd)
    print(f"botão {name}: {reply[:80]!r}")


def log(seconds):
    fd = open_port()
    try:
        sys.stdout.write(read_for(fd, seconds).decode("utf-8", "replace"))
    finally:
        os.close(fd)


def main():
    args = sys.argv[1:]
    if len(args) == 2 and args[0] == "shot":
        shot(args[1])
    elif len(args) == 2 and args[0] == "btn":
        button(args[1])
    elif len(args) == 2 and args[0] == "log":
        log(float(args[1]))
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main()
