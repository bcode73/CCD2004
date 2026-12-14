#!/usr/bin/env python3
"""Composes App Store screenshots (6.9" iPhone, 1320x2868) from the simulator shots.

Usage: python3 marketing/compose_appstore.py <shots_dir> <out_dir>
The shots dir is the content of the `screenshots` branch (PNG screens + clip-*.mp4).
Needs Pillow; ffmpeg is used to pull frames from the clip if present.
"""
import os
import subprocess
import sys
import tempfile

from PIL import Image, ImageDraw, ImageFilter, ImageFont

W, H = 1320, 2868
BG = (13, 13, 13)
GREEN = (156, 255, 87)
ORANGE = (255, 106, 31)
SILVER = (200, 204, 208)
WHITE = (241, 243, 245)

FONT_DIRS = ["/usr/share/fonts/opentype/inter", "/usr/share/fonts/truetype/jetbrains-mono"]


def font(name, size):
    for d in FONT_DIRS:
        path = os.path.join(d, name)
        if os.path.exists(path):
            return ImageFont.truetype(path, size)
    return ImageFont.load_default(size)


HEAD = font("InterDisplay-BlackItalic.otf", 132)
KICK = font("JetBrainsMono-ExtraBold.ttf", 40)
TAG = font("JetBrainsMono-ExtraBold.ttf", 46)

SLIDES = [
    ("03-cyber04", "YOUR iPHONE,\nBUT IT'S 2004", "FLASH · GRAIN · DATE STAMP", ORANGE),
    ("14-livefeed", "SHOOT THROUGH\nA 2004 CCD", "LIVE FILTERED VIEWFINDER", GREEN),
    ("09-partyflash", "7 CULT DIGICAM\nLOOKS", "PARTY FLASH · WEBCAM '03 · Y2K", ORANGE),
    ("12-strength50", "DIAL IN THE\nNOSTALGIA", "STRENGTH 0–100%", GREEN),
    ("clip", "BEFORE / AFTER\nCLIPS IN ONE TAP", "6-SECOND VERTICAL VIDEO", ORANGE),
    ("15-batch", "CONVERT 20\nPHOTOS AT ONCE", "BATCH IMPORT · SAVE ALL", GREEN),
    ("04-compare", "HOLD TO\nCOMPARE", "SEE THE ORIGINAL ANYTIME", ORANGE),
    ("08-paywall", "ONE PRICE.\nYOURS FOREVER.", "NO SUBSCRIPTION · 100% ON-DEVICE", GREEN),
]


def background(accent):
    img = Image.new("RGB", (W, H), BG)
    glow = Image.new("RGB", (W, H), BG)
    d = ImageDraw.Draw(glow)
    d.ellipse((-300, 1100, W + 300, H + 700), fill=tuple(int(c * 0.16) for c in accent))
    glow = glow.filter(ImageFilter.GaussianBlur(260))
    img = Image.blend(img, glow, 1.0)
    # Fine scanlines for a CRT/LCD feel.
    lines = ImageDraw.Draw(img)
    for y in range(0, H, 6):
        lines.line((0, y, W, y), fill=(0, 0, 0), width=1)
    return Image.blend(Image.new("RGB", (W, H), BG), img, 0.92)


def draw_text(img, title, kicker, accent):
    d = ImageDraw.Draw(img)
    y = 150
    kb = d.textbbox((0, 0), kicker, font=KICK)
    d.text(((W - (kb[2] - kb[0])) / 2, y), kicker, font=KICK, fill=accent)
    y += 90
    for line in title.split("\n"):
        bb = d.textbbox((0, 0), line, font=HEAD)
        x = (W - (bb[2] - bb[0])) / 2 - bb[0]
        d.text((x + 4, y + 6), line, font=HEAD, fill=(0, 0, 0))
        d.text((x, y), line, font=HEAD, fill=WHITE)
        y += 150
    return y


def rounded(img, radius):
    mask = Image.new("L", img.size, 0)
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, img.width - 1, img.height - 1), radius, fill=255)
    out = Image.new("RGBA", img.size)
    out.paste(img, (0, 0), mask)
    return out


def paste_with_shadow(canvas, item, x, y, radius, border=6):
    shadow = Image.new("RGBA", canvas.size, (0, 0, 0, 0))
    ImageDraw.Draw(shadow).rounded_rectangle(
        (x - 10, y + 20, x + item.width + 10, y + item.height + 40), radius + 10, fill=(0, 0, 0, 200)
    )
    shadow = shadow.filter(ImageFilter.GaussianBlur(40))
    canvas.paste(shadow, (0, 0), shadow)
    frame = Image.new("RGBA", (item.width + border * 2, item.height + border * 2))
    ImageDraw.Draw(frame).rounded_rectangle(
        (0, 0, frame.width - 1, frame.height - 1), radius + border, fill=(125, 129, 134, 255)
    )
    ImageDraw.Draw(frame).rounded_rectangle(
        (2, 2, frame.width - 3, frame.height - 3), radius + border - 2, fill=(200, 204, 208, 255)
    )
    canvas.paste(frame, (x - border, y - border), frame)
    canvas.paste(item, (x, y), item)


def phone_slide(shot_path, title, kicker, accent):
    img = background(accent).convert("RGBA")
    top = draw_text(img, title, kicker, accent) + 40
    shot = Image.open(shot_path).convert("RGB")
    width = 1000
    height = round(shot.height * width / shot.width)
    shot = rounded(shot.resize((width, height), Image.LANCZOS), 110)
    paste_with_shadow(img, shot, (W - width) // 2, top, 110, border=10)
    return img.convert("RGB")


def clip_frames(clip_path, times):
    frames = []
    with tempfile.TemporaryDirectory() as tmp:
        for i, t in enumerate(times):
            out = os.path.join(tmp, f"f{i}.png")
            subprocess.run(
                ["ffmpeg", "-v", "error", "-y", "-ss", str(t), "-i", clip_path, "-frames:v", "1", out],
                check=True,
            )
            frames.append(Image.open(out).convert("RGB"))
    return frames


def clip_slide(clip_path, title, kicker, accent):
    img = background(accent).convert("RGBA")
    text_bottom = draw_text(img, title, kicker, accent)
    before, after = clip_frames(clip_path, [0.6, 4.6])
    cw = 580
    ch = round(before.height * cw / before.width)
    # Centre the cards (plus their labels) in the space under the headline.
    top = text_bottom + max(60, (H - text_bottom - ch - 120) // 2)
    d = ImageDraw.Draw(img)
    for i, (frame, label, color) in enumerate([(before, "BEFORE", SILVER), (after, "AFTER", accent)]):
        x = 50 + i * (cw + 60)
        card = rounded(frame.resize((cw, ch), Image.LANCZOS), 48)
        paste_with_shadow(img, card, x, top, 48, border=6)
        bb = d.textbbox((0, 0), label, font=TAG)
        d.text((x + (cw - (bb[2] - bb[0])) / 2, top + ch + 50), label, font=TAG, fill=color)
    # Play badge on the "after" card.
    cx, cy = 50 + cw + 60 + cw // 2, top + ch // 2
    d.ellipse((cx - 70, cy - 70, cx + 70, cy + 70), fill=(0, 0, 0, 150), outline=WHITE, width=5)
    d.polygon([(cx - 22, cy - 38), (cx - 22, cy + 38), (cx + 42, cy)], fill=WHITE)
    return img.convert("RGB")


def main():
    shots, out = sys.argv[1], sys.argv[2]
    os.makedirs(out, exist_ok=True)
    clips = sorted(f for f in os.listdir(shots) if f.startswith("clip-") and f.endswith(".mp4"))
    n = 0
    for name, title, kicker, accent in SLIDES:
        if name == "clip":
            if not clips:
                print("skip clip slide: no clip")
                continue
            img = clip_slide(os.path.join(shots, clips[0]), title, kicker, accent)
        else:
            path = os.path.join(shots, name + ".png")
            if not os.path.exists(path):
                print("skip missing", path)
                continue
            img = phone_slide(path, title, kicker, accent)
        n += 1
        target = os.path.join(out, f"{n:02d}-{name}.png")
        img.save(target, optimize=True)
        print("wrote", target, img.size)


if __name__ == "__main__":
    main()
