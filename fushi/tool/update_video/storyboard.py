"""更新视频的分镜取段：只用标准库，CI 直接跑 storyboard_test.py。"""

from __future__ import annotations


def used_segments(spec: dict, target: str) -> list[dict]:
    return [{**s, **s.get("on", {}).get(target, {})} for s in spec["segments"] if target not in s.get("skipOn", [])]


FILM3D_FONTS = {"regular": "C:/Windows/Fonts/MiSans-Regular.otf", "bold": "C:/Windows/Fonts/msyhbd.ttc"}


def from_film3d(spec: dict) -> dict:
    """3D 短片的分镜（film3d/）→ 这里要的样子：每页 / 每个功能一张图文，画面取原始录屏。

    一段里分几次换的字幕，图文只用第一句。整段照带，只补 / 换这里算得出来的字段：stillAt、on、skipOn、vertical 这些平台字段一个不漏。
    """
    beat = float(spec["bgm"]["beat"])
    segments = [
        {
            **s,
            "type": "clip",
            "file": s["src"],
            "caption": s["caption"] if isinstance(s["caption"], str) else s["caption"][0]["text"],
            "to": min(s["from"] + float(s.get("beats", 9.6)) * beat, s.get("to", float("inf"))),
        }
        for s in [*spec["pages"], *spec["features"]]
    ]
    return {"fonts": FILM3D_FONTS, "accent": "#7C4DFF", **spec, "segments": segments}
