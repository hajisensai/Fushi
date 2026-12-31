#!/usr/bin/env python3
"""生成中文竖排引号字体（弯引号 “ ” 画成直角引号）。

产物（入库，运行期 / 测试不依赖本脚本）：
  fushi/assets/fonts/FushiVerticalQuotesCorner.woff2   “ ” → 「 」（繁体惯例）
  fushi/assets/fonts/FushiVerticalQuotesWhite.woff2    “ ” → 『 』（简体，GB/T 15834）

只换字形、不改正文：字体的 cmap 把 U+201C / U+201D 直接指到直角引号的字形，所以查词、
选区、复制、制卡拿到的仍是原书的弯引号。

一个引擎在竖排 `mixed` 下可能把 “ ” 整体顺时针转 90°（UAX #50 的 R），也可能保持直立、
用字体的 `vert` 换字形（Tr）。两条路必须画出同一个样子，所以每个引号放两个字形：
  - cmap 指向的默认字形 = 竖排字形**逆时针**转 90°，被引擎转回来恰好是竖排字形；
  - `vert` / `vrt2` 替换到竖排字形本身。
纵向度量改成 em 框（880 / -120）：旋转排版按 ascent / descent 的中线对齐，用上游的
1151 / -286 会偏离列中心约 0.05em。

来源：仓库里已有的 fushi/assets/fonts/FushiVerticalPunctuation.woff2（Noto Serif JP
子集，SIL OFL 1.1，见 gen_vertical_punctuation.py），不需要另外下载字体。

用法：
  python fushi/tool/fonts/gen_vertical_quotes.py
"""

from __future__ import annotations

import os

from fontTools import subset
from fontTools.pens.transformPen import TransformPen
from fontTools.pens.ttGlyphPen import TTGlyphPen
from fontTools.ttLib import TTFont

FONTS = os.path.normpath(
    os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "assets", "fonts")
)
SOURCE = os.path.join(FONTS, "FushiVerticalPunctuation.woff2")

# 产物文件名 → (“ 用的字形码位, ” 用的字形码位)
VARIANTS: dict[str, tuple[int, int]] = {
    "FushiVerticalQuotesCorner.woff2": (0x300C, 0x300D),
    "FushiVerticalQuotesWhite.woff2": (0x300E, 0x300F),
}
QUOTES = (0x201C, 0x201D)
ASCENT, DESCENT, EM = 880, -120, 1000


def vert_mapping(font: TTFont) -> dict[str, str]:
    mapping: dict[str, str] = {}
    for lookup in font["GSUB"].table.LookupList.Lookup:
        for sub in lookup.SubTable:
            mapping.update(getattr(getattr(sub, "ExtSubTable", sub), "mapping", {}))
    return mapping


def build(name: str, sources: tuple[int, int]) -> None:
    font = TTFont(SOURCE, recalcTimestamp=False)
    options = subset.Options()
    options.layout_features = ["vert", "vrt2"]
    options.name_IDs = [0, 1, 2, 3, 4, 5, 6, 13, 14]
    options.name_languages = [0x0409]
    options.notdef_outline = True
    options.hinting = False
    options.drop_tables += ["GPOS", "BASE", "STAT", "gasp"]
    subsetter = subset.Subsetter(options)
    subsetter.populate(unicodes=list(sources))
    subsetter.subset(font)

    if font["head"].unitsPerEm != EM:
        raise SystemExit("unexpected unitsPerEm")
    cmap = font.getBestCmap()
    vert = vert_mapping(font)
    glyphs = font["glyf"]
    glyph_set = font.getGlyphSet()
    center_y = (ASCENT + DESCENT) / 2
    for codepoint in sources:
        base = cmap[codepoint]
        upright = vert[base]
        pen = TTGlyphPen(None)
        # 绕 em 框中心逆时针 90°：(x, y) → (cx - (y - cy), cy + (x - cx))。
        rotate = (0, 1, -1, 0, EM / 2 + center_y, center_y - EM / 2)
        glyph_set[upright].draw(TransformPen(pen, rotate))
        glyphs[base] = pen.glyph()
        glyphs[base].recalcBounds(glyphs)
        font["hmtx"][base] = (EM, glyphs[base].xMin)
        font["vmtx"][base] = (EM, ASCENT - glyphs[base].yMax)

    pairs = {quote: cmap[source] for quote, source in zip(QUOTES, sources)}
    font["cmap"].tables = [t for t in font["cmap"].tables if t.isUnicode()]
    for table in font["cmap"].tables:
        table.cmap = dict(pairs)

    font["hhea"].ascent, font["hhea"].descent, font["hhea"].lineGap = ASCENT, DESCENT, 0
    os2 = font["OS/2"]
    os2.sTypoAscender, os2.sTypoDescender, os2.sTypoLineGap = ASCENT, DESCENT, 0
    os2.usWinAscent, os2.usWinDescent = ASCENT, -DESCENT
    family = os.path.splitext(name)[0]
    for record in font["name"].names:
        if record.nameID in (1, 3, 4, 6):
            record.string = family

    font.flavor = "woff2"
    out = os.path.join(FONTS, name)
    font.save(out)
    print("wrote", out, os.path.getsize(out), "bytes")


if __name__ == "__main__":
    for file_name, source_pair in VARIANTS.items():
        build(file_name, source_pair)
