#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
OUT=".build/brand"
ICONSET="$OUT/Dikyo.iconset"
mkdir -p "$ICONSET"
sips -s format png Resources/Brand/DikyoIcon.svg --out "$OUT/DikyoIcon.png" >/dev/null
sips -s format png Resources/Brand/DikyoMark.svg --out "$OUT/DikyoMark.png" >/dev/null
for size in 16 32 128 256 512; do
  sips -z "$size" "$size" "$OUT/DikyoIcon.png" --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
  retina=$((size * 2))
  sips -z "$retina" "$retina" "$OUT/DikyoIcon.png" --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$OUT/AppIcon.icns"
