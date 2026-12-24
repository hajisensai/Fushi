"""从一期更新视频的分镜与成片，生成各平台的发布包（只出文件，不登录、不发布）。

    python tool/update_video/publish_kit.py --spec <分镜.json> --clips <preview 目录> \
        --video <横版成片.mp4> [--vertical <竖版成片.mp4>] --out <发布包目录>

产出：
  bilibili/     title.txt、description.txt（简介 + 自动章节 + 素材说明）、cover-16x9.jpg、cover-4x3.jpg
  xiaohongshu/  01.jpg…（1080×1440 图文，第 1 张是封面）、post.md
  douyin/       cover.jpg（1080×1920）、post.md；给了 --vertical 就把竖版成片也拷进来
  report.md     检查结果与发布前要人工过一遍的事项

分镜里的 publish 段（示例见 template.json）：
  cover        headline / accent（进色块的那半句）/ clip / at（取哪个片段第几秒的画面）
  bilibili     title / intro / notes（素材、BGM 署名）/ links
  xiaohongshu  title / body / topics
  douyin       title / body / topics
3D 短片的分镜（film3d/）直接能用：每页 / 每个功能一张图文；片子短，简介里不出章节。
图文每张对应一个 clip 段：stillAt 指定取第几秒（缺省取中点），skipOn 含平台名就跳过。

平台规则写成检查，不靠记性：小红书 2026-12-09 首帖因正文写了别的平台名、配图带网址被判违规。
有一条不过就退出 1，文件照样留着方便改。图片里的字机器查不了，见 report.md 的人工项。
"""

from __future__ import annotations

import argparse
import json
import re
import shutil
import subprocess
import sys
from pathlib import Path

from PIL import Image, ImageDraw

from compose import ICON, LAYOUTS, Painter, SpecError, clip_range, cookie, mix, used_segments, wrap

URL = re.compile(r"https?://|www\.|\b[a-z0-9-]+\.(?:com|cn|moe|org|net|io|app|dev|jp|me)\b", re.I)
# 站内平台不许引导站外：名字、联系方式都算。
RIVALS = {
    "小红书": r"小红书|xhs|rednote",
    "抖音": r"抖音|douyin|tiktok",
    "B 站": r"b\s*站|哔哩|bilibili",
    "YouTube": r"youtube|油管|\byt\b",
    "GitHub": r"github",
    "联系方式": r"微信|公众号|qq|telegram|discord|二维码|加群",
}
# 口径（2026-12-11 所有者定）：iOS 只写「TestFlight 下载」，不提公测；不在应用商店上架。
WORDING = {"公测": "不提「公测」，写「iPhone / iPad 可以在 TestFlight 下载」",
           "应用商店": "没有上架应用商店", "苹果商店": "没有上架应用商店", "App Store": "没有上架 App Store"}
FILM3D_FONTS = {"regular": "C:/Windows/Fonts/MiSans-Regular.otf", "bold": "C:/Windows/Fonts/msyhbd.ttc"}
RULES = {
    "bilibili": {"title": 80, "body": 2000, "own": None, "strict": False},
    "xiaohongshu": {"title": 20, "body": 1000, "own": "小红书", "strict": True},
    "douyin": {"title": 30, "body": 1000, "own": "抖音", "strict": True},
}


def lint(platform: str, where: str, text: str) -> list[str]:
    """[text] 里不能出现在 [platform] 上的内容。"""
    out = []
    if RULES[platform]["strict"]:
        if m := URL.search(text):
            out.append(f"{platform} {where}：有网址「{m.group(0)}」")
        for name, pattern in RIVALS.items():
            if name != RULES[platform]["own"] and (m := re.search(pattern, text, re.I)):
                out.append(f"{platform} {where}：提到{name}（「{m.group(0)}」），会按站外引流处理")
    for word, why in WORDING.items():
        if word.lower() in text.lower():
            out.append(f"{platform} {where}：「{word}」——{why}")
    return out


def lint_post(platform: str, title: str, body: str) -> list[str]:
    rule = RULES[platform]
    out = lint(platform, "标题", title) + lint(platform, "正文", body)
    if not title.strip():
        out.append(f"{platform} 标题是空的")
    if len(title) > rule["title"]:
        out.append(f"{platform} 标题 {len(title)} 字，上限 {rule['title']}")
    if len(body) > rule["body"]:
        out.append(f"{platform} 正文 {len(body)} 字，上限 {rule['body']}")
    for label, text in (("标题", title), ("正文", body)):
        if re.search(r"【待|TODO|XXX", text):
            out.append(f"{platform} {label}还有没填的占位")
    return out


def timestamp(sec: float) -> str:
    return f"{int(sec) // 60:02d}:{int(sec) % 60:02d}"


def chapters(manifest: dict) -> list[str]:
    """B 站简介里的可点击时间戳：片头并进第一章，连着的卡片只留第一张。"""
    out: list[str] = []
    prev = ""
    for i, seg in enumerate(manifest["segments"]):
        if (seg["type"] == "card" and prev == "card") or (i == 0 and seg["end"] - seg["start"] < 6
                                                          and len(manifest["segments"]) > 1):
            prev = seg["type"]
            continue
        prev = seg["type"]
        out.append(f"{timestamp(0 if not out else seg['start'])} {seg['chapter']}")
    return out


def grab(src: Path, at: float, out: Path) -> Image.Image:
    subprocess.run(["ffmpeg", "-v", "error", "-y", "-ss", f"{at:.3f}", "-i", str(src), "-frames:v", "1", str(out)],
                   check=True)
    if not out.exists():
        raise SpecError(f"{src.name} 第 {at:.1f} 秒没有画面")
    img = Image.open(out).convert("RGB")
    img.load()
    out.unlink()
    return img


def rounded(img: Image.Image, radius: int) -> Image.Image:
    mask = Image.new("L", (img.width * 2, img.height * 2), 0)
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, mask.width - 1, mask.height - 1), radius * 2, fill=255)
    img = img.convert("RGBA")
    img.putalpha(mask.resize(img.size, Image.LANCZOS))
    return img


def cover_fit(img: Image.Image, w: int, h: int, focus: float) -> Image.Image:
    """等比放大裁成 w×h，[focus] 是横向取景中心（0～1）。"""
    k = max(w / img.width, h / img.height)
    img = img.resize((round(img.width * k), round(img.height * k)), Image.LANCZOS)
    x = min(max(0, round(img.width * focus - w / 2)), img.width - w)
    y = (img.height - h) // 2
    return img.crop((x, y, x + w, y + h))


def make_cover(p: Painter, frame: Image.Image, headline: str, accent: str, focus: float,
               w: int, h: int) -> Image.Image:
    """M3E 封面（2026-12-14 所有者选定的风格）：深色平涂底 + 色块容器 + cookie，不描边不发光。

    两行大字：headline 白字，accent 进暖色药丸。横图右侧放画面；竖图画面在下。
    底部约两成不放字——平台会在那里压播放量与时长。
    """
    dark, deco = mix(p.accent, (0, 0, 0), 0.62), mix(p.accent, (0, 0, 0), 0.48)
    s = 2
    c = Image.new("RGB", (w * s, h * s), dark)
    d = ImageDraw.Draw(c)
    u = min(w, h) * s / 1080
    d.polygon(cookie(60 * u, h * s - 40 * u, 230 * u), fill=deco)
    d.polygon(cookie(w * s * 0.46, 0, 140 * u), fill=deco)
    if w > h:
        box = (round(w * s * 0.5), round(56 * u), round(w * s - 44 * u), round(h * s - 56 * u))
        text_w, top = box[0] - 130 * u, 130 * u
    else:
        box = (round(50 * u), round(h * s * 0.42), round(w * s - 50 * u), round(h * s * 0.9))
        text_w, top = w * s - 140 * u, h * s * 0.09
    shot = rounded(cover_fit(frame, box[2] - box[0], box[3] - box[1], focus), round(80 * u))
    c.paste(shot, box[:2], shot)

    def fit(text: str, limit: float, most: float):
        size = round(most * u)
        while size > 40 * u and d.textlength(text, font=p.font(True, size)) > limit:
            size -= round(4 * u)
        return p.font(True, size), size

    f1, s1 = fit(headline, text_w, 190)
    d.text((70 * u, top), headline, font=f1, fill=(255, 255, 255))
    f2, s2 = fit(accent, text_w - 100 * u, 190)
    y = top + s1 * 1.5
    pill = (62 * u, y, 62 * u + d.textlength(accent, font=f2) + 100 * u, y + s2 * 1.5)
    d.rounded_rectangle(pill, s2 * 0.75, fill=(255, 224, 130))
    d.text((112 * u, y + s2 * 0.75), accent, font=f2, fill=(49, 17, 29), anchor="lm")
    r = 120 * u
    cx, cy = (box[0] + 20 * u, h * s * 0.77) if w > h else (w * s - 170 * u, box[3] - 10 * u)
    d.polygon(cookie(cx, cy, r, 9, 0.07), fill=(255, 216, 228))
    icon = Image.open(ICON).convert("RGBA").resize((round(r * 1.3),) * 2, Image.LANCZOS)
    icon = rounded_alpha(icon)
    c.paste(icon, (round(cx - icon.width / 2), round(cy - icon.height / 2)), icon)
    return c.resize((w, h), Image.LANCZOS)


def rounded_alpha(icon: Image.Image) -> Image.Image:
    mask = Image.new("L", icon.size, 0)
    ImageDraw.Draw(mask).ellipse((0, 0, icon.width - 1, icon.height - 1), fill=255)
    out = icon.copy()
    out.paste(Image.new("RGBA", icon.size, (0, 0, 0, 0)), (0, 0), Image.eval(mask, lambda v: 255 - v))
    return out


def note_page(p: Painter, frame: Image.Image, tag: str, caption: str, crop: dict) -> Image.Image:
    """小红书图文的一页：上方标签 + 大字，下方画面。"""
    w, h = 1080, 1440
    img = Image.new("RGB", (w, h), p.bg)
    d = ImageDraw.Draw(img)
    d.polygon(cookie(w - 60, h - 30, 330), fill=mix(p.accent, p.bg, 0.72))
    d.polygon(cookie(60, 20, 220, 9, 0.08), fill=mix(p.accent, p.bg, 0.84))
    ft = p.font(True, 44)
    tw = d.textlength(tag, font=ft) + 64
    d.rounded_rectangle((60, 90, 60 + tw, 174), 42, fill=p.accent)
    d.text((60 + tw / 2, 132), tag, font=ft, fill=(255, 255, 255), anchor="mm")
    font = p.font(True, 64)
    lines = wrap(d, caption, font, w - 120)
    if len(lines) > 3:
        raise SpecError(f"小红书配图文字超过 3 行：「{caption}」")
    y = 210
    for line in lines:
        d.text((60, y), line, font=font, fill=p.ink)
        y += 88
    x, cw = float(crop.get("x", 0)), float(crop.get("w", 1))
    frame = frame.crop((round(frame.width * x), 0, round(frame.width * (x + cw)), frame.height))
    top = max(y + 40, 440)
    k = min((w - 80) / frame.width, (h - top - 70) / frame.height)
    shot = rounded(frame.resize((round(frame.width * k), round(frame.height * k)), Image.LANCZOS), 40)
    img.paste(shot, ((w - shot.width) // 2, top + (h - top - 70 - shot.height) // 2), shot)
    return img


def post_md(title: str, body: str, topics: list[str]) -> str:
    return f"# {title}\n\n{body}\n\n话题：{' '.join('#' + t for t in topics)}\n"


def from_film3d(spec: dict) -> dict:
    """3D 短片的分镜（film3d/）→ 这里要的样子：每页 / 每个功能一张图文，画面取原始录屏。"""
    beat = float(spec["bgm"]["beat"])
    segments = [
        {"type": "clip", "file": s["src"], "from": s["from"], "to": s["from"] + float(s.get("beats", 9.6)) * beat,
         "tag": s["tag"], "caption": s["caption"], **{k: s[k] for k in ("stillAt", "on") if k in s}}
        for s in [*spec["pages"], spec["lookup"], *spec["features"]]
    ]
    return {"fonts": FILM3D_FONTS, "accent": "#7C4DFF", **spec, "segments": segments}


def build(spec: dict, clips: Path, video: Path, vertical: Path | None, out: Path) -> list[str]:
    if "features" in spec:
        spec = from_film3d(spec)
    pub = spec.get("publish")
    if not pub:
        raise SpecError("分镜没有 publish 段，照 template.json 补上")
    manifest = json.loads(video.with_suffix(".manifest.json").read_text(encoding="utf-8"))
    p = Painter(spec, LAYOUTS["horizontal"])
    problems: list[str] = []
    for name in ("bilibili", "xiaohongshu", "douyin"):
        (out / name).mkdir(parents=True, exist_ok=True)
    tmp = out / "_frame.png"

    cov = pub["cover"]
    frame = grab(clips / cov["clip"] if "clip" in cov else video, float(cov["at"]), tmp)  # 不写 clip 就从成片里取
    for path, w, h in (("bilibili/cover-16x9.jpg", 1920, 1080), ("bilibili/cover-4x3.jpg", 1440, 1080),
                       ("xiaohongshu/01.jpg", 1080, 1440), ("douyin/cover.jpg", 1080, 1920)):
        make_cover(p, frame, cov["headline"], cov["accent"], float(cov.get("focus", 0.5)), w, h).save(
            out / path, quality=95)

    b = pub["bilibili"]
    desc = "\n\n".join(x for x in (b["intro"].strip(), "\n".join(chapters(manifest)),
                                   b.get("notes", "").strip(), "\n".join(b.get("links", []))) if x)
    (out / "bilibili/title.txt").write_text(b["title"], encoding="utf-8")
    (out / "bilibili/description.txt").write_text(desc + "\n", encoding="utf-8")
    problems += lint_post("bilibili", b["title"], desc)

    pages = 1
    for old in (out / "xiaohongshu").glob("[0-9][0-9].jpg"):
        if old.name != "01.jpg":
            old.unlink()
    for seg in used_segments(spec, "xiaohongshu"):
        if seg["type"] != "clip":
            continue
        src, start, dur = clip_range(seg, clips)
        at = float(seg["stillAt"]) if "stillAt" in seg else start + dur / 2
        pages += 1
        note_page(p, grab(src, at, tmp), seg.get("tag", ""), seg.get("caption", ""), seg.get("vertical", {})).save(
            out / f"xiaohongshu/{pages:02d}.jpg", quality=95)
        problems += lint("xiaohongshu", f"第 {pages} 张配图", f"{seg.get('tag', '')} {seg.get('caption', '')}")
    if pages > 18:
        problems.append(f"xiaohongshu 配图 {pages} 张，上限 18")
    problems += lint("xiaohongshu", "封面", cov["headline"] + cov["accent"])
    problems += lint("douyin", "封面", cov["headline"] + cov["accent"])

    for name in ("xiaohongshu", "douyin"):
        q = pub[name]
        topics = q.get("topics", [])
        (out / name / "post.md").write_text(post_md(q["title"], q["body"], topics), encoding="utf-8")
        problems += lint_post(name, q["title"], q["body"] + " " + " ".join(topics))
    if vertical:
        for seg in used_segments(spec, "vertical"):
            text = " ".join([seg.get("tag", ""), seg.get("caption", ""), seg.get("title", ""), seg.get("subtitle", ""),
                             *(" ".join(i) for i in seg.get("items", []))])
            problems += lint("douyin", f"竖版画面「{text.strip()[:16]}…」", text)
        shutil.copyfile(vertical, out / "douyin/video.mp4")
    return problems


REPORT_MANUAL = """
## 发布前人工过一遍

- [ ] 小红书每张图放大看：查词窗里的词典域名、浏览器地址栏、别的平台标志要遮掉（机审会识别图里的字）
- [ ] 小红书 / 抖音不发带网址的置顶评论；有人问在哪下，只回「搜 Fushi」
- [ ] 小红书先「仅自己可见」发一遍，看 `my-notes --json` 的 tab_status / punish_reason 再公开
- [ ] B 站两张封面都要换（16:9 与 4:3），提交后会重新审核
- [ ] 素材与 BGM 署名和这一期实际用的一致
"""


def main() -> None:
    sys.stdout.reconfigure(encoding="utf-8")  # type: ignore[union-attr]
    sys.stderr.reconfigure(encoding="utf-8")  # type: ignore[union-attr]
    ap = argparse.ArgumentParser()
    ap.add_argument("--spec", required=True, type=Path)
    ap.add_argument("--clips", required=True, type=Path)
    ap.add_argument("--video", required=True, type=Path)
    ap.add_argument("--vertical", type=Path)
    ap.add_argument("--out", required=True, type=Path)
    args = ap.parse_args()
    try:
        problems = build(json.loads(args.spec.read_text(encoding="utf-8")), args.clips, args.video, args.vertical,
                         args.out)
    except SpecError as e:
        raise SystemExit(f"发布包没生成：{e}")
    listing = "\n".join(f"- [ ] {x}" for x in problems) if problems else "自动检查全部通过。"
    (args.out / "report.md").write_text(f"# 发布检查\n\n{listing}\n{REPORT_MANUAL}", encoding="utf-8")
    print(f"发布包：{args.out}")
    if problems:
        raise SystemExit("有 " + str(len(problems)) + " 条不能直接发：\n" + "\n".join(problems))


if __name__ == "__main__":
    main()
