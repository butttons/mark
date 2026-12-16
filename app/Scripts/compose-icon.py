#!/usr/bin/env python3
"""Compose the Mark app icon: lime gradient squircle + cursor glyph.

Matches the Icon Composer design in Resources/AppIcon.icon (lime
automatic-gradient, cursor glyph, translucent). Input: 1024px glyph PNG
with alpha (black glyph from rsvg-convert). Output: 1024px icon PNG.
"""
import sys
from PIL import Image, ImageDraw

src, dst = sys.argv[1], sys.argv[2]
S = 1024

# Lime gradient, vertical (Icon Composer orientation top -> 70%).
top = (226, 255, 92)
bot = (168, 228, 18)
grad = Image.new("RGBA", (S, S))
d = ImageDraw.Draw(grad)
for y in range(S):
    t = y / (S - 1)
    c = tuple(int(top[i] + (bot[i] - top[i]) * t) for i in range(3)) + (255,)
    d.line([(0, y), (S, y)], fill=c)

mask = Image.new("L", (S, S), 0)
ImageDraw.Draw(mask).rounded_rectangle([0, 0, S, S], radius=int(S * 0.225), fill=255)
bg = Image.new("RGBA", (S, S), (0, 0, 0, 0))
bg.paste(grad, (0, 0), mask)

g = Image.open(src).convert("RGBA")
bbox = g.split()[3].getbbox()
assert bbox, "glyph has no alpha"
gw, gh = bbox[2] - bbox[0], bbox[3] - bbox[1]
target = int(S * 0.60)
scale = min(target / gw, target / gh)
nw, nh = int(gw * scale), int(gh * scale)
crop = g.crop(bbox).resize((nw, nh), Image.LANCZOS)

# Recolor glyph to near-black, keep alpha.
black = Image.new("RGBA", (nw, nh), (20, 20, 20, 255))
glyph = Image.new("RGBA", (nw, nh), (0, 0, 0, 0))
glyph.paste(black, (0, 0), crop.split()[3])
bg.alpha_composite(glyph, ((S - nw) // 2, (S - nh) // 2))
bg.save(dst)
print(f"wrote {dst}")
