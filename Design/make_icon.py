from PIL import Image, ImageDraw, ImageFont
S = 4096
img = Image.new("RGB", (S, S), "#FFFFFF")
d = ImageDraw.Draw(img)
k = S / 500.0
SC, OX, OY = 0.80, 120, 85
def P(x, y): return ((OX + (x - 75) * SC) * k, (OY + (y - 63) * SC) * k)

L = [(220.5,75.5),(220.5,279.5),(424.5,279.5),(424.5,424.5),(75.5,424.5),(75.5,75.5)]
def offset(poly, o):
    xs = sorted(set(p[0] for p in poly)); ys = sorted(set(p[1] for p in poly))
    out = []
    for (x, y) in poly:
        dx = -o if x == min(xs) else (o if x == max(xs) else 0)
        dy = -o if y == min(ys) else (o if y == max(ys) else 0)
        out.append((x + dx, y + dy))
    return out
outer = [(220.5+12.5,75.5-12.5),(220.5+12.5,279.5-12.5),(424.5+12.5,279.5-12.5),(424.5+12.5,424.5+12.5),(75.5-12.5,424.5+12.5),(75.5-12.5,75.5-12.5)]
inner = [(220.5-12.5,75.5+12.5),(220.5-12.5,279.5+12.5),(424.5-12.5,279.5+12.5),(424.5-12.5,424.5-12.5),(75.5+12.5,424.5-12.5),(75.5+12.5,75.5+12.5)]
d.polygon([P(*p) for p in outer], fill="#00CA4A")
d.polygon([P(*p) for p in inner], fill="#06581F")

arrow = [(347,166.563),(380.602,132.962),(398.279,150.64),(334.919,214),(409,214),(409,239),(261,239),(261,214),(334.36,214),(271,150.64),(288.678,132.962),(322,166.284),(322,91),(347,91)]
d.polygon([P(*p) for p in arrow], fill="#06581F")

font = ImageFont.truetype("/System/Library/Fonts/SFNS.ttf", int(150 * k))
try: font.set_variation_by_name("Bold")
except Exception: pass
bx = P(75 - 12.5, 0)[0]
by = P(0, 424.5 + 12.5)[1]
l, t, r, b = d.textbbox((0, 0), "e", font=font)
gap = 14 * k
d.text((bx - gap - r, by - b), "e", font=font, fill="#000000")

img.resize((1024, 1024), Image.LANCZOS).save("AppIcon.png")

full = img.convert("L").point(lambda v: 255 if v < 250 else 0)
bbox = full.getbbox()
group = img.crop(bbox)
target = int(S * 0.74)
scale = target / max(group.size)
group = group.resize((int(group.size[0] * scale), int(group.size[1] * scale)), Image.LANCZOS)
canvas = Image.new("RGB", (S, S), "#FFFFFF")
canvas.paste(group, ((S - group.size[0]) // 2, (S - group.size[1]) // 2))
canvas.resize((1024, 1024), Image.LANCZOS).save("AppIcon.png")
