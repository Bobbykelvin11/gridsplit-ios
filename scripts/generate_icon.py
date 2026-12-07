"""Draws the GridSplit icon: a 3x2 grid of tall (9:16) tiles on a blue gradient -> AppIcon-1024.png."""
import os
from PIL import Image, ImageDraw, ImageFilter

OUT = os.path.join(os.path.dirname(__file__), "..", "GridSplit", "Assets.xcassets", "AppIcon.appiconset", "AppIcon-1024.png")
S = 2048
top, bot = (30, 150, 255), (90, 60, 230)
grad = Image.linear_gradient("L").resize((S, S))
img = Image.composite(Image.new("RGB", (S, S), bot), Image.new("RGB", (S, S), top), grad).convert("RGBA")
glow = Image.new("RGBA", (S, S), (0, 0, 0, 0))
ImageDraw.Draw(glow).ellipse([S * .05, -S * .15, S * .95, S * .5], fill=(255, 255, 255, 60))
img = Image.alpha_composite(img, glow.filter(ImageFilter.GaussianBlur(200)))

cols, gap = 3, S * 0.035
tw = S * 0.20
th = tw * 16 / 9
total_w = cols * tw + (cols - 1) * gap
x0 = (S - total_w) / 2
y0 = (S - th) / 2
shadow = Image.new("RGBA", (S, S), (0, 0, 0, 0))
sd = ImageDraw.Draw(shadow)
tiles = Image.new("RGBA", (S, S), (0, 0, 0, 0))
td = ImageDraw.Draw(tiles)
tints = [(255, 255, 255, 255), (235, 245, 255, 255), (215, 232, 255, 255)]
for i in range(cols):
    x = x0 + i * (tw + gap)
    r = int(S * .03)
    sd.rounded_rectangle([x, y0 + S * .012, x + tw, y0 + th + S * .012], r, fill=(10, 10, 80, 150))
    layer = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    ld = ImageDraw.Draw(layer)
    ld.rectangle([x, y0, x + tw, y0 + th], fill=tints[i])
    ld.ellipse([x + tw * .58, y0 + th * .12, x + tw * .86, y0 + th * .12 + tw * .28], fill=(255, 190, 70, 255))
    ld.polygon([(x - 2, y0 + th * .72), (x + tw * .45, y0 + th * .52), (x + tw + 2, y0 + th * .74), (x + tw + 2, y0 + th + 2), (x - 2, y0 + th + 2)], fill=(70, 130, 220, 255))
    m = Image.new("L", (S, S), 0)
    ImageDraw.Draw(m).rounded_rectangle([x, y0, x + tw, y0 + th], r, fill=255)
    tiles = Image.composite(layer, tiles, m) if False else Image.alpha_composite(tiles, Image.composite(layer, Image.new("RGBA", (S, S), (0, 0, 0, 0)), m))
img = Image.alpha_composite(img, shadow.filter(ImageFilter.GaussianBlur(40)))
img = Image.alpha_composite(img, tiles)
img = img.convert("RGB").resize((1024, 1024), Image.LANCZOS)
os.makedirs(os.path.dirname(OUT), exist_ok=True)
img.save(OUT, "PNG")
print("wrote", OUT)
