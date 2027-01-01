#!/usr/bin/env python3
"""Generate the Shorts Studio AI launcher icons. Requires Pillow."""

from pathlib import Path

from PIL import Image, ImageChops, ImageDraw, ImageFilter, ImageFont

SIZE = 1024
APP = Path(__file__).resolve().parent.parent / "app"
RES = APP / "android/app/src/main/res"
CRIMSON, PURPLE, CYAN = (255, 38, 92), (150, 70, 255), (20, 225, 255)
# Launcher icon edge in px per density; adaptive layers are 108/48 of it.
DENSITIES = {"mdpi": 48, "hdpi": 72, "xhdpi": 96, "xxhdpi": 144, "xxxhdpi": 192}
FONTS = (
    "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf",
    "/usr/share/fonts/truetype/liberation/LiberationSans-Bold.ttf",
    "DejaVuSans-Bold.ttf",
    "arialbd.ttf",
)


def gradient(stops, vertical=False):
    strip = Image.new("RGB", (SIZE, 1))
    for x in range(SIZE):
        pos = x / (SIZE - 1) * (len(stops) - 1)
        i = min(int(pos), len(stops) - 2)
        t = pos - i
        strip.putpixel((x, 0), tuple(round(a + (b - a) * t) for a, b in zip(stops[i], stops[i + 1])))
    image = strip.resize((SIZE, SIZE))
    return image.transpose(Image.Transpose.ROTATE_270) if vertical else image


def paint(canvas, mask, fill, opacity=1.0):
    layer = (fill if isinstance(fill, Image.Image) else Image.new("RGB", canvas.size, fill)).convert("RGBA")
    layer.putalpha(mask.point(lambda v: round(v * opacity)))
    canvas.alpha_composite(layer)


def glow(canvas, mask, fill, radius, opacity):
    paint(canvas, mask.filter(ImageFilter.GaussianBlur(radius)), fill, opacity)


def background():
    canvas = Image.new("RGBA", (SIZE, SIZE), (13, 15, 20, 255))
    # Carbon-fibre weave
    weave = ImageDraw.Draw(canvas)
    cell = 16
    for row in range(SIZE // cell):
        for col in range(SIZE // cell):
            horizontal = (row + col) % 2
            for i in range(cell):
                shade = 16 + int(15 * (1 - abs(i - cell / 2) / (cell / 2)))
                x, y = col * cell, row * cell
                line = (x, y + i, x + cell - 1, y + i) if horizontal else (x + i, y, x + i, y + cell - 1)
                weave.line(line, fill=(shade, shade + 1, shade + 6, 255))
    for color, center, radius in ((CRIMSON, (80, 90), 330), (PURPLE, (940, 150), 300), (CYAN, (900, 950), 340)):
        spot = Image.new("L", canvas.size)
        x, y = center
        ImageDraw.Draw(spot).ellipse((x - radius, y - radius, x + radius, y + radius), fill=255)
        glow(canvas, spot, color, 150, 0.36)
    return canvas


def emblem():
    canvas = Image.new("RGBA", (SIZE, SIZE))
    accent = gradient((CRIMSON, PURPLE, CYAN))

    ring = Image.new("L", canvas.size)
    ImageDraw.Draw(ring).ellipse((342, 192, 682, 532), outline=255, width=20)
    glow(canvas, ring, accent, 30, 1.0)
    paint(canvas, ring, accent)

    play = Image.new("L", canvas.size)
    draw = ImageDraw.Draw(play)
    points = [(455, 282), (455, 442), (595, 362)]
    draw.polygon(points, fill=255)
    draw.line(points + points[:2], fill=255, width=26, joint="curve")
    glow(canvas, play, accent, 24, 1.0)
    paint(canvas, ImageChops.offset(play, 8, 10), (45, 10, 70))
    paint(canvas, play, gradient(((255, 255, 255), (190, 200, 225)), vertical=True))
    return canvas


def load_font(width):
    for name in FONTS:
        try:
            probe = ImageFont.truetype(name, 200)
        except OSError:
            continue
        return ImageFont.truetype(name, int(200 * width / probe.getlength("SHORTS")))
    raise SystemExit("No bold TrueType font found; install fonts-dejavu-core.")


def lettering():
    canvas = Image.new("RGBA", (SIZE, SIZE))
    font = load_font(800)
    text = Image.new("L", canvas.size)
    ImageDraw.Draw(text).text((512, 700), "SHORTS", font=font, fill=255, anchor="mm")

    glow(canvas, text, gradient((CRIMSON, PURPLE, CYAN)), 34, 1.0)
    glow(canvas, ImageChops.offset(text, 12, 30), (0, 0, 0), 12, 0.85)
    # Extruded sides, darkest layer furthest back
    for depth in range(24, 0, -1):
        side = gradient((CRIMSON, PURPLE, CYAN)).point(lambda v: int(v * (0.75 - depth * 0.02)))
        paint(canvas, ImageChops.offset(text, depth // 3, depth), side)

    left, top, right, bottom = text.getbbox()
    face = Image.new("RGB", (1, SIZE))
    metal = ((0.0, 255), (0.42, 205), (0.52, 115), (0.72, 215), (1.0, 248))
    for y in range(SIZE):
        t = min(max((y - top) / (bottom - top), 0), 1)
        for (a, va), (b, vb) in zip(metal, metal[1:]):
            if a <= t <= b:
                v = va + (vb - va) * (t - a) / (b - a)
                face.putpixel((0, y), (int(v * 0.95), int(v * 0.97), int(min(v * 1.05, 255))))
    paint(canvas, text, face.resize(canvas.size))

    # Bevel: bright upper-left edges, shaded lower-right edges
    paint(canvas, ImageChops.subtract(text, ImageChops.offset(text, 5, 6)), (255, 255, 255))
    paint(canvas, ImageChops.subtract(text, ImageChops.offset(text, -4, -5)), (70, 60, 110), 0.9)
    return canvas


def save(image, path, size):
    path.parent.mkdir(parents=True, exist_ok=True)
    image.resize((size, size), Image.Resampling.LANCZOS).save(path, optimize=True)


def circle_crop(image):
    mask = Image.new("L", image.size)
    ImageDraw.Draw(mask).ellipse((0, 0, SIZE - 1, SIZE - 1), fill=255)
    result = image.copy()
    result.putalpha(mask)
    return result


def inset(image, scale):
    """Shrink artwork towards the centre so launcher masks do not clip it."""
    edge = round(SIZE * scale)
    result = Image.new("RGBA", image.size)
    offset = (SIZE - edge) // 2
    result.alpha_composite(image.resize((edge, edge), Image.Resampling.LANCZOS), (offset, offset))
    return result


def main():
    back = background()
    front = emblem()
    front.alpha_composite(lettering())
    icon = Image.alpha_composite(back, front)
    round_icon = circle_crop(Image.alpha_composite(back, inset(front, 0.9)))
    # Android shows only the middle 72 of an adaptive icon's 108 dp.
    foreground = inset(front, 0.66)

    save(icon.convert("RGB"), APP / "assets/icon/app_icon.png", SIZE)
    for density, size in DENSITIES.items():
        folder = RES / f"mipmap-{density}"
        layer = size * 108 // 48
        save(icon.convert("RGB"), folder / "ic_launcher.png", size)
        save(round_icon, folder / "ic_launcher_round.png", size)
        save(back.convert("RGB"), folder / "ic_launcher_background.png", layer)
        save(foreground, folder / "ic_launcher_foreground.png", layer)

    adaptive = (
        '<?xml version="1.0" encoding="utf-8"?>\n'
        '<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">\n'
        '    <background android:drawable="@mipmap/ic_launcher_background" />\n'
        '    <foreground android:drawable="@mipmap/ic_launcher_foreground" />\n'
        "</adaptive-icon>\n"
    )
    folder = RES / "mipmap-anydpi-v26"
    folder.mkdir(parents=True, exist_ok=True)
    for name in ("ic_launcher.xml", "ic_launcher_round.xml"):
        (folder / name).write_text(adaptive, encoding="utf-8")


if __name__ == "__main__":
    main()
