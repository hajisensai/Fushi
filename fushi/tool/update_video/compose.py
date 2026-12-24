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
无配音：字幕条烧进画面，片段保留 app 原声，--bgm 给了就垫在下面（片段原声处自动压低）。

成片旁边写 <成片名>.manifest.json（每段的起止时刻），publish_kit.py 据此出章节与配图。
--draft 出小图快速预览（看节奏用）；--check 只校验 spec 与片段是否齐全、字幕条放不放得下。
只依赖 PATH 上的 ffmpeg 与 Pillow。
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

from storyboard import used_segments

FPS = 60
SLIDE_IN, SLIDE_OUT = 0.42, 0.24  # 片段滑入 / 滑出（秒）：前一段加速离场、后一段接着这个速度刹停
FADE = 0.3  # 文字卡收尾（秒）：文字淡出，底图不动
ENTER = 0.7  # 卡片每行文字的进场时长（秒）
STAGGER = 0.12  # 行与行错开（秒）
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


def cookie(cx: float, cy: float, r: float, n: int = 12, depth: float = 0.06) -> list[tuple[float, float]]:
    """M3E cookie 形状：半径随角度起伏。"""
    out = []
    for i in range(720):
        t = 2 * math.pi * i / 720
        rr = r * (1 + depth * math.cos(n * t))
        out.append((cx + rr * math.cos(t), cy + rr * math.sin(t)))
    return out


def ease_out(t: float) -> float:
    t = min(1.0, max(0.0, t))
    return 1 - (1 - t) ** 4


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
        self.soft = mix(self.ink, self.bg, 0.3)
        self.background = self._background()

    def font(self, bold: bool, size: int) -> ImageFont.FreeTypeFont:
        return ImageFont.truetype(self.bold if bold else self.regular, size)

    def _background(self) -> Image.Image:
        w, h = self.layout.w, self.layout.h
        s = 2  # 两倍画再缩，形状边缘不起锯齿
        img = Image.new("RGB", (w * s, h * s), self.bg)
        d = ImageDraw.Draw(img)
        d.polygon(cookie((w - 130) * s, (h - 60) * s, 430 * s), fill=mix(self.accent, self.bg, 0.72))
        d.polygon(cookie(90 * s, 40 * s, 300 * s, 9, 0.08), fill=mix(self.accent, self.bg, 0.84))
        return img.resize((w, h), Image.LANCZOS)

    def _layer(self) -> tuple[Image.Image, ImageDraw.ImageDraw]:
        # 透明层的底色取背景色：抗锯齿边缘插值时才不会发黑。
        img = Image.new("RGBA", (self.layout.w, self.layout.h), (*self.bg, 0))
        return img, ImageDraw.Draw(img)

    def _text_layers(self, text: str, y: int, bold: bool, size: int, fill: RGB, step: float) -> tuple[list[Image.Image], int]:
        """逐行一层，返回（层, 下一行的 y）。"""
        cx = self.layout.w // 2
        font = self.font(bold, size)
        probe = ImageDraw.Draw(Image.new("RGB", (1, 1)))
        out = []
        for line in wrap(probe, text, font, self.layout.w - 160):
            img, d = self._layer()
            d.text((cx, y), line, font=font, fill=(*fill, 255), anchor="ma")
            out.append(img)
            y += round(size * step)
        return out, y

    def card(self, title: str, subtitle: str, logo: bool) -> list[Image.Image]:
        cy = self.layout.h // 2
        layers: list[Image.Image] = []
        y = cy - (110 if subtitle else 70)
        if logo:
            img, _ = self._layer()
            icon = Image.open(ICON).convert("RGBA").resize((210, 210), Image.LANCZOS)
            img.paste(icon, (self.layout.w // 2 - 105, cy - 330), icon)
            layers.append(img)
            y = cy - 70
        got, y = self._text_layers(title, y, True, 108 if not self.layout.vertical else 96, self.ink, 1.3)
        layers += got
        if subtitle:
            got, _ = self._text_layers(subtitle, y + 24, False, 48, self.soft, 1.45)
            layers += got
        return layers

    def flash(self, head: str, body: str) -> list[Image.Image]:
        cy = self.layout.h // 2
        layers, y = self._text_layers(head, cy - 150, True, 100, self.ink, 1.3)
        got, _ = self._text_layers(body, y + 24, False, 48, self.soft, 1.45)
        return layers + got

    def flash_base(self, index: int, total: int) -> Image.Image:
        img = self.background.copy()
        d = ImageDraw.Draw(img)
        # 底部进度条：当前项是长药丸（M3E 页点）。
        gap, r, long = 20, 9, 56
        width = (total - 1) * (2 * r + gap) + long
        x, y = (self.layout.w - width) // 2, self.layout.h - 170
        for i in range(total):
            w = long if i == index else 2 * r
            c = self.accent if i == index else mix(self.accent, self.bg, 0.65)
            d.rounded_rectangle((x, y, x + w, y + 2 * r), r, fill=c)
            x += w + gap
        return img

    def caption(self, text: str, tag: str, top: bool) -> Image.Image:
        """片段上的字幕（RGBA）：横版是压在画面上的一条，竖版是画面上方的标题区。"""
        w, h = self.layout.w, self.layout.h
        img = Image.new("RGBA", (w, h), (*self.ink, 0))
        d = ImageDraw.Draw(img)
        if self.layout.vertical:
            y = 210
            if tag:
                ft = self.font(True, 44)
                tw = d.textlength(tag, font=ft) + 64
                d.rounded_rectangle((70, y, 70 + tw, y + 84), 42, fill=(*self.accent, 255))
                d.text((70 + tw / 2, y + 42), tag, font=ft, fill=(255, 255, 255, 255), anchor="mm")
                y += 120
            fc = self.font(True, 62)
            lines = wrap(d, text, fc, w - 140)
            if len(lines) > 3:
                raise SpecError(f"竖版字幕超过 3 行：「{text}」")
            for line in lines:
                d.text((70, y), line, font=fc, fill=(*self.ink, 255))
                y += 84
            return img
        if not text and not tag:
            return img
        fc, ftag, pad = self.font(True, 50), self.font(True, 34), 34
        tagw = d.textlength(tag, font=ftag) + 44 if tag else 0
        box_w = d.textlength(text, font=fc) + tagw + pad * 2 + (24 if tag else 0)
        if box_w > w - 120:
            raise SpecError(f"字幕条太长（{box_w:.0f}px，最多 {w - 120}）：「{text}」")
        x0 = (w - box_w) / 2
        # 顶部：片段自带字幕（番剧台词）在底部时不挡它。
        y0, y1 = (70, 180) if top else (h - 190, h - 80)
        d.rounded_rectangle((x0, y0, x0 + box_w, y1), 36, fill=(*mix(self.ink, (0, 0, 0), 0.3), 232))
        x = x0 + pad
        if tag:
            d.rounded_rectangle((x, y0 + 26, x + tagw, y1 - 26), 29, fill=(*self.accent, 255))
            d.text((x + tagw / 2, (y0 + y1) / 2), tag, font=ftag, fill=(255, 255, 255, 255), anchor="mm")
            x += tagw + 24
        d.text((x, (y0 + y1) / 2), text, font=fc, fill=(255, 255, 255, 255), anchor="lm")
        return img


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


def encoder(draft: bool) -> list[str]:
    # 音频先存 PCM，最后一次性压 AAC：每段各压一遍会在接缝处多出填充，越往后音画越错位。
    return ["-c:v", "libx264", "-preset", "ultrafast" if draft else "medium", "-crf", "28" if draft else "17",
            "-colorspace", "bt709", "-color_primaries", "bt709", "-color_trc", "bt709", "-color_range", "tv",
            "-r", str(FPS), "-video_track_timescale", "60000", "-c:a", "pcm_s16le", "-ar", "48000", "-ac", "2"]


def frames_of(seconds: float) -> int:
    return round(seconds * FPS)


def card_frames(base: Image.Image, layers: list[Image.Image]):
    """卡片进场：逐层上移 + 淡入，亚像素位移（整像素位移在缓动尾段会一格一格跳）。"""
    boxes = [layer.getbbox() for layer in layers]
    rise = 46
    total = frames_of(ENTER + STAGGER * (len(layers) - 1))
    for n in range(total + 1):
        frame = base.copy()
        for i, (layer, box) in enumerate(zip(layers, boxes)):
            if box is None:
                continue
            e = ease_out((n / FPS - i * STAGGER) / ENTER)
            if e <= 0:
                continue
            x0, y0, x1, y1 = box
            part = layer.crop((x0, y0 - 1, x1, y1 + rise + 1))
            dy = (1 - e) * rise
            if dy > 0.01:
                part = part.transform(part.size, Image.AFFINE, (1, 0, 0, 0, 1, -dy), Image.BICUBIC)
            part.putalpha(part.getchannel("A").point(lambda v, e=e: round(v * e)))
            frame.paste(part, (x0, y0 - 1), part)
        yield frame.tobytes()


def slide_x(dur: float) -> str:
    """片段的横向位移（像素，overlay 的 x 表达式）：右侧刹停入场，向左加速离场。"""
    return (f"W*pow(1-clip(t/{SLIDE_IN},0,1),4)"
            f"-W*pow(clip((t-{dur - SLIDE_OUT:.3f})/{SLIDE_OUT},0,1),3)")


def text_segment(painter: Painter, base: Image.Image, layers: list[Image.Image], seconds: float, out: Path,
                 draft: bool, fade_out: bool) -> None:
    lay = painter.layout
    if seconds < ENTER + STAGGER * (len(layers) - 1) + 0.8:
        raise SpecError(f"文字卡只有 {seconds} 秒，进场动画放完就没时间读了")
    graph = f"[0:v]tpad=stop_mode=clone:stop_duration={seconds},trim=duration={seconds:.3f},format=gbrp,settb=1/{FPS}"
    plate = out.with_suffix(".plate.png")
    painter.background.save(plate)
    if fade_out:
        graph += (f"[text];[2:v]format=gbrp,{HOLD},fps={FPS},trim=duration={seconds:.3f},settb=1/{FPS}[plate];"
                  f"[text][plate]xfade=transition=fade:duration={FADE}:offset={seconds - FADE:.3f}")
    run(["-f", "rawvideo", "-pix_fmt", "rgb24", "-s", f"{lay.w}x{lay.h}", "-r", str(FPS), "-i", "-",
         "-f", "lavfi", "-i", "anullsrc=r=48000:cl=stereo", "-i", str(plate),
         "-filter_complex", graph + "," + TO_YUV + "[v]", "-map", "[v]", "-map", "1:a",
         "-t", f"{seconds:.3f}", *encoder(draft), str(out)], feed=card_frames(base, layers))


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
                 draft: bool) -> None:
    lay = painter.layout
    cap = work / (out.stem + "-cap.png")
    painter.caption(seg.get("caption", ""), seg.get("tag", ""), seg.get("captionPos") == "top").save(cap)
    base = work / (out.stem + "-base.png")
    painter.background.save(base)
    inputs = ["-ss", f"{start}", "-t", f"{dur}", "-i", str(src), "-i", str(cap), "-i", str(base)]
    slide = slide_x(dur)
    if lay.vertical:
        # 竖版：品牌底 + 上方大字 + 下方圆角画面。
        crop = seg.get("vertical", {})
        cx, cw = float(crop.get("x", 0)), float(crop.get("w", 1))
        if not (0 <= cx and 0 < cw and cx + cw <= 1.0001):
            raise SpecError(f"{seg['file']} 的 vertical 越界：{crop}")
        sw, sh = (int(v) for v in ffprobe(src, "-select_streams", "v:0", "-show_entries", "stream=width,height").split(","))
        box_w, box_h = lay.w - 80, lay.h - 760
        k = min(box_w / (sw * cw), box_h / sh)
        fw, fh = round(sw * cw * k) & ~1, round(sh * k) & ~1
        mask = work / (out.stem + "-mask.png")
        big = Image.new("L", (fw * 4, fh * 4), 0)
        ImageDraw.Draw(big).rounded_rectangle((0, 0, fw * 4 - 1, fh * 4 - 1), 144, fill=255)
        big.resize((fw, fh), Image.LANCZOS).save(mask)
        inputs += ["-i", str(mask)]
        graph = (f"[0:v]fps={FPS},crop=iw*{cw}:ih:iw*{cx}:0,scale={fw}:{fh}:flags=lanczos,format=gbrp[fg];"
                 f"[3:v]format=gray,{HOLD}[m];[fg][m]alphamerge[card];"
                 f"[2:v]format=gbrp,{HOLD}[canvas];[canvas][card]overlay=x='(W-w)/2+{slide}':y={560 + min(140, (box_h - fh) // 2)}:format=gbrp:shortest=1[base];")
        n_in = 4
    else:
        # 横版：同比例铺满；竖长片段（漫画）两侧用模糊放大的同一画面垫底。
        graph = (f"[0:v]fps={FPS},split[a][b];"
                 f"[a]scale={lay.w // 4}:{lay.h // 4}:force_original_aspect_ratio=increase,"
                 f"crop={lay.w // 4}:{lay.h // 4},boxblur=10:2,eq=brightness=-0.08,scale={lay.w}:{lay.h}[bg];"
                 f"[b]scale={lay.w}:{lay.h}:force_original_aspect_ratio=decrease:flags=lanczos[fg];"
                 f"[bg][fg]overlay=(W-w)/2:(H-h)/2:format=gbrp[base];")
        n_in = 3
    # 字幕条跟在画面后面进场（慢半拍），离场前先收掉。
    graph += (f"[1:v]format=rgba,{HOLD},fade=t=in:st=0.4:d=0.35:alpha=1,"
              f"fade=t=out:st={max(0.0, dur - 0.6):.3f}:d=0.3:alpha=1[cap];"
              f"[base][cap]overlay=0:'if(lt(t,1.2),28*pow(1-clip((t-0.4)/0.7,0,1),4),0)':format=gbrp:shortest=1")
    if not lay.vertical:
        graph += (f"[full];[2:v]format=gbrp,{HOLD}[canvas];"
                  f"[canvas][full]overlay=x='{slide}':y=0:format=gbrp:shortest=1")
    graph += "," + TO_YUV + "[v]"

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
                painter.caption(seg.get("caption", ""), seg.get("tag", ""), False)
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
                    layers = painter.card(seg["title"], seg.get("subtitle", ""), seg.get("logo", False))
                    jobs.append((part, pool.submit(text_segment, painter, painter.background, layers, sec, part,
                                                   draft, True)))
                    clock += sec
                elif kind == "clip":
                    part = work / f"{i:02d}.mkv"
                    src, start, dur = clip_range(seg, clips)
                    dur = math.floor(dur * FPS) / FPS
                    jobs.append((part, pool.submit(clip_segment, seg, src, start, dur, part, work, painter, draft)))
                    clock += dur
                else:
                    items = seg["items"]
                    sec = frames_of(float(seg["secondsEach"])) / FPS
                    for j, (head, body) in enumerate(items):
                        part = work / f"{i:02d}-{j:02d}.mkv"
                        # 组内直接切，只在整组末尾过渡（逐张淡出会一闪一闪）。
                        jobs.append((part, pool.submit(text_segment, painter, painter.flash_base(j, len(items)),
                                                       painter.flash(head, body), sec, part, draft,
                                                       j == len(items) - 1)))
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
