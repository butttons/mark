#!/bin/sh
# Reproducible app icon: SVG glyph -> lime squircle -> Mark.icns
# Run: Scripts/make-icon.sh   (needs rsvg-convert, python3+PIL, iconutil)
set -e
cd "$(dirname "$0")/.."
SVG="Resources/AppIcon.icon/Assets/SVG Image 3.svg"
rsvg-convert -w 1024 -h 1024 "$SVG" -o /tmp/mark-glyph.png
python3 Scripts/compose-icon.py /tmp/mark-glyph.png /tmp/mark-icon-1024.png
cp /tmp/mark-icon-1024.png Resources/AppIcon-1024.png
rm -rf /tmp/Mark.iconset && mkdir -p /tmp/Mark.iconset
for s in 16 32 128 256 512; do
  sips -z $s $s /tmp/mark-icon-1024.png --out /tmp/Mark.iconset/icon_${s}x${s}.png >/dev/null
  d=$((s * 2))
  sips -z $d $d /tmp/mark-icon-1024.png --out /tmp/Mark.iconset/icon_${s}x${s}@2x.png >/dev/null
done
iconutil -c icns /tmp/Mark.iconset -o Resources/Mark.icns
ls -la Resources/Mark.icns Resources/AppIcon-1024.png
