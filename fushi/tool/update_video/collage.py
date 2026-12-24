"""拼贴风格的画法：纸底、撕纸、胶带、剪字、网点、贴照片。只用 Pillow + numpy，同一个种子永远画出同一张。"""

from __future__ import annotations

import math
import random
from dataclasses import dataclass
from pathlib import Path

import numpy as np
from PIL import Image, ImageChops, ImageDraw, ImageFilter, ImageFont

RGB = tuple[int, int, int]

CREAM: RGB = (244, 237, 223)
KRAFT: RGB = (203, 170, 126)
INK: RGB = (34, 28, 46)
WHITE: RGB = (253, 251, 246)
YELLOW: RGB = (255, 208, 64)
PINK: RGB = (255, 122, 152)
MINT: RGB = (128, 205, 190)


def paper(w: int, h: int, color: RGB, seed: int, grain: float = 5.0) -> Image.Image:
    """有颗粒和深浅云斑的纸。"""
    rng = np.random.default_rng(seed)
    fine = rng.normal(0, grain, (h, w))
    cloud = Image.fromarray(rng.uniform(0, 255, (h // 90 + 2, w // 90 + 2)).astype("uint8")).resize((w, h), Image.BICUBIC)
    tone = fine + (np.asarray(cloud, dtype="float32") - 128) / 128 * grain * 1.2
    out = np.clip(np.array(color, dtype="float32")[None, None] + tone[..., None], 0, 255)
    return Image.fromarray(out.astype("uint8"), "RGB")


def _jag(length: float, amp: float, rng: random.Random, step: float = 9) -> list[float]:
    n = max(2, int(length / step))
    slow = [rng.uniform(-1, 1) for _ in range(n // 7 + 3)]
    out = []
    for i in range(n + 1):
        k = i / 7
        a, b = slow[int(k)], slow[int(k) + 1]
        out.append(((a + (b - a) * (k % 1)) * 0.7 + rng.uniform(-0.45, 0.45)) * amp)
    return out


def torn_mask(w: int, h: int, seed: int, amp: float = 9, sides: str = "tblr", pad: int = 0) -> Image.Image:
    """撕边蒙版；[sides] 里没有的边是剪刀剪的直边。"""
    rng = random.Random(seed)
    s, m = 2, amp + pad
    pts: list[tuple[float, float]] = []

    def edge(side: str, length: float) -> list[float]:
        j = _jag(length, amp, rng)
        return j if side in sides else [0.0] * len(j)

    iw, ih = w - 2 * m, h - 2 * m
    t = edge("t", iw)
    pts += [(m + i / (len(t) - 1) * iw, m + d) for i, d in enumerate(t)]
    r = edge("r", ih)
    pts += [(w - m + d, m + i / (len(r) - 1) * ih) for i, d in enumerate(r)][1:-1]
    b = edge("b", iw)
    pts += [(w - m - i / (len(b) - 1) * iw, h - m + d) for i, d in enumerate(b)]
    e = edge("l", ih)
    pts += [(m + d, h - m - i / (len(e) - 1) * ih) for i, d in enumerate(e)][1:-1]
    img = Image.new("L", (w * s, h * s), 0)
    ImageDraw.Draw(img).polygon([(x * s, y * s) for x, y in pts], fill=255)
    return img.resize((w, h), Image.LANCZOS)


def torn(face: Image.Image, seed: int, amp: float = 9, sides: str = "tblr") -> Image.Image:
    """撕下来的纸片：撕口露一圈白芯。"""
    w, h = face.size
    out = Image.new("RGBA", (w, h), (*WHITE, 0))
    out.paste(paper(w, h, WHITE, seed + 1, 3), (0, 0), torn_mask(w, h, seed, amp, sides))
    out.paste(face.convert("RGB"), (0, 0), torn_mask(w, h, seed + 7, amp, sides, pad=5))
    return out


def shadow_paste(canvas: Image.Image, item: Image.Image, xy: tuple[float, float], angle: float = 0,
                 depth: int = 10, center: bool = True) -> None:
    """把纸片贴上去，带一层软影子。"""
    if angle:
        item = item.rotate(angle, Image.BICUBIC, expand=True)
    x, y = xy
    if center:
        x, y = x - item.width / 2, y - item.height / 2
    x, y = round(x), round(y)
    pad = depth * 3
    a = Image.new("L", (item.width + pad * 2, item.height + pad * 2), 0)
    a.paste(item.getchannel("A"), (pad, pad))
    a = a.filter(ImageFilter.GaussianBlur(depth * 0.8)).point(lambda v: round(v * 0.42))
    if canvas.mode == "RGBA":
        lay = Image.new("RGBA", canvas.size, (0, 0, 0, 0))
        lay.paste(Image.merge("RGBA", (*Image.new("RGB", a.size, INK).split(), a)), (x - pad + depth // 3, y - pad + depth // 2))
        canvas.alpha_composite(lay)
        lay = Image.new("RGBA", canvas.size, (0, 0, 0, 0))
        lay.paste(item, (x, y))
        canvas.alpha_composite(lay)
    else:
        canvas.paste(INK, (x - pad + depth // 3, y - pad + depth // 2), a)
        canvas.paste(item, (x, y), item)


def tape(w: int, h: int, color: RGB, seed: int) -> Image.Image:
    """半透明和纸胶带，两头锯齿，带斜条。"""
    s = 3
    img = Image.new("RGBA", (w * s, h * s), (*color, 0))
    d = ImageDraw.Draw(img)
    teeth = 5
    left = [((0 if i % 2 else 7) * s, h * s * i / (teeth * 2)) for i in range(teeth * 2 + 1)]
    right = [((w - (0 if i % 2 else 7)) * s, h * s * i / (teeth * 2)) for i in range(teeth * 2, -1, -1)]
    d.polygon(left + right, fill=(*color, 205))
    a = img.getchannel("A")
    stripe = Image.new("RGBA", img.size, (255, 255, 255, 0))
    ds = ImageDraw.Draw(stripe)
    for x in range(-h * s, w * s, 26 * s):
        ds.polygon([(x, h * s), (x + 9 * s, h * s), (x + 9 * s + h * s, 0), (x + h * s, 0)], fill=(255, 255, 255, 95))
    img = Image.alpha_composite(img, stripe)
    img.putalpha(ImageChops.multiply(img.getchannel("A"), a.point(lambda v: 255 if v else 0)))
    return img.resize((w, h), Image.LANCZOS)


def halftone(size: int, color: RGB, step: int = 20) -> Image.Image:
    """圆形网点，越往外越小。"""
    s = 3
    img = Image.new("RGBA", (size * s, size * s), (*color, 0))
    d = ImageDraw.Draw(img)
    c = size * s / 2
    for iy in range(size // step * 2 + 2):
        for ix in range(size // step + 2):
            x, y = (ix + (iy % 2) / 2) * step * s, iy * step * s / 2
            r = (1 - math.hypot(x - c, y - c) / c) * step * s * 0.46
            if r > 1:
                d.ellipse((x - r, y - r, x + r, y + r), fill=(*color, 255))
    return img.resize((size, size), Image.LANCZOS)


def grid_paper(w: int, h: int, seed: int, line: RGB = (150, 190, 220)) -> Image.Image:
    img = paper(w, h, WHITE, seed, 3)
    d = ImageDraw.Draw(img)
    for x in range(0, w, 32):
        d.line((x, 0, x, h), fill=line, width=1)
    for y in range(0, h, 32):
        d.line((0, y, w, y), fill=line, width=1)
    return img


def newsprint(w: int, h: int, seed: int, font: str, text: str) -> Image.Image:
    """印着日文的旧书页。"""
    img = paper(w, h, (232, 224, 205), seed, 4)
    d = ImageDraw.Draw(img)
    f = ImageFont.truetype(font, 22)
    i = seed % max(1, len(text))
    for x in range(w - 40, 10, -38):  # 竖排
        for y in range(18, h - 24, 26):
            d.text((x, y), text[i % len(text)], font=f, fill=(112, 100, 92))
            i += 1
    return img


def polaroid(photo: Image.Image, w: int, border: int = 16, foot: int = 16) -> Image.Image:
    p = photo.convert("RGB")
    p = p.resize((w, round(p.height * w / p.width)), Image.LANCZOS)
    out = paper(w + border * 2, p.height + border + foot, WHITE, 11, 2).convert("RGBA")
    out.paste(p, (border, border))
    return out


def cut_letters(text: str, size: int, fonts: list[str], accent: RGB, seed: int, max_w: int) -> list[list[Image.Image]]:
    """剪报字：一个汉字 / 一个西文单词一张纸片，按行返回纸片（空格是透明的占位）。"""
    rng = random.Random(seed)
    skins: list[tuple[RGB, RGB]] = [(WHITE, INK), (accent, WHITE), (INK, WHITE), (YELLOW, INK), (WHITE, accent), (PINK, WHITE)]
    lines: list[list[Image.Image]] = [[]]
    width, last = 0.0, -1
    probe = ImageDraw.Draw(Image.new("RGB", (1, 1)))
    for ch in text:
        if ch in "\n ":
            if ch == "\n":
                lines.append([]); width = 0
            else:
                lines[-1].append(Image.new("RGBA", (size // 3, 4), (0, 0, 0, 0))); width += size // 3
            continue
        k = rng.choice([i for i in range(len(skins)) if i != last]); last = k
        bg, fg = skins[k]
        fs = round(size * rng.uniform(0.92, 1.08))
        font = ImageFont.truetype(rng.choice(fonts), fs)
        x0, _, x1, _ = probe.textbbox((0, 0), ch, font=font)
        w, h = round(x1 - x0) + round(size * 0.28), round(size * 1.26)
        face = paper(w, h, bg, seed + len(lines[-1]) * 31 + k, 4)
        # 按基线对齐，句点、小写字母才落在该在的高度。
        ImageDraw.Draw(face).text((w / 2 - (x0 + x1) / 2, h * 0.79), ch, font=font, fill=fg, anchor="ls")
        mask = Image.new("L", (w * 2, h * 2), 0)  # 剪刀剪的，四角略歪
        j = lambda: rng.uniform(0, size * 0.09)  # noqa: E731
        ImageDraw.Draw(mask).polygon([(j(), j()), (w * 2 - j(), j()), (w * 2 - j(), h * 2 - j()), (j(), h * 2 - j())], fill=255)
        chip = face.convert("RGBA"); chip.putalpha(mask.resize((w, h), Image.LANCZOS))
        chip = chip.rotate(rng.uniform(-5, 5), Image.BICUBIC, expand=True)
        if width + chip.width > max_w and lines[-1]:
            lines.append([]); width = 0
        lines[-1].append(chip); width += chip.width - size * 0.06
    return [chips for chips in lines if chips]


# ───────────────────────────── 版面 ─────────────────────────────

FILLER = "本を読むと知らない言葉がたくさん出てきて、そのたびに少しずつ世界が広くなる。今日はどの物語を開こうか。"
PRINT = "C:/Windows/Fonts/yumin.ttf"
STEP = 12  # 定格动画的帧率：纸片一格一格落下，不做平滑缓动


@dataclass(frozen=True)
class Piece:
    """一张要贴上去的纸片：中心点、角度、第几格落下。"""

    image: Image.Image
    x: float
    y: float
    angle: float = 0
    at: int = 0
    depth: int = 9


def background(w: int, h: int, seed: int, accent: RGB) -> Image.Image:
    """一页手帐底：方格纸、旧书页、网点和两条撕纸，换 [seed] 换排法。"""
    rng = random.Random(seed)
    u = min(w, h) / 1080
    page = paper(w, h, CREAM, seed)
    flip = seed % 2 == 1
    fx = lambda x: w - x if flip else x  # noqa: E731
    sign = -1 if flip else 1
    px = lambda v: round(v * u)  # noqa: E731
    shadow_paste(page, torn(grid_paper(px(760), px(620), seed), seed, 10), (fx(230 * u), h - 180 * u), -7 * sign)
    shadow_paste(page, torn(newsprint(px(620), px(560), seed, PRINT, FILLER), seed + 3, 10), (fx(w - 200 * u), 190 * u), 6 * sign)
    dots = halftone(px(520), PINK, 22)
    page.paste(dots, (round(fx(120 * u) - dots.width / 2), round(90 * u - dots.height / 2)), dots)
    dots = halftone(px(620), accent, 24)
    page.paste(dots, (round(fx(w - 110 * u) - dots.width / 2), round(h - 90 * u - dots.height / 2)), dots)
    a, b = (accent, YELLOW) if rng.random() < 0.5 else (MINT, accent)
    shadow_paste(page, torn(paper(px(900), px(170), a, seed + 5), seed + 5, 12), (fx(w - 280 * u), h - 70 * u), -9 * sign)
    shadow_paste(page, torn(paper(px(620), px(150), b, seed + 6), seed + 6, 12), (fx(180 * u), 90 * u), -14 * sign)
    return page


def strip(text: str, font: ImageFont.FreeTypeFont, seed: int, pad: int = 60) -> Image.Image:
    """写着一行字的撕纸条。"""
    w, h = round(font.getlength(text)) + pad * 2, round(font.size * 2.1)
    out = torn(paper(w, h, WHITE, seed, 3), seed, 7)
    ImageDraw.Draw(out).text((w / 2, h / 2), text, font=font, fill=INK, anchor="mm")
    return out


def lay_letters(rows: list[list[Image.Image]], cx: float, top: float, size: int, at: int) -> list[Piece]:
    """剪字排成居中的几行，一字一格落下。"""
    out: list[Piece] = []
    gap = -size * 0.05
    for r, chips in enumerate(rows):
        x = cx - sum(c.width + gap for c in chips) / 2
        for i, c in enumerate(chips):
            if c.height > 4:
                out.append(Piece(c, x + c.width / 2, top + size * (0.7 + 1.35 * r) + (i % 3 - 1) * size * 0.025,
                                 at=at + len(out) // 2, depth=6))
            x += c.width + gap
    return out


def states(canvas: Image.Image, pieces: list[Piece]) -> list[Image.Image]:
    """每格一张画面：纸片先歪着拍上去，下一格落正。最后一张是定稿。"""
    done, out = canvas.copy(), []
    for n in range(max((p.at for p in pieces), default=-1) + 2):
        frame = None
        for p in pieces:
            if p.at == n - 1:
                shadow_paste(done, p.image, (p.x, p.y), p.angle, p.depth)
        for p in pieces:
            if p.at == n:
                frame = frame or done.copy()
                big = p.image.resize((round(p.image.width * 1.1), round(p.image.height * 1.1)), Image.BICUBIC)
                shadow_paste(frame, big, (p.x, p.y), p.angle + (5 if p.x % 2 < 1 else -5), p.depth * 2)
        out.append(frame or done.copy())
    return out
