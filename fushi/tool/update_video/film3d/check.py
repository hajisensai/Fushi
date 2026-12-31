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


def recorded(film, work, t, FPS=60):
    """这一刻的跳变是不是录像自己的（番剧切镜头、弹窗关掉）：去切好的画面里比前后两帧。切好的画面总是 60 帧，草稿也一样。"""
    from PIL import Image, ImageChops, ImageStat
    tl, b = film['timeline'], film['bgm']; beat = lambda k: b['first'] + b['beat'] * k; feats = film['features']; ends = tl['features'][1:] + [tl.get('recap', tl['outro'])]; at = []
    at += [(p['clip'], beat(k), beat(k - 1), beat(z + 1)) for p, k, z in zip(film['pages'], tl['pages'], tl['pages'][1:] + tl['features'][:1])]
    at += [(p['clip'], beat(k - (0 if i == film['lookup']['index'] else 1.6)), beat(k - 1.6), beat(z + 1.6)) for i, (p, k, z) in enumerate(zip(feats, tl['features'], ends))]
    hits = [(c, round((t - z) * FPS)) for c, z, a, e in at if a <= t <= e]
    if 'recap' in tl and beat(tl['recap'] - .9) <= t <= beat(tl['outro'] + 1): hits += [(p['clip'], round(film['clips'][p['clip']]['n'] * .25 + (t - beat(tl['recap'] - .9)) * FPS) % film['clips'][p['clip']]['n']) for p in film['pages'] + feats + film.get('recap', {}).get('extra', [])]
    def jump(c, i):
        n = film['clips'][c]['n']; g = [Image.open(work / 'clips' / c / f'{min(max(k, 0), n - 1) + 1:05d}.jpg').convert('L').resize((96, 54)) for k in (i - 4, i + 4)]
        return ImageStat.Stat(ImageChops.difference(*g)).mean[0] > 8
    return any(jump(c, i) for c, i in hits)


def report(film, spec, work, out, FPS=60):
    bad = []; beat = lambda k: spec['bgm']['first'] + spec['bgm']['beat'] * k; lum, d = levels(out, work); want = round(film['end'] * FPS)
    if abs(len(lum) - want) > 1: bad.append(f'帧数 {len(lum)}，应为 {want}')
    black = [i for i in range(30, len(lum) - 45) if lum[i] < 18]
    if black: bad.append(f'黑帧 {black[:5]}')
    still = [i for i in range(30, len(d) - 30) if d[i] < .03]
    if still: bad.append(f'卡帧 {still[:5]}')
    # 硬切：某一帧的变化远大于前后几帧。故意的只有两处：起势，和点字幕后弹出词典
    ok = [(beat(14), .15), (beat(film['timeline']['lookup'] + next(p['clickBeat'] for p in spec['features'] if 'word' in p)), .4)]
    cut = [i for i in range(4, len(d) - 4) if d[i] > 7 and d[i] > 2 * max(d[i - 2], d[i - 1], d[i + 1], d[i + 2]) and not any(-.15 < i / FPS - x < y for x, y in ok)]
    own = [i for i in cut if recorded(film, work, i / FPS)]; cut = [i for i in cut if i not in own]
    if own: print('录像自己的切换（不算错）：' + '、'.join(f'{i / FPS:.2f}s' for i in own))
    if cut: bad.append('疑似硬切 ' + '、'.join(f'{i / FPS:.2f}s' for i in cut[:8]))
    flash = [i for i in range(4, len(lum) - 4) if lum[i] > 1.2 * max(lum[i - 4], lum[i + 4]) and abs(i / FPS - beat(14)) > .3]
    if flash: bad.append('疑似闪白 ' + '、'.join(f'{i / FPS:.2f}s' for i in flash[:8]))
    e = ff('-i', out, '-vn', '-af', 'ebur128=peak=true', '-f', 'null', '-'); i, p = (float(re.findall(k, e)[-1]) for k in (r'I:\s+(-?[\d.]+) LUFS', r'Peak:\s+(-?[\d.]+) dBFS'))
    if not -16 <= i <= -13 or p > -.8: bad.append(f'响度 {i} LUFS、峰值 {p} dBFS')
    print(f'{len(lum)} 帧，{i} LUFS，峰值 {p} dBFS'); print('检查没过：\n  ' + '\n  '.join(bad) if bad else '检查通过'); return 1 if bad else 0


def strip(video, png, a, b, n=12, cols=4, w=640):
    """[a, b] 秒之间均匀取 n 帧拼成一张，看转场连不连贯。"""
    r = n / (b - a); subprocess.run(['ffmpeg', '-v', 'error', '-y', '-ss', str(a), '-t', str(b - a), '-i', str(video), '-vf', f'fps={r},scale={w}:-2,tile={cols}x{-(-n // cols)}:padding=6', '-frames:v', '1', '-q:v', '3', str(png)], check=True)
