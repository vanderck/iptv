# Draws the Xtream TV app icon (an original design: a glossy graphite tile
# with a retro TV and a play symbol) and writes PNG + ICNS.
#
#   python3 Scripts/make-xtreamtv-icon.py <prefix>
#   -> <prefix>.png and <prefix>.icns   (needs Pillow)
#
# The app bundle uses Support/XtreamTV.icns; Support/XtreamTV-icon.png is the
# same artwork for previews.
import sys
from PIL import Image, ImageDraw, ImageFilter, ImageChops

S = 4096  # 4x supersampled 1024 canvas
def sc(v): return int(v * S / 1024)

def vgrad(w, h, top, bottom):
    g = Image.new("RGBA", (1, h))
    for y in range(h):
        t = y / (h - 1)
        g.putpixel((0, y), tuple(int(top[i] + (bottom[i] - top[i]) * t) for i in range(4)))
    return g.resize((w, h))

def rr_mask(box, r, size=(S, S)):
    m = Image.new("L", size, 0)
    ImageDraw.Draw(m).rounded_rectangle(box, radius=r, fill=255)
    return m

canvas = Image.new("RGBA", (S, S), (0, 0, 0, 0))

# Tile with drop shadow (macOS icon grid: 824 px tile, inset 100).
tile = (sc(100), sc(100), sc(924), sc(924))
radius = sc(185)
shadow = Image.new("RGBA", (S, S), (0, 0, 0, 0))
ImageDraw.Draw(shadow).rounded_rectangle(
    (tile[0], tile[1] + sc(14), tile[2], tile[3] + sc(14)), radius=radius, fill=(0, 0, 0, 120))
canvas = Image.alpha_composite(canvas, shadow.filter(ImageFilter.GaussianBlur(sc(18))))

mask = rr_mask(tile, radius)
body = vgrad(S, S, (78, 82, 92, 255), (14, 15, 19, 255))
canvas.paste(body, (0, 0), mask)

# Glossy top highlight, clipped to the tile.
gloss = vgrad(S, S, (255, 255, 255, 70), (255, 255, 255, 0))
gm = Image.new("L", (S, S), 0)
ImageDraw.Draw(gm).ellipse((sc(-150), sc(-520), sc(1174), sc(470)), fill=255)
gm = ImageChops.multiply(gm, mask)
canvas = Image.alpha_composite(canvas, Image.composite(gloss, Image.new("RGBA", (S, S)), gm))

# Thin rim light.
rim = Image.new("RGBA", (S, S), (0, 0, 0, 0))
ImageDraw.Draw(rim).rounded_rectangle(tile, radius=radius, outline=(255, 255, 255, 45), width=sc(4))
canvas = Image.alpha_composite(canvas, rim)

# Retro TV: antennae, cabinet, screen, play triangle.
d = ImageDraw.Draw(canvas)
silver = (225, 228, 235, 255)
cx = 512
d.line((sc(cx), sc(330), sc(cx - 95), sc(220)), fill=silver, width=sc(22))
d.line((sc(cx), sc(330), sc(cx + 95), sc(220)), fill=silver, width=sc(22))
for x in (cx - 95, cx + 95):
    d.ellipse((sc(x - 20), sc(200), sc(x + 20), sc(240)), fill=silver)

cab = (sc(250), sc(330), sc(774), sc(740))
cab_mask = rr_mask(cab, sc(70))
canvas.paste(vgrad(S, S, (240, 242, 247, 255), (176, 181, 192, 255)), (0, 0), cab_mask)

screen = (sc(292), sc(372), sc(732), sc(698))
scr_mask = rr_mask(screen, sc(48))
canvas.paste(vgrad(S, S, (44, 58, 92, 255), (10, 12, 22, 255)), (0, 0), scr_mask)
sg = Image.new("L", (S, S), 0)
ImageDraw.Draw(sg).ellipse((sc(200), sc(250), sc(820), sc(520)), fill=255)
sg = ImageChops.multiply(sg, scr_mask)
canvas = Image.alpha_composite(
    canvas, Image.composite(vgrad(S, S, (255, 255, 255, 46), (255, 255, 255, 0)), Image.new("RGBA", (S, S)), sg))

d = ImageDraw.Draw(canvas)
d.polygon([(sc(468), sc(468)), (sc(468), sc(602)), (sc(584), sc(535))], fill=(255, 255, 255, 255))

# Feet.
for x in (330, 650):
    d.rounded_rectangle((sc(x), sc(736), sc(x + 44), sc(772)), radius=sc(10), fill=(150, 155, 166, 255))

icon = canvas.resize((1024, 1024), Image.LANCZOS)
out = sys.argv[1]
icon.save(out + ".png")
icon.save(out + ".icns", sizes=[(16, 16), (32, 32), (64, 64), (128, 128), (256, 256), (512, 512), (1024, 1024)])
