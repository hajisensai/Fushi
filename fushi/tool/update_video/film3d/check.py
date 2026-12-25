"""成片检查：黑帧、卡帧、意外的硬切、闪白、响度、音画长度；另出给人和多模态模型看的逐帧胶片条。"""
import re, subprocess
from pathlib import Path


def ff(*a):
    return subprocess.run(['ffmpeg', '-hide_banner', *map(str, a)], capture_output=True, text=True, encoding='utf-8', errors='replace').stderr


def levels(video, work):
    log = work / 'yavg.txt'; name = str(log).replace('\\', '/').replace(':', '\\:')
    ff('-i', video, '-vf', f"scale=320:-2,split[a][b];[a]signalstats,metadata=print:key=lavfi.signalstats.YAVG:file='{name}.l'[x];[b]tblend=all_mode=difference,signalstats,metadata=print:key=lavfi.signalstats.YAVG:file='{name}'[y];[x][y]overlay", '-an', '-f', 'null', '-')
    f = lambda p: [float(v) for v in re.findall(r'YAVG=([\d.]+)', Path(p).read_text())]
    return f(str(log) + '.l'), f(log)


def report(film, spec, work, out, FPS=60):
    bad = []; beat = lambda k: spec['bgm']['first'] + spec['bgm']['beat'] * k; lum, d = levels(out, work); want = round(film['end'] * FPS)
    if abs(len(lum) - want) > 1: bad.append(f'帧数 {len(lum)}，应为 {want}')
    black = [i for i in range(30, len(lum) - 45) if lum[i] < 18]
    if black: bad.append(f'黑帧 {black[:5]}')
    still = [i for i in range(30, len(d) - 30) if d[i] < .03]
    if still: bad.append(f'卡帧 {still[:5]}')
    # 硬切：某一帧的变化远大于前后几帧。故意的只有两处：起势，和点字幕后弹出词典
    ok = [(beat(14), .15), (beat(film['timeline']['lookup'] + spec['lookup']['clickBeat']), .4)]
    cut = [i for i in range(4, len(d) - 4) if d[i] > 7 and d[i] > 2 * max(d[i - 2], d[i - 1], d[i + 1], d[i + 2]) and not any(-.15 < i / FPS - x < y for x, y in ok)]
    if cut: bad.append('疑似硬切 ' + '、'.join(f'{i / FPS:.2f}s' for i in cut[:8]))
    flash = [i for i in range(4, len(lum) - 4) if lum[i] > 1.2 * max(lum[i - 4], lum[i + 4]) and abs(i / FPS - beat(14)) > .3]
    if flash: bad.append('疑似闪白 ' + '、'.join(f'{i / FPS:.2f}s' for i in flash[:8]))
    e = ff('-i', out, '-vn', '-af', 'ebur128=peak=true', '-f', 'null', '-'); i, p = (float(re.findall(k, e)[-1]) for k in (r'I:\s+(-?[\d.]+) LUFS', r'Peak:\s+(-?[\d.]+) dBFS'))
    if not -16 <= i <= -13 or p > -.8: bad.append(f'响度 {i} LUFS、峰值 {p} dBFS')
    print(f'{len(lum)} 帧，{i} LUFS，峰值 {p} dBFS'); print('检查没过：\n  ' + '\n  '.join(bad) if bad else '检查通过'); return 1 if bad else 0


def strip(video, png, a, b, n=12, cols=4, w=640):
    """[a, b] 秒之间均匀取 n 帧拼成一张，看转场连不连贯。"""
    r = n / (b - a); subprocess.run(['ffmpeg', '-v', 'error', '-y', '-ss', str(a), '-t', str(b - a), '-i', str(video), '-vf', f'fps={r},scale={w}:-2,tile={cols}x{-(-n // cols)}:padding=6', '-frames:v', '1', '-q:v', '3', str(png)], check=True)
