"""Draws assets/icon.svg (teal rounded square, white "E") as a multi-size Windows .ico.

Usage: python make_icon.py ../src/EmojiPicker/EmojiPicker.ico
"""
import sys
from PIL import Image, ImageDraw, ImageFont

TEAL = (0x0D, 0x94, 0x88, 255)


def draw(size: int) -> Image.Image:
    scale = 8  # supersample for smooth edges
    big = size * scale
    image = Image.new("RGBA", (big, big), (0, 0, 0, 0))
    d = ImageDraw.Draw(image)
    inset = 0 if size >= 32 else big // 32
    d.rounded_rectangle([inset, inset, big - 1 - inset, big - 1 - inset], radius=big * 14 // 64, fill=TEAL)
    for name in ("seguisb.ttf", "segoeuib.ttf", "arialbd.ttf"):
        try:
            font = ImageFont.truetype(name, int(big * (0.56 if size <= 20 else 0.5)))
            break
        except OSError:
            continue
    d.text((big / 2, big / 2), "E", font=font, fill="white", anchor="mm")
    return image.resize((size, size), Image.LANCZOS)


sizes = [16, 20, 24, 32, 40, 48, 64, 256]
frames = [draw(s) for s in sizes]
frames[-1].save(sys.argv[1], format="ICO", sizes=[(s, s) for s in sizes], append_images=frames[:-1])
