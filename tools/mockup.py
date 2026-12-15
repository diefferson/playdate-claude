"""Places a Playdate screenshot (1-bit PNG, 400x240, as written by test/device.py) on a drawing of the device.
Usage: python3 tools/mockup.py screenshot.png output.png   (needs rsvg-convert: brew install librsvg)"""
import base64, struct, subprocess, sys, zlib

W, H, SCALE = 400, 240, 2
LIGHT, DARK = (0xB1, 0xAF, 0xA8), (0x31, 0x2F, 0x28)      # shades of the Playdate's reflective screen

def read_bits(path):
    data = open(path, "rb").read()
    assert data[:8] == b"\x89PNG\r\n\x1a\n"
    pos, idat, head = 8, b"", None
    while pos < len(data):
        size, kind = struct.unpack(">I4s", data[pos:pos + 8])
        body = data[pos + 8:pos + 8 + size]
        if kind == b"IHDR": head = struct.unpack(">IIBBBBB", body)
        if kind == b"IDAT": idat += body
        pos += 12 + size
    assert head[:4] == (W, H, 1, 0), head
    raw = zlib.decompress(idat)
    row = W // 8 + 1
    rows = []
    for y in range(H):
        line = raw[y * row:(y + 1) * row]
        assert line[0] == 0
        rows.append([(line[1 + x // 8] >> (7 - x % 8)) & 1 for x in range(W)])
    return rows

def rgb_png(rows):
    out = bytearray()
    for bits in rows:
        line = bytearray(b"\x00")
        for bit in bits:
            line += bytes(LIGHT if bit else DARK) * SCALE
        out += bytes(line) * SCALE
    def chunk(kind, body):
        return struct.pack(">I", len(body)) + kind + body + struct.pack(">I", zlib.crc32(kind + body))
    head = struct.pack(">IIBBBBB", W * SCALE, H * SCALE, 8, 2, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", head) + chunk(b"IDAT", zlib.compress(bytes(out), 9)) + chunk(b"IEND", b"")

SVG = """<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="1180" height="1090" viewBox="0 0 1180 1090">
  <defs>
    <filter id="shadow" x="-10%" y="-10%" width="120%" height="125%">
      <feGaussianBlur in="SourceAlpha" stdDeviation="16"/>
      <feOffset dy="14"/>
      <feComponentTransfer><feFuncA type="linear" slope="0.28"/></feComponentTransfer>
      <feMerge><feMergeNode/><feMergeNode in="SourceGraphic"/></feMerge>
    </filter>
    <linearGradient id="crank" x1="0" x2="1" y1="0" y2="0">
      <stop offset="0" stop-color="#8E9299"/><stop offset="0.45" stop-color="#D9DCE1"/><stop offset="1" stop-color="#9A9EA6"/>
    </linearGradient>
  </defs>
  <!-- docked crank, on the right side -->
  <rect x="1046" y="330" width="34" height="250" rx="12" fill="#6F737A"/>
  <rect x="1062" y="470" width="62" height="400" rx="26" fill="url(#crank)" stroke="#7B7F86" stroke-width="2"/>
  <rect x="1068" y="640" width="50" height="222" rx="22" fill="#FFC42E" stroke="#D9A000" stroke-width="2"/>
  <!-- body -->
  <g filter="url(#shadow)">
    <rect x="40" y="38" width="1010" height="1010" rx="60" fill="#E2A700"/>
    <rect x="40" y="30" width="1010" height="1006" rx="60" fill="#FFC42E"/>
  </g>
  <rect x="48" y="38" width="994" height="990" rx="54" fill="none" stroke="#FFD867" stroke-width="3" opacity="0.7"/>
  <!-- screen -->
  <rect x="100" y="92" width="890" height="560" rx="28" fill="#1B1A19"/>
  <rect x="140" y="132" width="810" height="484" rx="4" fill="#0E0D0C"/>
  <image x="145" y="134" width="800" height="480" xlink:href="data:image/png;base64,{image}"/>
  <!-- menu button -->
  <circle cx="1014" cy="118" r="15" fill="#E2A700"/>
  <circle cx="1014" cy="116" r="13" fill="#2A2927"/>
  <!-- d-pad -->
  <g transform="translate(262 846)">
    <path d="M-36,-116 h72 a14,14 0 0 1 14,14 v52 h52 a14,14 0 0 1 14,14 v72 a14,14 0 0 1 -14,14 h-52 v52 a14,14 0 0 1 -14,14 h-72 a14,14 0 0 1 -14,-14 v-52 h-52 a14,14 0 0 1 -14,-14 v-72 a14,14 0 0 1 14,-14 h52 v-52 a14,14 0 0 1 14,-14 z" fill="#E2A700" transform="translate(0 6)"/>
    <path d="M-36,-116 h72 a14,14 0 0 1 14,14 v52 h52 a14,14 0 0 1 14,14 v72 a14,14 0 0 1 -14,14 h-52 v52 a14,14 0 0 1 -14,14 h-72 a14,14 0 0 1 -14,-14 v-52 h-52 a14,14 0 0 1 -14,-14 v-72 a14,14 0 0 1 14,-14 h52 v-52 a14,14 0 0 1 14,-14 z" fill="#2A2927"/>
    <circle r="30" fill="#232220"/>
  </g>
  <!-- B and A buttons -->
  <circle cx="706" cy="886" r="66" fill="#E2A700"/><circle cx="706" cy="880" r="64" fill="#2A2927"/>
  <circle cx="880" cy="826" r="66" fill="#E2A700"/><circle cx="880" cy="820" r="64" fill="#2A2927"/>
  <text x="706" y="996" text-anchor="middle" font-family="Helvetica, Arial, sans-serif" font-weight="700" font-size="34" fill="#C28F00">B</text>
  <text x="880" y="936" text-anchor="middle" font-family="Helvetica, Arial, sans-serif" font-weight="700" font-size="34" fill="#C28F00">A</text>
</svg>
"""

def main(src, dst):
    image = base64.b64encode(rgb_png(read_bits(src))).decode()
    svg = SVG.replace("{image}", image)
    subprocess.run(["rsvg-convert", "-o", dst, "/dev/stdin"], input=svg.encode(), check=True)

if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2])
