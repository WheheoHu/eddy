#!/usr/bin/env bash
# Regenerates the macOS asset catalog and a standalone ICNS from the approved master.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MASTER="$ROOT/apple/Artwork/AppIcon.png"
APPICONSET="$ROOT/apple/Eddy/Assets.xcassets/AppIcon.appiconset"
EXPORT_DIR="$ROOT/build/icons"
ICONSET="$EXPORT_DIR/Eddy.iconset"

mkdir -p "$APPICONSET" "$ICONSET"

# Generate every size directly from the master, keeping its transparent padding.
for size in 16 32 128 256 512; do
  for scale in 1 2; do
    pixels=$((size * scale))
    suffix=""
    if [[ "$scale" == 2 ]]; then
      suffix="@2x"
    fi
    filename="icon_${size}x${size}${suffix}.png"
    sips --resampleHeightWidth "$pixels" "$pixels" "$MASTER" \
      --out "$APPICONSET/$filename" >/dev/null
    cp "$APPICONSET/$filename" "$ICONSET/$filename"
  done
done

{
  printf '{\n  "images": [\n'
  separator=""
  for size in 16 32 128 256 512; do
    for scale in 1 2; do
      suffix=""
      if [[ "$scale" == 2 ]]; then
        suffix="@2x"
      fi
      printf '%s    { "filename": "icon_%sx%s%s.png", "idiom": "mac", "scale": "%sx", "size": "%sx%s" }' \
        "$separator" "$size" "$size" "$suffix" "$scale" "$size" "$size"
      separator=$',\n'
    done
  done
  printf '\n  ],\n  "info": { "author": "xcode", "version": 1 }\n}\n'
} >"$APPICONSET/Contents.json"

iconutil --convert icns "$ICONSET" --output "$EXPORT_DIR/Eddy.icns"

echo "Generated macOS AppIcon assets in $APPICONSET"
echo "Exported $EXPORT_DIR/Eddy.icns"

# The Chrome extension's icons, from the same master. A browser's toolbar
# gives an icon 16 points, so the master's transparent margin is cut away
# first and the tile itself fills the square.
EXTENSION_ICONS="$ROOT/extensions/chrome/icons"
TILE="$EXPORT_DIR/extension-tile.png"
mkdir -p "$EXTENSION_ICONS"
master_side="$(sips -g pixelWidth "$MASTER" | awk '/pixelWidth/ {print $2}')"
tile_side=$((master_side * 82 / 100))
sips --cropToHeightWidth "$tile_side" "$tile_side" "$MASTER" --out "$TILE" >/dev/null
for pixels in 16 32 48 128; do
  sips --resampleHeightWidth "$pixels" "$pixels" "$TILE" \
    --out "$EXTENSION_ICONS/icon-$pixels.png" >/dev/null
done
echo "Wrote extension icons to $EXTENSION_ICONS"

ADMIN_ASSETS="$ROOT/crates/eddy-server/assets/admin"
mkdir -p "$ADMIN_ASSETS"
cp "$EXTENSION_ICONS/icon-32.png" "$ADMIN_ASSETS/icon-32.png"
cp "$EXTENSION_ICONS/icon-128.png" "$ADMIN_ASSETS/icon-128.png"
echo "Wrote admin icons to $ADMIN_ASSETS"

# PWA icons for the built-in web client (standard any-purpose icons, opaque
# Apple touch icon, and opaque safe-zone maskable icon for Android adaptive masks).
WEB_ASSETS="$ROOT/crates/eddy-server/assets/web"
mkdir -p "$WEB_ASSETS"
sips --resampleHeightWidth 192 192 "$TILE" --out "$WEB_ASSETS/icon-192.png" >/dev/null
sips --resampleHeightWidth 512 512 "$TILE" --out "$WEB_ASSETS/icon-512.png" >/dev/null

OPAQUE_MASTER="$EXPORT_DIR/web-opaque-512.bmp"
MASKABLE_SRC="$EXPORT_DIR/web-maskable-src.bmp"
sips --resampleHeightWidth 512 512 "$MASTER" --out "$EXPORT_DIR/web-512-rgba.png" >/dev/null
sips -s format bmp "$EXPORT_DIR/web-512-rgba.png" --out "$MASKABLE_SRC" >/dev/null
python3 - "$MASKABLE_SRC" "$OPAQUE_MASTER" <<'PY'
import struct, sys

src_path, dst_path = sys.argv[1], sys.argv[2]
with open(src_path, "rb") as f:
    data = bytearray(f.read())

off = struct.unpack_from("<I", data, 10)[0]
w, h = struct.unpack_from("<ii", data, 18)
bpp = struct.unpack_from("<H", data, 28)[0]
if bpp != 32:
    raise SystemExit(f"expected 32-bit BMP, got {bpp}")

# Composite onto the icon's deep navy tile color (#051d39) so iOS / Android
# adaptive masks never show white or black corners.
bg_r, bg_g, bg_b = 0x05, 0x1D, 0x39
stride = abs(w) * 4
for y in range(abs(h)):
    row_start = off + y * stride
    for x in range(abs(w)):
        i = row_start + x * 4
        b, g, r, a = data[i], data[i + 1], data[i + 2], data[i + 3]
        if a < 255:
            inv = 255 - a
            data[i] = (b * a + bg_b * inv + 127) // 255
            data[i + 1] = (g * a + bg_g * inv + 127) // 255
            data[i + 2] = (r * a + bg_r * inv + 127) // 255
            data[i + 3] = 255

with open(dst_path, "wb") as f:
    f.write(data)
PY
sips -s format png "$OPAQUE_MASTER" --out "$EXPORT_DIR/web-opaque-512.png" >/dev/null
# Apple touch icon (180x180, opaque, cropped to tile)
opaque_crop=$((512 * 82 / 100))
sips --cropToHeightWidth "$opaque_crop" "$opaque_crop" "$EXPORT_DIR/web-opaque-512.png" \
  --out "$EXPORT_DIR/web-opaque-tile.png" >/dev/null
sips --resampleHeightWidth 180 180 "$EXPORT_DIR/web-opaque-tile.png" \
  --out "$WEB_ASSETS/icon-180.png" >/dev/null
# Maskable 512x512: keep swirl comfortably inside the 80% safe circle
sips --resampleHeightWidth 448 448 "$EXPORT_DIR/web-opaque-512.png" \
  --out "$EXPORT_DIR/web-maskable-inner.png" >/dev/null
sips --padToHeightWidth 512 512 --padColor 051d39 "$EXPORT_DIR/web-maskable-inner.png" \
  --out "$WEB_ASSETS/icon-maskable-512.png" >/dev/null
echo "Wrote web PWA icons to $WEB_ASSETS"

