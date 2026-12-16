#!/bin/sh
# Reproducible site favicon: app icon -> favicon.ico + apple-touch-icon.png
# Run: Scripts/make-favicon.sh   (needs python3+PIL)
set -e
cd "$(dirname "$0")/.."
python3 - <<'EOF'
from PIL import Image
src = Image.open("Resources/AppIcon-1024.png").convert("RGBA")
src.save("workers/mark-site/favicon.ico", sizes=[(16, 16), (32, 32), (48, 48)])
src.resize((180, 180), Image.LANCZOS).save("workers/mark-site/apple-touch-icon.png")
EOF
ls -la workers/mark-site/favicon.ico workers/mark-site/apple-touch-icon.png
