#!/usr/bin/env bash
# Render Pathem's app icon (the waypoint-pin P) and assemble Packaging/Pathem.icns.
set -euo pipefail
cd "$(dirname "$0")/.."

swift Packaging/makeicon.swift Packaging/AppIcon-1024.png

iconset=Packaging/AppIcon.iconset
rm -rf "$iconset"; mkdir -p "$iconset"
for s in 16 32 64; do
  swift Packaging/makeicon.swift "$iconset/small-$s.png" sunset --small "$s"
done
mv "$iconset/small-16.png" "$iconset/icon_16x16.png"
cp "$iconset/small-32.png" "$iconset/icon_16x16@2x.png"
mv "$iconset/small-32.png" "$iconset/icon_32x32.png"
mv "$iconset/small-64.png" "$iconset/icon_32x32@2x.png"
for s in 128 256 512; do
  d=$((s * 2))
  sips -z "$s" "$s" Packaging/AppIcon-1024.png --out "$iconset/icon_${s}x${s}.png" >/dev/null
  sips -z "$d" "$d" Packaging/AppIcon-1024.png --out "$iconset/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o Packaging/Pathem.icns
rm -rf "$iconset"
echo "wrote Packaging/Pathem.icns"
