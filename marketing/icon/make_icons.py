#!/usr/bin/env python3
"""Generates CCD2004 app icon concepts (1024x1024, no transparency, square: iOS rounds the corners).

Usage: python3 marketing/icon/make_icons.py <out_dir>
Draws at 4x and downsamples for clean edges.
"""
import os
import sys

from PIL import Image, ImageChops, ImageDraw, ImageFilter, ImageFont

SS = 4
S = 1024 * SS
ORANGE = (255, 106, 31)
ORANGE_HOT = (255, 168, 90)
GREEN = (156, 255, 87)

# 7-segment layout: a (top), b (top right), c (bottom right), d (bottom), e (bottom left), f (top left), g (middle)
DIGITS = {
    "0": "abcdef", "1": "bc", "2": "abdeg", "3": "abcdg", "4": "bcfg",
    "5": "acdfg", "6": "acdefg", "7": "abc", "8": "abcdefg", "9": "abcdfg",
}


def seg_polys(x, y, w, h, t, slant):
    """Polygons for each segment of a digit whose box is (x, y, w, h), segment thickness t."""
    def sk(px, py):  # italic slant like a real LCD
        return (px + (y + h - py) * slant, py)

    half = h / 2
    g = t * 0.18  # gap between segments

    def horiz(cy):
        return [sk(x + t / 2 + g, cy), sk(x + t + g, cy - t / 2), sk(x + w - t - g, cy - t / 2),
                sk(x + w - t / 2 - g, cy), sk(x + w - t - g, cy + t / 2), sk(x + t + g, cy + t / 2)]

    def vert(cx, y0, y1):
        return [sk(cx, y0 + t / 2 + g), sk(cx + t / 2, y0 + t + g), sk(cx + t / 2, y1 - t - g),
                sk(cx, y1 - t / 2 - g), sk(cx - t / 2, y1 - t - g), sk(cx - t / 2, y0 + t + g)]

    return {
        "a": horiz(y + t / 2), "g": horiz(y + half), "d": horiz(y + h - t / 2),
        "f": vert(x + t / 2, y, y + half), "b": vert(x + w - t / 2, y, y + half),
        "e": vert(x + t / 2, y + half, y + h), "c": vert(x + w - t / 2, y + half, y + h),
    }


def lcd_text(text, digit_w, digit_h, thick, color, slant=0.12, spacing=0.28, ghost=None):
    """Renders 7-segment text (digits, apostrophe, space) on a transparent layer."""
    adv = digit_w * (1 + spacing)
    width = int(sum(adv * (0.35 if c == "'" else 1) for c in text) + digit_h * slant + thick * 2)
    layer = Image.new("RGBA", (width, int(digit_h + thick * 2)), (0, 0, 0, 0))
    d = ImageDraw.Draw(layer)
    x = thick
    for c in text:
        if c == "'":
            d.polygon([(x + thick * 1.6, thick), (x + thick * 2.6, thick), (x + thick * 1.3, thick + digit_h * 0.28),
                       (x + thick * 0.5, thick + digit_h * 0.28)], fill=color)
            x += adv * 0.35
            continue
        if c in DIGITS:
            polys = seg_polys(x, thick, digit_w, digit_h, thick, slant)
            if ghost:
                for p in polys.values():
                    d.polygon(p, fill=ghost)
            for s in DIGITS[c]:
                d.polygon(polys[s], fill=color)
        x += adv
    return layer


def glow_paste(base, layer, pos, color, radius, strength=1.0):
    """Pastes a glowing layer (additive bloom + crisp core)."""
    canvas = Image.new("RGB", base.size, (0, 0, 0))
    canvas.paste(Image.new("RGB", layer.size, color), pos, layer)
    bloom = canvas.filter(ImageFilter.GaussianBlur(radius))
    wide = canvas.filter(ImageFilter.GaussianBlur(radius * 3))
    out = ImageChops.add(base, bloom.point(lambda v: int(v * strength)))
    out = ImageChops.add(out, wide.point(lambda v: int(v * 0.5 * strength)))
    core = Image.new("RGB", layer.size, ORANGE_HOT if color == ORANGE else color)
    out.paste(core, pos, layer)
    return out


def vertical_gradient(size, top, bottom):
    w, h = size
    img = Image.new("RGB", size)
    d = ImageDraw.Draw(img)
    for y in range(h):
        t = y / max(h - 1, 1)
        d.line([(0, y), (w, y)], fill=tuple(int(top[i] + (bottom[i] - top[i]) * t) for i in range(3)))
    return img


def radial(size, center, radius, inner, outer):
    w, h = size
    img = Image.new("RGB", size, outer)
    d = ImageDraw.Draw(img)
    steps = 120
    for i in range(steps, 0, -1):
        r = radius * i / steps
        t = i / steps
        col = tuple(int(inner[k] + (outer[k] - inner[k]) * t) for k in range(3))
        d.ellipse([center[0] - r, center[1] - r, center[0] + r, center[1] + r], fill=col)
    return img


def font(size):
    for p in ["/usr/share/fonts/opentype/inter/InterDisplay-BlackItalic.otf",
              "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf"]:
        if os.path.exists(p):
            return ImageFont.truetype(p, size)
    return ImageFont.load_default(size)


def mono(size):
    for p in ["/usr/share/fonts/truetype/jetbrains-mono/JetBrainsMono-ExtraBold.ttf",
              "/usr/share/fonts/truetype/dejavu/DejaVuSansMono-Bold.ttf"]:
        if os.path.exists(p):
            return ImageFont.truetype(p, size)
    return ImageFont.load_default(size)


def finish(img):
    return img.resize((1024, 1024), Image.LANCZOS)


# --- A: LCD date stamp -------------------------------------------------------
def icon_lcd():
    img = radial((S, S), (S * 0.5, S * 0.42), S * 0.85, (34, 26, 22), (8, 8, 9))
    d = ImageDraw.Draw(img)
    # faint scanlines
    for y in range(0, S, 7 * SS):
        d.line([(0, y), (S, y)], fill=(0, 0, 0), width=SS)
    stamp = lcd_text("'04", 250 * SS, 430 * SS, 62 * SS, (255, 255, 255, 255), ghost=(255, 255, 255, 18))
    pos = ((S - stamp.width) // 2 + 10 * SS, int(S * 0.27))
    img = glow_paste(img, stamp, pos, ORANGE, 26 * SS, 1.1)
    d = ImageDraw.Draw(img)
    f = mono(92 * SS)
    text = "CCD"
    bb = d.textbbox((0, 0), text, font=f)
    x = (S - (bb[2] - bb[0])) / 2 - bb[0]
    glow_layer = Image.new("L", (S, S), 0)
    ImageDraw.Draw(glow_layer).text((x, S * 0.73), text, font=f, fill=255)
    green = Image.new("RGB", (S, S), GREEN)
    halo = Image.new("RGB", (S, S), (0, 0, 0))
    halo.paste(green, (0, 0), glow_layer)
    img = ImageChops.add(img, halo.filter(ImageFilter.GaussianBlur(14 * SS)).point(lambda v: int(v * 0.6)))
    img.paste(green, (0, 0), glow_layer)
    return finish(img)


# --- B: silver digicam ---------------------------------------------------------
def icon_camera():
    img = vertical_gradient((S, S), (28, 29, 31), (8, 8, 9))
    body = vertical_gradient((S, S), (244, 246, 248), (128, 132, 138))
    mask = Image.new("L", (S, S), 0)
    box = [int(S * 0.08), int(S * 0.2), int(S * 0.92), int(S * 0.8)]
    ImageDraw.Draw(mask).rounded_rectangle(box, radius=110 * SS, fill=255)
    shadow = Image.new("L", (S, S), 0)
    ImageDraw.Draw(shadow).rounded_rectangle([box[0], box[1] + 30 * SS, box[2], box[3] + 40 * SS], radius=110 * SS, fill=190)
    img.paste((0, 0, 0), (0, 0), shadow.filter(ImageFilter.GaussianBlur(40 * SS)))
    img.paste(body, (0, 0), mask)
    d = ImageDraw.Draw(img)
    d.rounded_rectangle(box, radius=110 * SS, outline=(255, 255, 255), width=5 * SS)
    # brushed lines
    for y in range(box[1] + 20 * SS, box[3] - 20 * SS, 9 * SS):
        d.line([(box[0] + 40 * SS, y), (box[2] - 40 * SS, y)], fill=(255, 255, 255), width=1)
    img.paste(body, (0, 0), Image.eval(mask, lambda v: int(v * 0.85)))
    d = ImageDraw.Draw(img)
    # flash window
    fx = [int(S * 0.15), int(S * 0.27), int(S * 0.33), int(S * 0.37)]
    d.rounded_rectangle(fx, radius=18 * SS, fill=(255, 252, 240), outline=(110, 114, 120), width=5 * SS)
    # big lens
    cx, cy, r = S * 0.56, S * 0.5, S * 0.255
    for rr, col in [(1.0, (70, 73, 78)), (0.92, (190, 194, 200)), (0.86, (30, 31, 34)), (0.7, (55, 58, 64)),
                    (0.6, (14, 16, 22))]:
        d.ellipse([cx - r * rr, cy - r * rr, cx + r * rr, cy + r * rr], fill=col)
    # lens coating: blue/violet reflections
    coat = Image.new("RGB", (S, S), (0, 0, 0))
    cd = ImageDraw.Draw(coat)
    cd.ellipse([cx - r * 0.42, cy - r * 0.48, cx - r * 0.02, cy - r * 0.12], fill=(120, 160, 255))
    cd.ellipse([cx + r * 0.1, cy + r * 0.12, cx + r * 0.36, cy + r * 0.36], fill=(170, 90, 255))
    img = ImageChops.add(img, coat.filter(ImageFilter.GaussianBlur(26 * SS)).point(lambda v: int(v * 0.75)))
    d = ImageDraw.Draw(img)
    d.ellipse([cx - r * 0.32, cy - r * 0.36, cx - r * 0.16, cy - r * 0.2], fill=(255, 255, 255))
    # stamp
    stamp = lcd_text("'04", 78 * SS, 132 * SS, 20 * SS, (255, 255, 255, 255))
    img = glow_paste(img, stamp, (int(S * 0.66), int(S * 0.82)), ORANGE, 10 * SS, 1.0)
    return finish(img)


# --- C: lens with flash flare -----------------------------------------------------
def icon_lens():
    img = radial((S, S), (S * 0.5, S * 0.5), S * 0.75, (22, 22, 24), (5, 5, 6))
    d = ImageDraw.Draw(img)
    cx, cy, r = S * 0.5, S * 0.47, S * 0.38
    rings = [(1.0, (205, 209, 214)), (0.95, (120, 124, 130)), (0.9, (36, 37, 40)), (0.78, (200, 204, 208)),
             (0.75, (24, 25, 28)), (0.6, (44, 48, 56)), (0.5, (10, 12, 18))]
    for rr, col in rings:
        d.ellipse([cx - r * rr, cy - r * rr, cx + r * rr, cy + r * rr], fill=col)
    # knurling on the outer ring
    import math
    for i in range(120):
        a = i / 120 * math.tau
        x0, y0 = cx + math.cos(a) * r * 0.905, cy + math.sin(a) * r * 0.905
        x1, y1 = cx + math.cos(a) * r * 0.945, cy + math.sin(a) * r * 0.945
        d.line([(x0, y0), (x1, y1)], fill=(70, 72, 76), width=3 * SS)
    # chromatic coating rings
    coat = Image.new("RGB", (S, S), (0, 0, 0))
    cd = ImageDraw.Draw(coat)
    cd.ellipse([cx - r * 0.45, cy - r * 0.5, cx + r * 0.05, cy - r * 0.05], fill=(90, 230, 255))
    cd.ellipse([cx + r * 0.05, cy + r * 0.08, cx + r * 0.4, cy + r * 0.42], fill=(255, 60, 160))
    img = ImageChops.add(img, coat.filter(ImageFilter.GaussianBlur(40 * SS)).point(lambda v: int(v * 0.7)))
    # flash flare
    flare = Image.new("RGB", (S, S), (0, 0, 0))
    fd = ImageDraw.Draw(flare)
    fx, fy = cx - r * 0.25, cy - r * 0.28
    fd.ellipse([fx - 60 * SS, fy - 60 * SS, fx + 60 * SS, fy + 60 * SS], fill=(255, 250, 235))
    img = ImageChops.add(img, flare.filter(ImageFilter.GaussianBlur(50 * SS)))
    streak = Image.new("RGB", (S, S), (0, 0, 0))
    sd = ImageDraw.Draw(streak)
    sd.polygon([(fx - 420 * SS, fy), (fx, fy - 9 * SS), (fx + 420 * SS, fy), (fx, fy + 9 * SS)], fill=(255, 240, 220))
    sd.polygon([(fx, fy - 300 * SS), (fx - 7 * SS, fy), (fx, fy + 300 * SS), (fx + 7 * SS, fy)], fill=(255, 240, 220))
    img = ImageChops.add(img, streak.filter(ImageFilter.GaussianBlur(5 * SS)))
    img = ImageChops.add(img, flare.filter(ImageFilter.GaussianBlur(12 * SS)))
    stamp = lcd_text("'04", 92 * SS, 156 * SS, 24 * SS, (255, 255, 255, 255))
    img = glow_paste(img, stamp, (int(S * 0.6), int(S * 0.79)), ORANGE, 12 * SS, 1.1)
    return finish(img)


def main():
    out = sys.argv[1]
    os.makedirs(out, exist_ok=True)
    for name, fn in [("A-lcd-stamp", icon_lcd), ("B-silver-digicam", icon_camera), ("C-lens-flash", icon_lens)]:
        path = os.path.join(out, name + ".png")
        fn().save(path)
        print("wrote", path)


if __name__ == "__main__":
    main()
