#!/usr/bin/env python3
"""生成 PicPicker 的 AppIcon.icns（无需外部素材）。

用法：python3 tools/make_icon.py build/AppIcon.iconset
"""

import math
import os
import subprocess
import sys

try:
    from PIL import Image, ImageDraw
except ImportError:  # pragma: no cover
    sys.exit("需要 Pillow：python3 -m pip install pillow")


SIZES = [16, 32, 64, 128, 256, 512, 1024]


def rounded_mask(size, radius_ratio=0.225):
    mask = Image.new("L", (size * 4, size * 4), 0)
    ImageDraw.Draw(mask).rounded_rectangle(
        (0, 0, size * 4 - 1, size * 4 - 1),
        radius=int(size * 4 * radius_ratio),
        fill=255,
    )
    return mask.resize((size, size), Image.LANCZOS)


def gradient(size, top, bottom):
    image = Image.new("RGB", (1, size))
    for y in range(size):
        t = y / max(1, size - 1)
        image.putpixel((0, y), tuple(int(top[i] + (bottom[i] - top[i]) * t) for i in range(3)))
    return image.resize((size, size), Image.BILINEAR)


def draw_icon(size):
    scale = size / 1024
    icon = Image.new("RGBA", (size, size), (0, 0, 0, 0))

    body = gradient(size, (44, 122, 92), (22, 72, 58)).convert("RGBA")
    body.putalpha(rounded_mask(size))
    icon.alpha_composite(body)

    draw = ImageDraw.Draw(icon)
    # 三张叠放的照片
    def card(cx, cy, w, h, angle, fill, alpha):
        layer = Image.new("RGBA", (size, size), (0, 0, 0, 0))
        d = ImageDraw.Draw(layer)
        d.rounded_rectangle(
            (cx - w / 2, cy - h / 2, cx + w / 2, cy + h / 2),
            radius=int(w * 0.09),
            fill=fill + (alpha,),
        )
        return layer.rotate(angle, resample=Image.BICUBIC, center=(cx, cy))

    icon.alpha_composite(card(1024 * 0.40, 1024 * 0.44, 470 * scale, 350 * scale, -13, (255, 255, 255), 60))
    icon.alpha_composite(card(1024 * 0.60, 1024 * 0.46, 470 * scale, 350 * scale, 13, (255, 255, 255), 90))
    icon.alpha_composite(card(1024 * 0.50, 1024 * 0.48, 520 * scale, 390 * scale, 0, (255, 255, 255), 246))

    # 中间照片里的山与太阳
    cx, cy = 1024 * 0.50, 1024 * 0.48
    w, h = 520 * scale, 390 * scale
    left, top = cx - w / 2, cy - h / 2
    sun_r = 52 * scale
    draw.ellipse(
        (cx + w * 0.18 - sun_r, top + h * 0.20 - sun_r, cx + w * 0.18 + sun_r, top + h * 0.20 + sun_r),
        fill=(255, 205, 92, 255),
    )
    draw.polygon(
        [
            (left + w * 0.10, top + h * 0.78),
            (left + w * 0.40, top + h * 0.40),
            (left + w * 0.62, top + h * 0.72),
            (left + w * 0.76, top + h * 0.56),
            (left + w * 0.90, top + h * 0.78),
        ],
        fill=(36, 96, 76, 255),
    )
    draw.rounded_rectangle(
        (left + w * 0.08, top + h * 0.78, left + w * 0.92, top + h * 0.90),
        radius=int(10 * scale),
        fill=(28, 80, 64, 255),
    )

    # 右上角勾选徽章
    bx, by = 1024 * 0.79, 1024 * 0.23
    r = 118 * scale
    draw.ellipse((bx - r, by - r, bx + r, by + r), fill=(255, 255, 255, 255))
    draw.line(
        [(bx - r * 0.42, by + r * 0.02), (bx - r * 0.08, by + r * 0.36), (bx + r * 0.46, by - r * 0.32)],
        fill=(32, 140, 86, 255),
        width=int(max(2, 34 * scale)),
        joint="curve",
    )
    return icon


def main():
    out = sys.argv[1] if len(sys.argv) > 1 else "AppIcon.iconset"
    os.makedirs(out, exist_ok=True)
    for size in SIZES:
        draw_icon(size).save(os.path.join(out, f"icon_{size}x{size}.png"))
        if size <= 512:
            draw_icon(size * 2).save(os.path.join(out, f"icon_{size}x{size}@2x.png"))
    icns = os.path.join(os.path.dirname(out.rstrip("/")) or ".", "AppIcon.icns")
    subprocess.run(["iconutil", "-c", "icns", out, "-o", icns], check=True)
    print(icns)


if __name__ == "__main__":
    main()
