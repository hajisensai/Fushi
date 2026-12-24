"""把实机录屏片段与文字卡拼成一期更新视频（60fps，横版 1920×1080 或竖版 1080×1920）。

    python tool/update_video/compose.py --spec tool/update_video/3.4.0.json \
        --clips <postprocess --master 产出的 preview 目录> --out <成片.mp4> \
        [--bgm <音乐>] [--layout vertical] [--draft] [--check] [--keep-work]

spec 见同目录 3.4.0.json：segments 依次是
  card   标题卡：title / subtitle / seconds（logo: true 时放 app 图标）
  clip   实机片段：file（相对 --clips）/ from / to（秒，可省）/ caption / tag
         vertical: {"x": 0.3, "w": 0.6} 竖版只取画面横向这一段（省略 = 整幅，字会偏小）
  flash  文字快闪：items（[标题, 说明]）/ secondsEach
         on: {"vertical": {"to": 6, "caption": "…"}} 该版式下覆盖本段的字段（短视频截短、换文案）
任意段都可写 chapter（发布包章节名，缺省用 tag / title）与 skipOn（["vertical", "xiaohongshu"]，
该版式 / 平台不用这一段）。
无配音：字幕条贴在录屏外面，不挡 app，片段保留 app 原声，--bgm 给了就垫在下面（片段原声处自动压低）。

成片旁边写 <成片名>.manifest.json（每段的起止时刻），publish_kit.py 据此出章节与配图。
--draft 出小图快速预览（看节奏用）；--check 只校验 spec 与片段是否齐全、字幕条放不放得下。

画面是拼贴风格（collage.py）：剪字标题、撕纸字幕条，录屏当照片贴在页面上。spec 顶层的 stickers 给一个
图片目录（书封面等），会当贴纸贴在页面边上。只依赖 PATH 上的 ffmpeg、Pillow 与 numpy。
"""

from __future__ import annotations

import argparse
import json
import math
import re
import shutil
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

import collage
from storyboard import used_segments

FPS = 60
FADE = 0.3  # 原声淡入淡出（秒）
LOUDNORM = "loudnorm=I=-16:TP=-1.5:LRA=11"  # 成片响度（B 站等平台常见 -14～-16 LUFS）
WORKERS = 3  # 并行编码段数；每段 x264 自己也多线程，再多只会互相抢
ROOT = Path(__file__).resolve().parents[2]  # fushi/
ICON = ROOT / "assets" / "meta" / "launcher_icon_squircle.png"
RGB = tuple[int, int, int]


class SpecError(Exception):
    """分镜写错了：给人看的一句话。"""


@dataclass(frozen=True)
class Layout:
    name: str
    w: int
    h: int

    @property
    def vertical(self) -> bool:
        return self.h > self.w


LAYOUTS = {"horizontal": Layout("horizontal", 1920, 1080), "vertical": Layout("vertical", 1080, 1920)}


def brand_color() -> RGB:
    """取图标的主色当强调色，换图标不用改脚本。"""
    img = Image.open(ICON).convert("RGBA").resize((64, 64))
    px = [img.getpixel((x, y)) for x in range(64) for y in range(64)]
    solid = [p[:3] for p in px if p[3] > 200 and 40 < sum(p[:3]) / 3 < 230]
    # 取饱和度最高的一档的平均。
    solid.sort(key=lambda c: max(c) - min(c), reverse=True)
    top = solid[: max(1, len(solid) // 4)]
    return tuple(sum(c[i] for c in top) // len(top) for i in range(3))  # type: ignore[return-value]


def mix(a: RGB, b: RGB, t: float) -> RGB:
    return tuple(round(a[i] + (b[i] - a[i]) * t) for i in range(3))  # type: ignore[return-value]


def wrap(d: ImageDraw.ImageDraw, text: str, font: ImageFont.FreeTypeFont, width: float) -> list[str]:
    """折行；末行只剩一两个字时收窄重排，让各行匀一些（行数不变）。"""
    lines = _wrap(d, text, font, width)
    narrow = width
    while len(lines) > 1 and len(lines[-1]) <= 2 and narrow > width * 0.6:
        narrow -= width * 0.05
        tighter = _wrap(d, text, font, narrow)
        if len(tighter) != len(lines):
            break
        lines = tighter
    return lines


def _wrap(d: ImageDraw.ImageDraw, text: str, font: ImageFont.FreeTypeFont, width: float) -> list[str]:
    """按宽度折行：西文单词不拆开，句读跟着前一个字走。"""
    lines: list[str] = []
    for para in text.split("\n"):
        cur = ""
        for token in re.findall(r"(?:[A-Za-z0-9+#.\-]+|.)[，。、；：！？）」』》,!?]*", para):
            if cur.strip() and d.textlength((cur + token).rstrip(), font=font) > width:
                lines.append(cur.rstrip())
                cur = token.lstrip()
            else:
                cur += token
        lines.append(cur)
    return lines


class Painter:
    """拼贴版面：把一段分镜摆成纸片。"""

    def __init__(self, spec: dict, layout: Layout) -> None:
        fonts = spec["fonts"]
        self.regular = fonts["regular"]
        self.bold = fonts["bold"]
        accent = spec.get("accent")
        self.accent: RGB = (
            tuple(int(accent.lstrip("#")[i:i + 2], 16) for i in (0, 2, 4))  # type: ignore[assignment]
            if accent else brand_color()
        )
        self.layout = layout
        self.bg = mix(self.accent, (255, 255, 255), 0.90)
        self.ink = mix(self.accent, (0, 0, 0), 0.78)
        self.stickers: list[Path] = []
        if spec.get("stickers"):
            folder = Path(spec["stickers"])
            self.stickers = sorted(p for p in folder.glob("*") if p.suffix.lower() in (".jpg", ".jpeg", ".png", ".webp"))
            if not self.stickers:
                raise SpecError(f"贴纸目录里没有图片：{folder}")

    def font(self, bold: bool, size: int) -> ImageFont.FreeTypeFont:
        return ImageFont.truetype(self.bold if bold else self.regular, size)

    def page(self, seed: int) -> Image.Image:
        return collage.background(self.layout.w, self.layout.h, seed, self.accent)

    def books(self, seed: int, spots: list[tuple[float, float, float]], width: int, at: int) -> list[collage.Piece]:
        """在 [spots]（中心 x, y, 角度）各贴一张封面，相邻段不重复。"""
        out = []
        for i, (x, y, angle) in enumerate(spots):
            if not self.stickers:
                break
            photo = Image.open(self.stickers[(seed * len(spots) + i) % len(self.stickers)])
            out.append(collage.Piece(collage.polaroid(photo, width), x, y, angle, at + i, 12))
        return out

    def card(self, title: str, subtitle: str, logo: bool, seed: int) -> list[collage.Piece]:
        w, h, vertical = self.layout.w, self.layout.h, self.layout.vertical
        if vertical:
            spots = [(210, 380, -9), (880, 330, 8), (230, 1560, 7), (860, 1600, -7)]
        else:
            spots = [(240, 420, -9), (1700, 360, 8), (430, 830, 7), (1500, 840, -7)]
        out = self.books(seed, spots, 250 if vertical else 225, 0)
        size = 132 if vertical else 150
        rows = collage.cut_letters(title, size, [self.bold], self.accent, seed, w - (120 if vertical else 620))
        lines = subtitle.split("\n") if subtitle else []
        top = h / 2 - size * 1.35 * len(rows) / 2 - (50 * len(lines)) + (60 if logo else 0)
        at = 2
        if logo:
            icon = Image.open(ICON).convert("RGBA").resize((190, 190), Image.LANCZOS)
            out.append(collage.Piece(icon, w / 2, top - 120, -5, at))
        out += collage.lay_letters(rows, w / 2, top, size, at + 1)
        at = max((p.at for p in out), default=0)
        y = top + size * 1.35 * len(rows) + 80
        for line in self._lines(lines, 46, w - 160):
            out.append(collage.Piece(collage.strip(line, self.font(True, 46), seed + len(out)), w / 2, y, -1.2, at := at + 1))
            y += 96
        return out

    def flash(self, head: str, body: str, index: int, total: int, seed: int) -> list[collage.Piece]:
        out = self.card(head, body, False, seed)
        mark = collage.strip(f"{index + 1} / {total}", self.font(True, 34), seed + 50, 34)
        return [*out, collage.Piece(mark, self.layout.w / 2, self.layout.h - 110, 3, 1)]

    def _lines(self, lines: list[str], size: int, width: float) -> list[str]:
        probe = ImageDraw.Draw(Image.new("RGB", (1, 1)))
        return [x for line in lines for x in wrap(probe, line, self.font(True, size), width - 120)]

    def photo_box(self, aspect: float) -> tuple[int, int, int, int]:
        """录屏在画面上的位置（x, y, 宽, 高）；字幕条在它外面，不挡 app。"""
        w, h = self.layout.w, self.layout.h
        max_w, max_h = (w - 88, 1130) if self.layout.vertical else (1552, 873)
        k = min(max_w / aspect, max_h)
        fw, fh = round(k * aspect) & ~1, round(k) & ~1
        y = 560 + min(160, (max_h - fh) // 2) if self.layout.vertical else 56 + (max_h - fh) // 2
        return (w - fw) // 2, y, fw, fh

    def beside(self, box: tuple[int, int, int, int], seed: int) -> list[collage.Piece]:
        """压在录屏底下、从边上露出来的封面。"""
        x, y, fw, fh = box
        if self.layout.vertical:
            low = y + fh + 210
            return self.books(seed, [(230, low, -8), (850, low + 20, 7)], 260, 0)
        return self.books(seed, [(x - 60, 400 + seed % 3 * 60, -8), (x + fw + 60, 640 - seed % 3 * 70, 7)], 240, 0)

    def over(self, box: tuple[int, int, int, int], tag: str, text: str, seed: int) -> list[collage.Piece]:
        """压在录屏上面的：两条胶带、标签剪字、字幕条。"""
        x, y, fw, fh = box
        w, h = self.layout.w, self.layout.h
        a, b = ((collage.MINT, collage.PINK), (collage.YELLOW, collage.MINT), (collage.PINK, collage.YELLOW))[seed % 3]
        out = [collage.Piece(collage.tape(220, 56, a, 1), x + 16, y + 2, -32, 4, 4),
               collage.Piece(collage.tape(220, 56, b, 2), x + fw - 16, y + 2, 31, 4, 4)]
        letters = collage.cut_letters(tag, 78 if self.layout.vertical else 60, [self.bold], self.accent, seed, w)[0] if tag else []
        if self.layout.vertical:
            tag_w = sum(c.width for c in letters)
            out += collage.lay_letters([letters], 80 + tag_w / 2, 190, 78, 5) if letters else []
            lines = self._lines([text], 58, w - 40) if text else []
            if len(lines) > 2:
                raise SpecError(f"竖版字幕超过 2 行：「{text}」")
            for i, line in enumerate(lines):
                s = collage.strip(line, self.font(True, 58), seed + i)
                out.append(collage.Piece(s, 60 + s.width / 2, 385 + i * 116, -1, 6 + i))
            return out
        if text:
            s = collage.strip(text, self.font(True, 54), seed)
            tag_w = sum(c.width for c in letters)
            if s.width + tag_w > w - 80:
                raise SpecError(f"字幕条太长（{s.width + tag_w}px，最多 {w - 80}）：「{text}」")
            cx = w / 2 + tag_w / 2
            out.append(collage.Piece(s, cx, h - 84, -0.8, 6))
            if letters:
                out += collage.lay_letters([letters], cx - s.width / 2 - tag_w / 2 + 26, h - 140, 60, 7)
        elif letters:
            out += collage.lay_letters([letters], w / 2, h - 130, 60, 6)
        return out


# ───────────────────────────── ffmpeg ─────────────────────────────


def run(cmd: list[str], feed=None) -> None:
    """跑一条 ffmpeg；[feed] 逐块产出喂给 stdin 的字节。stderr 落临时文件，避免管道写满互等。"""
    with tempfile.TemporaryFile() as err:
        p = subprocess.Popen(["ffmpeg", "-hide_banner", "-v", "error", "-y", *cmd],
                             stdin=subprocess.PIPE if feed else subprocess.DEVNULL,
                             stdout=subprocess.DEVNULL, stderr=err)
        if feed:
            try:
                for chunk in feed:
                    p.stdin.write(chunk)  # type: ignore[union-attr]
                p.stdin.close()  # type: ignore[union-attr]
            except OSError:
                pass  # ffmpeg 先退出了：下面按退出码报它自己的错误
        code = p.wait()
        if code != 0:
            err.seek(0)
            raise RuntimeError(f"ffmpeg 失败（exit {code}）：{err.read().decode('utf-8', 'replace')[-3000:]}")


def ffprobe(path: Path, *args: str) -> str:
    return subprocess.run(["ffprobe", "-v", "error", *args, "-of", "csv=p=0", str(path)],
                          capture_output=True, text=True, check=True).stdout.strip()


def probe_duration(path: Path) -> float:
    return float(ffprobe(path, "-show_entries", "format=duration"))


def has_audio(path: Path) -> bool:
    return bool(ffprobe(path, "-select_streams", "a", "-show_entries", "stream=index"))


TO_YUV = ("scale=out_color_matrix=bt709:out_range=tv,format=yuv420p,"
          "setparams=color_primaries=bt709:color_trc=bt709:colorspace=bt709")
# 静图只解码一次再在内存里循环；-loop 1 会每帧重新解一遍 PNG，比编码还慢。
HOLD = f"loop=loop=-1:size=1,setpts=N/{FPS}/TB"
# 定格动画播完停在最后一格。
STILL = f"fps={FPS},tpad=stop=-1:stop_mode=clone"


def encoder(draft: bool) -> list[str]:
    # 音频先存 PCM，最后一次性压 AAC：每段各压一遍会在接缝处多出填充，越往后音画越错位。
    return ["-c:v", "libx264", "-preset", "ultrafast" if draft else "medium", "-crf", "28" if draft else "17",
            "-colorspace", "bt709", "-color_primaries", "bt709", "-color_trc", "bt709", "-color_range", "tv",
            "-r", str(FPS), "-video_track_timescale", "60000", "-c:a", "pcm_s16le", "-ar", "48000", "-ac", "2"]


def frames_of(seconds: float) -> int:
    return round(seconds * FPS)


def png_steps(frames: list[Image.Image], stem: Path) -> list[str]:
    """定格动画的每一格写成 PNG 序列，返回 ffmpeg 输入参数。"""
    for i, frame in enumerate(frames):
        frame.save(f"{stem}-{i:03d}.png", compress_level=1)
    return ["-framerate", str(collage.STEP), "-i", f"{stem}-%03d.png"]


def text_segment(painter: Painter, pieces: list[collage.Piece], seed: int, seconds: float, out: Path, draft: bool) -> None:
    frames = collage.states(painter.page(seed), pieces)
    if seconds < len(frames) / collage.STEP + 0.8:
        raise SpecError(f"文字卡只有 {seconds} 秒，进场动画放完就没时间读了")
    run([*png_steps(frames, out.with_suffix("")), "-f", "lavfi", "-i", "anullsrc=r=48000:cl=stereo",
         "-vf", f"{STILL},{TO_YUV}", "-t", f"{seconds:.3f}", *encoder(draft), str(out)])


def clip_range(seg: dict, clips: Path) -> tuple[Path, float, float]:
    src = clips / seg["file"]
    if not src.exists():
        raise SpecError(f"缺片段：{src}")
    start = float(seg.get("from", 0))
    end = min(float(seg["to"]), probe_duration(src)) if "to" in seg else probe_duration(src)
    if end - start < 1:
        raise SpecError(f"{seg['file']} 剩下不到 1 秒（from={start}, to={end:.2f}）")
    return src, start, end - start


def clip_segment(seg: dict, src: Path, start: float, dur: float, out: Path, work: Path, painter: Painter,
                 seed: int, draft: bool) -> None:
    lay = painter.layout
    crop = seg.get("vertical", {}) if lay.vertical else {}
    cx, cw = float(crop.get("x", 0)), float(crop.get("w", 1))
    if not (0 <= cx and 0 < cw and cx + cw <= 1.0001):
        raise SpecError(f"{seg['file']} 的 vertical 越界：{crop}")
    sw, sh = (int(v) for v in ffprobe(src, "-select_streams", "v:0", "-show_entries", "stream=width,height").split(","))
    box = painter.photo_box(sw * cw / sh)
    x, y, fw, fh = box
    # 三层：页面和露边的封面、录屏照片（白边 + 画面）、压在上面的胶带与字。
    under = collage.states(painter.page(seed), painter.beside(box, seed))
    clear = Image.new("RGBA", (lay.w, lay.h), (0, 0, 0, 0))
    over = collage.states(clear, painter.over(box, seg.get("tag", ""), seg.get("caption", ""), seed))
    frame = clear.copy()
    collage.shadow_paste(frame, collage.paper(fw + 32, fh + 32, collage.WHITE, 11, 2).convert("RGBA"),
                         (x - 16, y - 16), depth=16, center=False)
    frame.save(work / f"{out.stem}-frame.png", compress_level=1)
    inputs = ["-ss", f"{start}", "-t", f"{dur}", "-i", str(src),
              *png_steps(under, work / f"{out.stem}-under"), *png_steps(over, work / f"{out.stem}-over"),
              "-i", str(work / f"{out.stem}-frame.png")]
    n_in = 4
    # 照片第 2 格才拍到页面上，三格落定，与纸片同一个节奏。
    n = f"floor(t*{collage.STEP}+0.01)"
    dx, dy = f"if(eq({n},2),34,if(eq({n},3),-6,0))", f"if(lt({n},2),-3000,if(eq({n},2),-64,if(eq({n},3),10,0)))"
    graph = (f"[0:v]fps={FPS},crop=iw*{cw}:ih:iw*{cx}:0,scale={fw}:{fh}:flags=lanczos,format=gbrp[shot];"
             f"[1:v]{STILL},format=gbrp[under];[2:v]{STILL},format=gbrap[over];[3:v]format=gbrap,{HOLD}[frame];"
             f"[under][frame]overlay=x='{dx}':y='{dy}':format=gbrp[a];"
             f"[a][shot]overlay=x='{x}+{dx}':y='{y}+{dy}':format=gbrp:eof_action=repeat[b];"
             f"[b][over]overlay=0:0:format=gbrp,{TO_YUV}[v]")

    # 原声，外加 audioCues：录屏只有画面时，把 app 当时播的音频按原时刻混回来（cues.json 由录制场景写，
    # [{"atMs": 相对片段开头, "file": 同目录文件名}]，文件可以是音频也可以是带声音的视频片段）。
    if has_audio(src):
        base_audio = f"[0:a]aresample=48000,aformat=channel_layouts=stereo,apad,atrim=duration={dur:.3f}[a0];"
    else:
        base_audio = f"anullsrc=r=48000:cl=stereo,atrim=duration={dur:.3f}[a0];"
    labels = ["[a0]"]
    cue_graph = ""
    if seg.get("audioCues"):
        cues_path = Path(seg["audioCues"])
        for cue in json.loads(cues_path.read_text(encoding="utf-8")):
            at = cue["atMs"] / 1000 - start
            if at < 0 or at >= dur:
                continue
            inputs += ["-i", str(cues_path.parent / cue["file"])]
            label = f"[a{len(labels)}]"
            cue_graph += (f"[{n_in}:a]aresample=48000,aformat=channel_layouts=stereo,"
                          f"adelay={round(at * 1000)}:all=1,apad,atrim=duration={dur:.3f}{label};")
            n_in += 1
            labels.append(label)
    audio = (base_audio + cue_graph + "".join(labels)
             + f"amix=inputs={len(labels)}:normalize=0:duration=first,"
               f"afade=t=in:d={FADE},afade=t=out:st={max(0.0, dur - FADE):.3f}:d={FADE}[aout]")
    run([*inputs, "-filter_complex", graph + ";" + audio, "-map", "[v]", "-map", "[aout]",
         "-t", f"{dur:.3f}", *encoder(draft), str(out)])


# ───────────────────────────── 分镜 ─────────────────────────────


def check(spec: dict, clips: Path, painter: Painter) -> None:
    """不编码，把会让合成中途失败的问题一次列全。"""
    problems: list[str] = []
    for font in spec["fonts"].values():
        if not Path(font).exists():
            problems.append(f"缺字体：{font}")
    if problems:
        raise SpecError("\n".join(problems))
    for seg in used_segments(spec, painter.layout.name):
        try:
            if seg["type"] == "clip":
                clip_range(seg, clips)
                painter.over(painter.photo_box(16 / 9), seg.get("tag", ""), seg.get("caption", ""), 0)
            elif seg["type"] not in ("card", "flash"):
                raise SpecError(f"未知段落类型 {seg['type']}")
        except SpecError as e:
            problems.append(str(e))
    if problems:
        raise SpecError("\n".join(problems))


def compose(spec: dict, clips: Path, out: Path, layout: Layout, bgm: Path | None, bgm_volume: float, draft: bool,
            keep_work: bool) -> dict:
    painter = Painter(spec, layout)
    check(spec, clips, painter)
    work = Path(tempfile.mkdtemp(prefix="fushi-update-video-"))
    jobs = []
    marks: list[dict] = []
    clock = 0.0
    try:
        with ThreadPoolExecutor(WORKERS) as pool:
            for i, seg in enumerate(used_segments(spec, layout.name)):
                kind = seg["type"]
                begin = clock
                if kind == "card":
                    part = work / f"{i:02d}.mkv"
                    sec = frames_of(float(seg["seconds"])) / FPS
                    pieces = painter.card(seg["title"], seg.get("subtitle", ""), seg.get("logo", False), i)
                    jobs.append((part, pool.submit(text_segment, painter, pieces, i, sec, part, draft)))
                    clock += sec
                elif kind == "clip":
                    part = work / f"{i:02d}.mkv"
                    src, start, dur = clip_range(seg, clips)
                    dur = math.floor(dur * FPS) / FPS
                    jobs.append((part, pool.submit(clip_segment, seg, src, start, dur, part, work, painter, i, draft)))
                    clock += dur
                else:
                    items = seg["items"]
                    sec = frames_of(float(seg["secondsEach"])) / FPS
                    for j, (head, body) in enumerate(items):
                        part = work / f"{i:02d}-{j:02d}.mkv"
                        page = i + j * 7
                        jobs.append((part, pool.submit(text_segment, painter, painter.flash(head, body, j, len(items), page),
                                                       page, sec, part, draft)))
                        clock += sec
                marks.append({"type": kind, "start": round(begin, 3), "end": round(clock, 3),
                              "chapter": seg.get("chapter") or seg.get("tag") or seg.get("title") or "更多功能"})
            for part, job in jobs:
                job.result()
                print(f"  {part.stem} ✓", flush=True)

        listing = work / "parts.txt"
        listing.write_text("".join(f"file '{p.as_posix()}'\n" for p, _ in jobs), encoding="utf-8")
        out.parent.mkdir(parents=True, exist_ok=True)
        cmd = ["-f", "concat", "-safe", "0", "-i", str(listing)]
        if bgm:
            # 片段原声出现时 BGM 自动压低（sidechaincompress），结尾 2 秒淡出。
            cmd += ["-stream_loop", "-1", "-i", str(bgm), "-filter_complex",
                    f"[0:a]asplit[voice][key];"
                    f"[1:a]aresample=48000,aformat=channel_layouts=stereo,volume={bgm_volume},atrim=0:{clock:.3f},"
                    f"afade=t=in:d=1,afade=t=out:st={max(0.0, clock - 2):.3f}:d=2[bgm];"
                    f"[bgm][key]sidechaincompress=threshold=0.03:ratio=6:attack=20:release=400[duck];"
                    f"[voice][duck]amix=inputs=2:normalize=0:duration=first,{LOUDNORM},aresample=48000[a]",
                    "-map", "0:v", "-map", "[a]"]
        else:
            cmd += ["-af", f"{LOUDNORM},aresample=48000"]
        run([*cmd, "-c:v", "copy", "-c:a", "aac", "-b:a", "256k", "-movflags", "+faststart", str(out)])
        manifest = {"video": out.name, "layout": layout.name, "duration": round(clock, 3), "segments": marks}
        out.with_suffix(".manifest.json").write_text(json.dumps(manifest, ensure_ascii=False, indent=2),
                                                     encoding="utf-8")
        actual = probe_duration(out)
        if abs(actual - clock) > 0.2:
            raise RuntimeError(f"成片 {actual:.2f} 秒，与分镜累计 {clock:.2f} 秒对不上，章节会错位")
        print(f"完成：{out}（{actual:.1f} 秒）")
        return manifest
    finally:
        if keep_work:
            print(f"中间产物：{work}")
        else:
            shutil.rmtree(work, ignore_errors=True)


def main() -> None:
    sys.stdout.reconfigure(encoding="utf-8")  # type: ignore[union-attr]
    sys.stderr.reconfigure(encoding="utf-8")  # type: ignore[union-attr]
    ap = argparse.ArgumentParser()
    ap.add_argument("--spec", required=True, type=Path)
    ap.add_argument("--clips", required=True, type=Path)
    ap.add_argument("--out", required=True, type=Path)
    ap.add_argument("--layout", choices=sorted(LAYOUTS), default="horizontal")
    ap.add_argument("--bgm", type=Path)
    ap.add_argument("--bgm-volume", type=float, default=0.35)
    ap.add_argument("--draft", action="store_true")
    ap.add_argument("--check", action="store_true")
    ap.add_argument("--keep-work", action="store_true")
    args = ap.parse_args()
    spec = json.loads(args.spec.read_text(encoding="utf-8"))
    layout = LAYOUTS[args.layout]
    try:
        if args.check:
            check(spec, args.clips, Painter(spec, layout))
            print("分镜没问题")
            return
        compose(spec, args.clips, args.out, layout, args.bgm, args.bgm_volume, args.draft, args.keep_work)
    except SpecError as e:
        raise SystemExit(f"分镜有问题：\n{e}")


if __name__ == "__main__":
    main()
