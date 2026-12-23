#!/usr/bin/env bash
# Isolated QA test backend + local byte-range media server + rich multi-type seed data.
#
# Usage:
#   scripts/dev-test-server.sh seed          Generate fixtures & seed build/test-server/data
#   scripts/dev-test-server.sh reset         Wipe build/test-server/ and re-seed from scratch
#   scripts/dev-test-server.sh serve         Start media server (:8789) + eddy-server (:8788)
#   scripts/dev-test-server.sh pairing-code [MIN]
#   scripts/dev-test-server.sh devices
#   scripts/dev-test-server.sh remove-device <ID>
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

TEST_DIR="${EDDY_TEST_SERVER_DIR:-$ROOT/build/test-server}"
DATA_DIR="$TEST_DIR/data"
MEDIA_DIR="$TEST_DIR/media"
FILES_DIR="$TEST_DIR/files"
ENV_FILE="$TEST_DIR/.env"
SERVER_PORT="${EDDY_TEST_SERVER_PORT:-8788}"
MEDIA_PORT="${EDDY_TEST_MEDIA_PORT:-8789}"
SERVER_BIND="${EDDY_TEST_SERVER_BIND:-0.0.0.0:${SERVER_PORT}}"
MEDIA_BIND="${EDDY_TEST_MEDIA_BIND:-0.0.0.0:${MEDIA_PORT}}"

detect_lan_host() {
  if [[ -n "${EDDY_TEST_LAN_HOST:-}" ]]; then
    printf '%s\n' "$EDDY_TEST_LAN_HOST"
    return
  fi
  if command -v ipconfig >/dev/null 2>&1; then
    local iface ip
    for iface in en0 en1 en2 en3 en4 en5 en6 en7 en8 en9; do
      ip="$(ipconfig getifaddr "$iface" 2>/dev/null || true)"
      if [[ -n "$ip" && "$ip" != 169.254.* ]]; then
        printf '%s\n' "$ip"
        return
      fi
    done
  elif command -v hostname >/dev/null 2>&1; then
    local ip
    ip="$(hostname -I 2>/dev/null | awk '{for (i=1; i<=NF; i++) if ($i !~ /^127\./ && $i !~ /^169\.254\./ && $i !~ /:/) {print $i; exit}}' || true)"
    if [[ -n "$ip" ]]; then
      printf '%s\n' "$ip"
      return
    fi
  fi
  printf '127.0.0.1\n'
}

LAN_HOST="$(detect_lan_host)"
MEDIA_BASE="http://${LAN_HOST}:${MEDIA_PORT}"
if [[ "$LAN_HOST" == "127.0.0.1" ]]; then
  ALLOWED_MEDIA_ORIGINS="$MEDIA_BASE"
else
  ALLOWED_MEDIA_ORIGINS="http://127.0.0.1:${MEDIA_PORT},${MEDIA_BASE}"
fi
MEDIA_BASE_FILE="$TEST_DIR/.media-base"

ensure_env() {
  mkdir -p "$DATA_DIR" "$MEDIA_DIR" "$FILES_DIR"
  if [[ ! -f "$ENV_FILE" ]]; then
    umask 077
    printf 'EDDY_DATA_DIR=%s\nEDDY_BIND=%s\nEDDY_MASTER_KEY=%s\nEDDY_ADMIN_PASSWORD=%s\nEDDY_REFRESH_MINUTES=15\nEDDY_ALLOWED_PRIVATE_MEDIA_ORIGINS=%s\n' \
      "$DATA_DIR" \
      "$SERVER_BIND" \
      "$(openssl rand -base64 32)" \
      "$(openssl rand -hex 12)" \
      "$ALLOWED_MEDIA_ORIGINS" \
      >"$ENV_FILE"
    chmod 600 "$ENV_FILE"
  else
    python3 - "$ENV_FILE" "$SERVER_BIND" "$ALLOWED_MEDIA_ORIGINS" "$SERVER_PORT" <<'PY'
import pathlib, sys

env_path = pathlib.Path(sys.argv[1])
server_bind = sys.argv[2]
wanted_origins = [o.strip() for o in sys.argv[3].split(",") if o.strip()]
server_port = sys.argv[4]

lines = env_path.read_text().splitlines()
out = []
saw_bind = False
saw_origins = False
for line in lines:
    if line.startswith("EDDY_BIND="):
        saw_bind = True
        current = line.split("=", 1)[1].strip()
        if current == f"127.0.0.1:{server_port}":
            out.append(f"EDDY_BIND={server_bind}")
        else:
            out.append(line)
    elif line.startswith("EDDY_ALLOWED_PRIVATE_MEDIA_ORIGINS="):
        saw_origins = True
        existing = [o.strip() for o in line.split("=", 1)[1].split(",") if o.strip()]
        for origin in wanted_origins:
            if origin not in existing:
                existing.append(origin)
        out.append("EDDY_ALLOWED_PRIVATE_MEDIA_ORIGINS=" + ",".join(existing))
    else:
        out.append(line)

if not saw_bind:
    out.append(f"EDDY_BIND={server_bind}")
if not saw_origins:
    out.append("EDDY_ALLOWED_PRIVATE_MEDIA_ORIGINS=" + ",".join(wanted_origins))

env_path.write_text("\n".join(out) + "\n")
PY
    chmod 600 "$ENV_FILE"
  fi
}

generate_fixtures() {
  mkdir -p "$MEDIA_DIR/media" "$MEDIA_DIR/pages" "$MEDIA_DIR/sites" "$FILES_DIR"
  python3 - "$MEDIA_DIR" "$FILES_DIR" "$MEDIA_BASE" <<'PY'
import os, struct, sys, zipfile, zlib

media_dir, files_dir, base_url = sys.argv[1], sys.argv[2], sys.argv[3].rstrip("/")

def png_chunk(kind: bytes, data: bytes) -> bytes:
    crc = zlib.crc32(kind + data) & 0xFFFFFFFF
    return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", crc)

def write_png(path: str, width: int, height: int, c1, c2, accent, stripe_idx: int):
    # Generate a crisp gradient with geometric band & border markers (fast, pure stdlib).
    raw = bytearray()
    for y in range(height):
        raw.append(0)
        fy = y / max(1, height - 1)
        in_border = y < 12 or y >= height - 12
        in_band = (height * 3 // 8) <= y <= (height * 5 // 8)
        for x in range(width):
            fx = x / max(1, width - 1)
            if in_border or x < 12 or x >= width - 12:
                r, g, b = accent
            elif in_band and ((x // 40 + stripe_idx) % 3 == 0):
                r = int(accent[0] * 0.85 + c1[0] * 0.15)
                g = int(accent[1] * 0.85 + c1[1] * 0.15)
                b = int(accent[2] * 0.85 + c1[2] * 0.15)
            else:
                r = int(c1[0] * (1.0 - fx) + c2[0] * fx)
                g = int(c1[1] * (1.0 - fy) + c2[1] * fy)
                b = int(c1[2] * (1.0 - (fx + fy) * 0.5) + c2[2] * ((fx + fy) * 0.5))
            raw.extend((r & 255, g & 255, b & 255))
    ihdr = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    data = b"\x89PNG\r\n\x1a\n" + png_chunk(b"IHDR", ihdr) + png_chunk(b"IDAT", zlib.compress(bytes(raw), 6)) + png_chunk(b"IEND", b"")
    with open(path, "wb") as f:
        f.write(data)

palettes = [
    ((28, 88, 168), (112, 194, 240), (245, 200, 72)),
    ((186, 56, 72), (242, 148, 92), (255, 240, 210)),
    ((26, 128, 102), (120, 214, 168), (240, 246, 150)),
    ((96, 62, 162), (192, 128, 232), (255, 212, 128)),
    ((210, 114, 42), (246, 206, 98), (52, 66, 94)),
    ((38, 72, 92), (104, 158, 178), (238, 124, 96)),
    ((146, 48, 110), (232, 122, 166), (252, 230, 160)),
    ((48, 116, 64), (168, 212, 112), (46, 58, 48)),
]

# 16 gallery & article PNGs with varied aspect ratios (scaled cleanly for fast generation).
dims = [(600, 400), (400, 550), (450, 450), (720, 300)]
for i in range(1, 17):
    p = os.path.join(media_dir, "media", f"photo-{i:02d}.png")
    if not os.path.exists(p):
        w, h = dims[(i - 1) % len(dims)]
        c1, c2, acc = palettes[(i - 1) % len(palettes)]
        write_png(p, w, h, c1, c2, acc, i)

# 4 video poster PNGs
for i in range(1, 5):
    p = os.path.join(media_dir, "media", f"clip-{i:02d}-poster.png")
    if not os.path.exists(p):
        c1, c2, acc = palettes[(i + 2) % len(palettes)]
        write_png(p, 640, 360, c1, c2, acc, i + 10)

# Clean static SVG diagram
svg_path = os.path.join(media_dir, "media", "diagram-01.svg")
with open(svg_path, "w", encoding="utf-8") as f:
    f.write("""<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 960 480" width="960" height="480">
  <rect width="960" height="480" rx="18" fill="#182230"/>
  <rect x="48" y="88" width="220" height="120" rx="12" fill="#2b5d8f"/>
  <text x="158" y="142" fill="#ffffff" font-family="sans-serif" font-size="22" text-anchor="middle">macOS / iOS / Duo</text>
  <text x="158" y="172" fill="#cce4ff" font-family="sans-serif" font-size="15" text-anchor="middle">SQLite + TextKit 2</text>
  <rect x="370" y="88" width="220" height="120" rx="12" fill="#2e7d63"/>
  <text x="480" y="142" fill="#ffffff" font-family="sans-serif" font-size="22" text-anchor="middle">eddy-server</text>
  <text x="480" y="172" fill="#d3f7e8" font-family="sans-serif" font-size="15" text-anchor="middle">HLC Sync v4 + Web</text>
  <rect x="692" y="88" width="220" height="120" rx="12" fill="#8f4a2b"/>
  <text x="802" y="142" fill="#ffffff" font-family="sans-serif" font-size="22" text-anchor="middle">Media Proxy</text>
  <text x="802" y="172" fill="#ffe1cc" font-family="sans-serif" font-size="15" text-anchor="middle">DNS Pin + Allowlist</text>
  <line x1="268" y1="148" x2="370" y2="148" stroke="#f5c848" stroke-width="4"/>
  <line x1="590" y1="148" x2="692" y2="148" stroke="#f5c848" stroke-width="4"/>
  <rect x="180" y="290" width="600" height="110" rx="12" fill="#243246"/>
  <text x="480" y="340" fill="#f5c848" font-family="sans-serif" font-size="20" text-anchor="middle">Local-First QA Sync Pipeline</text>
  <text x="480" y="372" fill="#cbd6e4" font-family="sans-serif" font-size="15" text-anchor="middle">Offline Queue • Atomic Keychain • Versioned Progress • Bounded Caches</text>
</svg>
""")

# Minimal valid animated GIF89a (6 frames, 160x100, uncompressed LZW clear/end blocks)
def write_animated_gif(path: str):
    w, h = 160, 100
    # 4-color global palette (2-bit)
    gct = bytes([
        24, 48, 86,
        240, 184, 64,
        48, 176, 132,
        220, 78, 96,
    ])
    out = bytearray(b"GIF89a")
    out += struct.pack("<HHBBB", w, h, 0x80 | 0x01, 0, 0)
    out += gct
    # NETSCAPE2.0 infinite loop extension
    out += b"\x21\xff\x0bNETSCAPE2.0\x03\x01\x00\x00\x00"
    for frame in range(6):
        # Graphic Control Extension: 15cs delay
        out += b"\x21\xf9\x04\x00" + struct.pack("<H", 15) + b"\x00\x00"
        out += b"\x2c" + struct.pack("<HHHHB", 0, 0, w, h, 0)
        min_code_size = 2
        out.append(min_code_size)
        # Emit LZW with min_code_size=2 using clear code (4) every 3 pixels so code width stays 3 bits!
        pixels = []
        bar_x = (frame * 26) % w
        for y in range(h):
            for x in range(w):
                if bar_x <= x < bar_x + 28:
                    pixels.append((frame % 3) + 1)
                elif y % 20 < 4:
                    pixels.append(2)
                else:
                    pixels.append(0)
        # Pack 3-bit codes: reset with clear(4) every 3 pixels -> table never overflows 3 bits.
        bits = 0
        nbits = 0
        encoded = bytearray()
        def push_code(code: int):
            nonlocal bits, nbits
            bits |= (code << nbits)
            nbits += 3
            while nbits >= 8:
                encoded.append(bits & 0xFF)
                bits >>= 8
                nbits -= 8
        push_code(4)  # Clear
        for idx, px in enumerate(pixels):
            push_code(px)
            if (idx + 1) % 3 == 0:
                push_code(4)
        push_code(5)  # EOI
        if nbits > 0:
            encoded.append(bits & 0xFF)
        pos = 0
        while pos < len(encoded):
            chunk = encoded[pos:pos + 255]
            out.append(len(chunk))
            out += chunk
            pos += len(chunk)
        out.append(0)
    out.append(0x3B)
    with open(path, "wb") as f:
        f.write(out)

gif_path = os.path.join(media_dir, "media", "anim-01.gif")
if not os.path.exists(gif_path):
    write_animated_gif(gif_path)

# 6 feed site favicons & landing pages
for idx, slug in enumerate(["systems", "swift", "essays", "math", "photos", "motion"]):
    sdir = os.path.join(media_dir, "sites", slug)
    os.makedirs(sdir, exist_ok=True)
    ico = os.path.join(sdir, "favicon.png")
    if not os.path.exists(ico):
        c1, c2, acc = palettes[idx % len(palettes)]
        write_png(ico, 64, 64, c1, c2, acc, idx)
    with open(os.path.join(sdir, "index.html"), "w", encoding="utf-8") as f:
        f.write(f'<!doctype html><html><head><title>{slug}</title><link rel="icon" type="image/png" href="{base_url}/sites/{slug}/favicon.png"></head><body><h1>{slug}</h1></body></html>')

# Companion demo HTML pages for in-app browser & web-series prepare testing
pages = {
    "linked-essay.html": f"""<!doctype html><html><head><meta charset="utf-8"><title>Companion Live Web Essay (Page A)</title></head><body><article><h1>Companion Live Web Essay (Page A)</h1><p>This live web page is hosted by the local QA fixture server so you can test macOS and iOS in-app browser links completely offline.</p><p>Click through to <a href="{base_url}/pages/linked-second.html">Page B: Second Hop Navigation</a>, then test back gestures (including Duo focus-mode left-edge 30pt swipe).</p><p>On macOS, opening this linked page should start with summary hidden and translation set to Original.</p></article></body></html>""",
    "linked-second.html": f"""<!doctype html><html><head><meta charset="utf-8"><title>Second Hop Page (Page B)</title></head><body><article><h1>Second Hop Page (Page B)</h1><p>You navigated from Page A to Page B. Swiping from the left edge in Duo focus mode should navigate back to Page A without closing focus mode.</p><p><a href="{base_url}/pages/linked-essay.html">Back to Page A</a></p></article></body></html>""",
    "series-ch-1.html": "<!doctype html><html><head><meta charset=\"utf-8\"><title>Chapter 1: Operation Logs and HLCs</title></head><body><article><h1>Chapter 1: Operation Logs and HLCs</h1><p>Every change in Eddy enters the local operation log stamped with a hybrid logical clock before mutating state tables.</p><p>This chapter was pre-fetched during QA seeding so opening the series shows immediate content.</p></article></body></html>",
    "series-ch-2.html": "<!doctype html><html><head><meta charset=\"utf-8\"><title>Chapter 2: Immutable Content Versions</title></head><body><article><h1>Chapter 2: Immutable Content Versions</h1><p>Each edition of an article carries its own content hash so progress locators from a short summary never falsely finish a newly fetched full-text version.</p></article></body></html>",
    "series-ch-3.html": "<!doctype html><html><head><meta charset=\"utf-8\"><title>Chapter 3: Offline Queues and Backoff</title></head><body><article><h1>Chapter 3: Offline Queues and Backoff</h1><p>Offline queues coalesce safely inside single readwrite IndexedDB transactions and retry transient 500, 502, and 429 failures with exponential backoff.</p></article></body></html>",
    "series-ch-4.html": "<!doctype html><html><head><meta charset=\"utf-8\"><title>Chapter 4: On-Demand Preparation</title></head><body><article><h1>Chapter 4: On-Demand Preparation</h1><p>This chapter starts URL-only in the seeded database so Web GET /api/reader returns needs_prepare=true without writing, and POST /api/reader/{id}/prepare fetches it on demand.</p><p>Once prepared, it syncs cleanly across macOS, iOS, and Web.</p></article></body></html>",
    "series-ch-5.html": "<!doctype html><html><head><meta charset=\"utf-8\"><title>Chapter 5: Cross-Device Recovery</title></head><body><article><h1>Chapter 5: Cross-Device Recovery</h1><p>The final chapter verifies series completion, EPUB export staging, and clean disconnect/re-pair recovery when a device is revoked.</p></article></body></html>",
}
for name, html in pages.items():
    with open(os.path.join(media_dir, "pages", name), "w", encoding="utf-8") as f:
        f.write(html)

# Generate 2 real EPUB 3 books (with cover image + multi-chapter XHTML)
def write_epub(path: str, title: str, author: str, lang: str, cover_png_path: str, chapters):
    with open(cover_png_path, "rb") as cf:
        cover_bytes = cf.read()
    with zipfile.ZipFile(path, "w") as zf:
        zf.writestr("mimetype", "application/epub+zip", compress_type=zipfile.ZIP_STORED)
        zf.writestr("META-INF/container.xml", """<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
</container>""")
        zf.writestr("OEBPS/cover.png", cover_bytes, compress_type=zipfile.ZIP_DEFLATED)
        manifest_items = ['<item id="cover-img" href="cover.png" media-type="image/png" properties="cover-image"/>',
                          '<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>']
        spine_items = []
        nav_lis = []
        for idx, (ch_title, body_html) in enumerate(chapters, 1):
            fname = f"ch{idx:02d}.xhtml"
            manifest_items.append(f'<item id="ch{idx:02d}" href="{fname}" media-type="application/xhtml+xml"/>')
            spine_items.append(f'<itemref idref="ch{idx:02d}"/>')
            nav_lis.append(f'<li><a href="{fname}">{ch_title}</a></li>')
            zf.writestr(f"OEBPS/{fname}", f"""<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml" xml:lang="{lang}">
<head><title>{ch_title}</title></head>
<body><h1>{ch_title}</h1>{body_html}</body></html>""", compress_type=zipfile.ZIP_DEFLATED)
        zf.writestr("OEBPS/nav.xhtml", f"""<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
<head><title>Contents</title></head>
<body><nav epub:type="toc"><h1>Contents</h1><ol>{''.join(nav_lis)}</ol></nav></body></html>""", compress_type=zipfile.ZIP_DEFLATED)
        zf.writestr("OEBPS/content.opf", f"""<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="bookid">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:identifier id="bookid">urn:uuid:qa-{os.path.basename(path)}</dc:identifier>
    <dc:title>{title}</dc:title>
    <dc:creator>{author}</dc:creator>
    <dc:language>{lang}</dc:language>
    <meta property="dcterms:modified">2026-12-23T00:00:00Z</meta>
  </metadata>
  <manifest>{''.join(manifest_items)}</manifest>
  <spine>{''.join(spine_items)}</spine>
</package>""", compress_type=zipfile.ZIP_DEFLATED)

en_chapters = [
    (f"Chapter {i}: Designing Resilient Readers",
     f'<p><img src="cover.png" alt="Book illustration"/></p>' +
     "".join(f"<p>Section {i}.{k}: Local-first software keeps every action fast offline and converges deterministically once synced. "
             f"Use this multi-chapter EPUB to test chapter switching, TOC navigation, scroll anchoring, and PDF/EPUB export cancellation.</p>"
             for k in range(1, 9)))
    for i in range(1, 7)
]
write_epub(
    os.path.join(files_dir, "systems-reader-handbook.epub"),
    "Systems Reader Handbook",
    "Eddy Press",
    "en",
    os.path.join(media_dir, "media", "photo-01.png"),
    en_chapters,
)

zh_chapters = [
    (f"第 {i} 章：视觉排版与多端阅读札记",
     f'<p><img src="cover.png" alt="插图"/></p>' +
     "".join(f"<p>第 {i}.{k} 节：本书用于验证中文 EPUB 章节目录跳转、TextKit 2 长文平滑滚动、书架继续阅读以及跨端进度同步。"
             f"同时穿插 English 术语如 Hybrid Logical Clock 与 Keychain Dual-Slot Persistence 以便检查中英文混排效果。</p>"
             for k in range(1, 9)))
    for i in range(1, 6)
]
write_epub(
    os.path.join(files_dir, "visual-notes-zh.epub"),
    "视觉排版与阅读札记",
    "Eddy 编委会",
    "zh",
    os.path.join(media_dir, "media", "photo-02.png"),
    zh_chapters,
)

# Generate 2 real valid multi-page PDF 1.4 documents (pure stdlib)
def write_pdf(path: str, title: str, pages_text, landscape: bool = False):
    w, h = (792, 612) if landscape else (612, 792)
    objects = []
    def add_obj(body: bytes) -> int:
        objects.append(body)
        return len(objects)
    def pdf_esc(s: str) -> str:
        return s.replace("\\", "\\\\").replace("(", "\\(").replace(")", "\\)")
    font_id = add_obj(b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")
    bold_id = add_obj(b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica-Bold >>")
    page_ids = []
    pages_placeholder_id = add_obj(b"")  # patched below
    for idx, (heading, lines) in enumerate(pages_text, 1):
        stream_lines = [
            f"0.12 0.28 0.48 rg 48 {h - 90} {w - 96} 44 re f",
            f"1 1 1 rg BT /F2 16 Tf 64 {h - 74} Td ({pdf_esc(heading)}) Tj ET",
            "0.15 0.15 0.18 rg",
        ]
        y = h - 132
        for line in lines:
            stream_lines.append(f"BT /F1 12 Tf 60 {y} Td ({pdf_esc(line)}) Tj ET")
            y -= 24
        stream_lines.append(f"0.45 0.45 0.50 rg BT /F1 10 Tf 60 40 Td (Page {idx} / {len(pages_text)} - {pdf_esc(title)}) Tj ET")
        content = "\n".join(stream_lines).encode("latin-1", "replace")
        cid = add_obj(f"<< /Length {len(content)} >>\nstream\n".encode() + content + b"\nendstream")
        pid = add_obj(
            f"<< /Type /Page /Parent {pages_placeholder_id} 0 R /MediaBox [0 0 {w} {h}] "
            f"/Resources << /Font << /F1 {font_id} 0 R /F2 {bold_id} 0 R >> >> /Contents {cid} 0 R >>".encode()
        )
        page_ids.append(pid)
    kids = " ".join(f"{pid} 0 R" for pid in page_ids)
    objects[pages_placeholder_id - 1] = f"<< /Type /Pages /Kids [{kids}] /Count {len(page_ids)} >>".encode()
    info_id = add_obj(f"<< /Title ({pdf_esc(title)}) /Author (Eddy QA) >>".encode())
    catalog_id = add_obj(f"<< /Type /Catalog /Pages {pages_placeholder_id} 0 R >>".encode())

    out = bytearray(b"%PDF-1.4\n")
    offsets = [0]
    for i, body in enumerate(objects, 1):
        offsets.append(len(out))
        out += f"{i} 0 obj\n".encode() + body + b"\nendobj\n"
    xref_pos = len(out)
    out += f"xref\n0 {len(objects) + 1}\n0000000000 65535 f \n".encode()
    for off in offsets[1:]:
        out += f"{off:010d} 00000 n \n".encode()
    out += f"trailer\n<< /Size {len(objects) + 1} /Root {catalog_id} 0 R /Info {info_id} 0 R >>\nstartxref\n{xref_pos}\n%%EOF\n".encode()
    with open(path, "wb") as f:
        f.write(out)

write_pdf(
    os.path.join(files_dir, "architecture-paper.pdf"),
    "Local-First Sync and TextKit 2 Architecture Notes",
    [
        (f"Section {i}: Architecture & Sync Notes", [
            f"Page {i} of 8 - Local-First Sync and TextKit 2 Architecture Notes.",
            "Hybrid logical clocks preserve causal order across offline edits.",
            "Versioned progress locators guard against stale feed views finishing full text.",
            "Switch between native PDF view and Reflowed Text view to verify layout stability.",
            "Search and outline jump targets remain consistent across macOS, iOS, and Web.",
        ])
        for i in range(1, 9)
    ],
    landscape=False,
)

write_pdf(
    os.path.join(files_dir, "design-deck.pdf"),
    "Eddy Visual Layout & Duo Fold Field Deck",
    [
        (f"Slide {i}: Eddy Visual Layout & Duo Fold Field Deck", [
            f"Slide {i} of 6 - Flat two-tone surfaces and hinge-aligned Duo split panes.",
            "Verify landscape PDF viewing, page flipping, zoom, and reflow toggle.",
            "Confirm switching to text view never overwrites the saved PDF page locator.",
        ])
        for i in range(1, 7)
    ],
    landscape=True,
)
PY

  # Generate 4 real playable H.264 + AAC MP4 videos using ffmpeg (faststart for AVPlayer).
  if command -v ffmpeg >/dev/null 2>&1; then
    for i in 1 2 3 4; do
      local out="$MEDIA_DIR/media/clip-0${i}.mp4"
      if [[ ! -f "$out" ]]; then
        local dur=$((4 + i))
        local freq=$((330 + i * 70))
        ffmpeg -hide_banner -loglevel error -y \
          -f lavfi -i "testsrc2=size=640x360:rate=30:duration=${dur}" \
          -f lavfi -i "sine=frequency=${freq}:duration=${dur}" \
          -c:v libx264 -pix_fmt yuv420p -profile:v main -preset veryfast -crf 24 \
          -c:a aac -b:a 96k -movflags +faststart \
          "$out"
      fi
    done
  else
    echo "warning: ffmpeg not found; skipping MP4 video fixture generation" >&2
  fi
}

seed_db() {
  ensure_env
  generate_fixtures
  cargo build --locked -q -p eddy-server --example seed_qa
  "$ROOT/target/debug/examples/seed_qa" media-serve "$MEDIA_DIR" "$MEDIA_BIND" >/dev/null 2>&1 &
  local media_pid=$!
  trap 'kill "$media_pid" 2>/dev/null || true' RETURN
  curl -fsS --retry 10 --retry-connrefused --retry-delay 1 "http://127.0.0.1:${MEDIA_PORT}/health" >/dev/null 2>&1
  "$ROOT/target/debug/examples/seed_qa" seed "$DATA_DIR" "$MEDIA_BASE" "$FILES_DIR"
  printf '%s\n' "$MEDIA_BASE" >"$MEDIA_BASE_FILE"
  kill "$media_pid" 2>/dev/null || true
  wait "$media_pid" 2>/dev/null || true
  trap - RETURN
}

load_server_env() {
  local primary="${EDDY_SERVER_URL:-}" alias_url="${SERVER_URL:-}"
  set -a
  # shellcheck disable=SC1090
  source "$ENV_FILE"
  set +a
  # Keep shell overrides for each variable. Let eddy-server handle alias
  # precedence and validation, and never persist a detected IP across runs.
  if [[ "$primary" =~ [^[:space:]] ]]; then export EDDY_SERVER_URL="$primary"; fi
  if [[ "$alias_url" =~ [^[:space:]] ]]; then export SERVER_URL="$alias_url"; fi
  if [[ ! "${EDDY_SERVER_URL:-}${SERVER_URL:-}" =~ [^[:space:]] ]]; then
    export EDDY_SERVER_URL="http://${LAN_HOST}:${SERVER_PORT}"
  fi
}

serve_all() {
  ensure_env
  if [[ ! -f "$DATA_DIR/eddy.sqlite3" ]]; then
    seed_db
  fi
  cargo build --locked -q -p eddy-server --bin eddy-server --example seed_qa
  load_server_env

  echo "Eddy QA server:  http://${LAN_HOST}:${SERVER_PORT} (local: http://127.0.0.1:${SERVER_PORT}, bind: ${EDDY_BIND})"
  echo "QA media server: ${MEDIA_BASE} (bind: ${MEDIA_BIND})"
  if [[ -f "$MEDIA_BASE_FILE" ]]; then
    local seeded_base
    seeded_base="$(cat "$MEDIA_BASE_FILE")"
    if [[ "$seeded_base" != "$MEDIA_BASE" ]]; then
      echo "Note: seeded fixtures point to ${seeded_base}; run 'scripts/dev-test-server.sh reset' to re-seed for ${MEDIA_BASE}."
    fi
  fi

  "$ROOT/target/debug/examples/seed_qa" media-serve "$MEDIA_DIR" "$MEDIA_BIND" &
  MEDIA_PID=$!
  trap 'kill "$MEDIA_PID" 2>/dev/null || true' EXIT INT TERM
  "$ROOT/target/debug/eddy-server" serve
}

cmd="${1:-serve}"
shift || true
case "$cmd" in
  seed)
    seed_db
    ;;
  reset)
    rm -rf "$TEST_DIR"
    seed_db
    ;;
  serve)
    serve_all
    ;;
  pairing-code|devices|remove-device)
    ensure_env
    cargo build --locked -q -p eddy-server --bin eddy-server
    if [[ "$cmd" == pairing-code ]]; then load_server_env; fi
    EDDY_DATA_DIR="$DATA_DIR" "$ROOT/target/debug/eddy-server" "$cmd" "$@"
    ;;
  *)
    echo "usage: scripts/dev-test-server.sh [seed|reset|serve|pairing-code|devices|remove-device]" >&2
    exit 1
    ;;
esac
