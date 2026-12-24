"""更新视频的分镜取段：只用标准库，CI 直接跑 storyboard_test.py。"""

from __future__ import annotations


def used_segments(spec: dict, target: str) -> list[dict]:
    return [{**s, **s.get("on", {}).get(target, {})} for s in spec["segments"] if target not in s.get("skipOn", [])]
