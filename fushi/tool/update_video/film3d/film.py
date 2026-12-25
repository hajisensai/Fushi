"""3D 短片：分镜 → 素材 → 渲染 → 混音 → 检查 → 审片 / 发布包。字段与素材见同目录 README.md。

  python film.py <项目目录> new                 # 建一个新项目：放好示例分镜，列出要准备的素材
  python film.py <项目目录> lint                # 只查分镜和素材齐不齐，不渲染
  python film.py <项目目录> draft [--review]    # 低清草稿；--review 顺带送多模态模型审片
  python film.py <项目目录> final               # 1080p60 成片；分镜写了 publish 就一起出发布包
  python film.py <项目目录> still 0.8 9.9       # 看某几秒的静帧，在 work/shots

每一步都有缓存：改哪段只重做哪段，重复执行不费时间。
"""
import argparse, hashlib, json, math, os, shutil, subprocess, sys, time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE / 'pylib'))         # pip install --target pylib fonttools skia-pathops
FPS, W, H = 60, 1920, 1080
FONTS = {'sans': 'C:/Windows/Fonts/NotoSansSC-VF.ttf', 'serif': 'C:/Windows/Fonts/NotoSerifJP-VF.ttf'}


def run(cmd, **kw):
    return subprocess.run([str(c) for c in cmd], check=True, **kw)


def timeline(spec):
    """各段的起始拍号。片头固定 14 拍（四个词各 2 拍 + 封面墙）；查词段 9.6 拍；片尾 13.7 拍；中间各段的长度由分镜给。"""
    def starts(at, parts):
        out = []
        for p in parts:
            out.append(round(at, 3)); at += p['beats']
        return out, round(at, 3)
    pages, lookup = starts(14, spec['pages'])
    features, outro = starts(lookup + 9.6, spec['features'])
    if len(spec['titles']) != 4: raise SystemExit('片头要正好四个词，少了会空出一截隧道')
    return {'titles': [1, 3, 5, 7], 'wall': 9.7, 'drop': 14, 'pages': pages, 'lookup': lookup, 'features': features, 'outro': outro}


def beat(spec, k):
    return spec['bgm']['first'] + spec['bgm']['beat'] * k


def film_json(spec):
    tl = timeline(spec)
    return {**{k: spec[k] for k in ('bgm', 'titles', 'wall', 'outro')}, 'timeline': tl, 'end': round(beat(spec, tl['outro'] + 13.7), 3)}


# ── 素材 ──

def prep_atlas(spec, assets, work):
    from PIL import Image, ImageOps
    d = assets / spec['posters']; m = json.loads((d / 'posters.json').read_text(encoding='utf-8'))
    col, cw, ch = 16, 480, 720; n = len(m) // col * col
    if n < 160: raise SystemExit(f'封面只有 {len(m)} 张，至少要 160 张才不显重复')
    o = Image.new('RGB', (cw * col, ch * (n // col)))
    for i, x in enumerate(m[:n]):
        o.paste(ImageOps.fit(Image.open(d / x['file']).convert('RGB'), (cw, ch), Image.LANCZOS), (i % col * cw, i // col * ch))
    o.save(work / 'atlas.jpg', quality=93, subsampling=0)
    (work / 'atlas.json').write_text(json.dumps({'n': n, 'col': col, 'row': n // col}))
    shutil.copy(assets / spec['icon'], work / 'icon.png'); return f'封面 {n} 张'


def prep_glyphs(spec, work):
    import pathops   # 可变字体的笔画互相重叠，先合并成一个轮廓再挤出，否则接缝处有线
    from fontTools.pens.recordingPen import DecomposingRecordingPen
    from fontTools.subset import Subsetter
    from fontTools.ttLib import TTFont
    from fontTools.varLib.instancer import instantiateVariableFont

    def glyphs(font, chars):
        f = TTFont(font); s = Subsetter(); s.populate(unicodes=[ord(c) for c in chars]); s.subset(f)
        if 'fvar' in f: f = instantiateVariableFont(f, {'wght': 900})
        gs, cm, up, r = f.getGlyphSet(), f.getBestCmap(), f['head'].unitsPerEm, {}
        for c in chars:
            if ord(c) not in cm: raise SystemExit(f'字体里没有「{c}」')
            k = pathops.Path(); gs[cm[ord(c)]].draw(k.getPen(glyphSet=gs)); k.simplify(fix_winding=True, clockwise=False)
            p = DecomposingRecordingPen(gs); k.draw(p)
            r[c] = {'w': gs[cm[ord(c)]].width / up, 'd': [[op, [None if q is None else [q[0] / up, q[1] / up] for q in a]] for op, a in p.value]}
        return r
    sans = ''.join(dict.fromkeys(''.join(spec['titles']) + spec['wall']['word'] + spec['outro']['word']))
    serif = ''.join(dict.fromkeys(spec['lookup']['word']))
    (work / 'glyphs.json').write_text(json.dumps({'sans': glyphs(FONTS['sans'], sans), 'serif': glyphs(FONTS['serif'], serif)}))
    return f'字形 {len(sans) + len(serif)} 个'


def smooth_scroll(d, n, region):
    """录像里滚动的步子忽大忽小（停一两帧再猛跳）。量出每帧滚到哪、把曲线抹匀，再按曲线从前后两帧原画面重取。

    region = {"area": [左, 上, 右, 下], "fixed": [不跟着滚的悬浮按钮框…]}。返回相邻两帧步长的最大突变（前, 后）。
    """
    import numpy as np
    from PIL import Image
    x0, y0, x1, y1 = region['area']; P = lambda i: d / f'{i + 1:05d}.jpg'; load = lambda i: np.asarray(Image.open(P(i)).convert('RGB'))
    strip_ = lambda i: np.asarray(Image.open(P(i)).convert('L'), np.float32)[y0:y1, x0:x1:9]
    R = 320; h = y1 - y0 - R

    def shift(A, B):
        if np.abs(A - B).mean() < .3: return 0
        c = [float(np.abs(A[k:h + k:3] - B[:h:3]).mean()) for k in range(R)]; k = int(np.argmin(c))
        return k if c[k] < 14 and c[k] < .7 * c[0] else 0      # 对不上就当没滚：淡入、悬停之类
    y = np.zeros(n); A = strip_(0)
    for i in range(1, n): B = strip_(i); y[i] = y[i - 1] + shift(A, B); A = B
    g = np.exp(-(np.arange(-12, 13) / 5.) ** 2 / 2); g /= g.sum(); s = np.convolve(np.pad(y, 12, 'edge'), g, 'valid')
    jump = lambda v: float(np.abs(np.diff(v, 2)).max()) if n > 2 else 0.
    tmp = d.with_name(d.name + '~'); shutil.rmtree(tmp, ignore_errors=True); tmp.mkdir()

    def make(i):
        lo = np.flatnonzero(y <= s[i] + 1e-6); a = lo[np.argmin(np.abs(lo - i))] if y[lo[-1]] == y[i] else lo[-1]; hi = np.flatnonzero(y >= s[i] - 1e-6); b = hi[0] if len(hi) else a
        o = int(round(s[i] - y[a])); A = load(a); c = load(i).copy()
        if o or a != i:
            c[y0:y1, x0:x1] = A[y0:y1, x0:x1]
            if o:
                k = int(round(y[b] - y[a])); B = load(b); c[y0:y1 - o, x0:x1] = A[y0 + o:y1, x0:x1]; c[y1 - o:y1, x0:x1] = B[y1 - k:y1 - k + o, x0:x1]
                for u, v, p, q in region.get('fixed', []): c[v - o:v, u:p] = B[v - k:v - k + o, u:p]   # 按钮的旧影子
            for u, v, p, q in region.get('fixed', []): c[v:q, u:p] = load(i)[v:q, u:p]
        Image.fromarray(c).save(tmp / P(i).name, quality=95, subsampling=0)
    with ThreadPoolExecutor(6) as ex: list(ex.map(make, range(n)))
    shutil.rmtree(d); tmp.rename(d); return jump(y), jump(np.round(s))


def clip_list(spec):
    """(名字, 源文件, 起点秒, 需要的秒数, 滚动区)。屏幕提前露面、滑走也要画面，所以两头都多留。"""
    b = spec['bgm']['beat']; out = []
    for i, p in enumerate(spec['pages']): out.append((f'p{i}', p['src'], p['from'], (p['beats'] + 1.2) * b, p.get('scroll')))
    out.append(('vid', spec['lookup']['src'], spec['lookup']['from'], 11.2 * b, None))
    for i, p in enumerate(spec['features']): out.append((f'f{i}', p['src'], p['from'], (p['beats'] + 3.4) * b, p.get('scroll')))
    return out


def prep_clip(c, assets, work):
    name, src, at, sec, scroll = c; d = work / 'clips' / name; st = (assets / src).stat(); key = digest('v1', src, st.st_size, st.st_mtime_ns, at, round(sec, 4), scroll); kf = d.with_suffix('.key')
    if d.exists() and kf.exists() and kf.read_text() == key: return name, len(list(d.iterdir())), '没变，沿用'
    kf.unlink(missing_ok=True)
    if d.exists(): shutil.rmtree(d)
    d.mkdir(parents=True)
    run(['ffmpeg', '-v', 'error', '-y', '-ss', f'{max(0, at - .5 / FPS):.4f}', '-i', assets / src, '-frames:v', math.ceil(sec * FPS), '-vf', f'scale={W}:{H}:flags=lanczos,format=yuvj444p', '-q:v', '2', d / '%05d.jpg'])
    n = len(list(d.iterdir()))
    if n < sec * FPS * .6: raise SystemExit(f'{src} 从 {at} 秒起只有 {n} 帧，不够 {sec:.1f} 秒')
    j = smooth_scroll(d, n, scroll) if scroll else None; kf.write_text(key)
    return name, n, f'滚动步长最大突变 {j[0]:.0f} → {j[1]:.0f} 像素' if j else '已切好'


def atlas_key(spec, assets):
    """封面图集的指纹：清单、清单里的每张图、图标。换了同名图片也要重做（写法同 prep_clip）。"""
    d = assets / spec['posters']; text = (d / 'posters.json').read_text(encoding='utf-8'); stamp = lambda f: (f.stat().st_size, f.stat().st_mtime_ns)
    return digest('v2', text, [stamp(d / x['file']) for x in json.loads(text)], spec['icon'], stamp(assets / spec['icon']))


def prep(spec, assets, work):
    work.mkdir(parents=True, exist_ok=True); jobs = []
    with ThreadPoolExecutor(4) as ex:
        gk = digest('v1', spec['titles'], spec['wall']['word'], spec['outro']['word'], spec['lookup']['word']); ak = atlas_key(spec, assets)
        for key, name, fn in ((gk, 'glyphs.json', lambda: prep_glyphs(spec, work)), (ak, 'atlas.jpg', lambda: prep_atlas(spec, assets, work))):
            if not ((work / name).exists() and (work / f'{name}.key').exists() and (work / f'{name}.key').read_text() == key): jobs.append(ex.submit(lambda fn=fn, name=name, key=key: (fn(), (work / f'{name}.key').write_text(key))[0]))
        clips = [ex.submit(prep_clip, c, assets, work) for c in clip_list(spec)]
        for j in jobs: print(j.result())
        for c in clips:
            print('片段 %s：%d 帧，%s' % c.result(), flush=True)
    write_film(spec, work)


def write_film(spec, work):
    f = film_json(spec); count = lambda k: len(list((work / 'clips' / k).glob('*.jpg')))
    pick = lambda p, k: {**{a: p[a] for a in ('tag', 'caption')}, 'clip': k, 'at': 0}
    f['pages'] = [pick(p, f'p{i}') for i, p in enumerate(spec['pages'])]
    f['features'] = [pick(p, f'f{i}') for i, p in enumerate(spec['features'])]
    f['lookup'] = {**pick(spec['lookup'], 'vid'), **{k: spec['lookup'][k] for k in ('word', 'reading', 'meaning', 'click', 'clickBeat')}}
    f['clips'] = {k: {'n': count(k)} for k in [x['clip'] for x in f['pages'] + f['features']] + ['vid']}
    (work / 'film.json').write_text(json.dumps(f, ensure_ascii=False, indent=1), encoding='utf-8'); return f


# ── 渲染 ──

def node():
    return os.environ.get('NODE') or shutil.which('node') or sys.exit('找不到 node，可用环境变量 NODE 指定')


def still(spec, work, samples, times):
    write_film(spec, work); run([node(), HERE / 'render.mjs', 'shot', work, samples, *times])


def digest(*x):
    return hashlib.sha1(json.dumps(x, ensure_ascii=False, sort_keys=True, default=str).encode()).hexdigest()[:14]


def chunks(spec, f, work, quality):
    """按段落切成小块，每块的名字就是它依赖内容的指纹：改了哪段的文案或素材，只有那几块要重渲。"""
    t = f['timeline']; fr = lambda k: round(beat(spec, k) * FPS); ident = {k: (work / 'clips' / f'{k}.key').read_text() for k in f['clips']}
    pages, feats = [ident[p['clip']] for p in f['pages']], [ident[p['clip']] for p in f['features']]; vid = ident['vid']
    common = [hashlib.sha1(b''.join((HERE / x).read_bytes() for x in ('film.js', 'index.html', 'render.mjs')) + (work / 'atlas.jpg').read_bytes() + (work / 'icon.png').read_bytes()).hexdigest(),
              quality, f['bgm'], t, f['end'], f['lookup']['word'], f['outro']['word']]
    secs = [(0, [f['titles'], f['wall'], pages, vid])] + [(fr(k), [f['wall'] if i == 0 else 0, f['pages'][i], pages, vid]) for i, k in enumerate(t['pages'])]
    secs += [(fr(t['lookup']), [f['lookup'], pages[-1], vid, feats])] + [(fr(k), [f['features'][i], feats, f['lookup'] if i == 0 else 0, vid if i == 0 else 0]) for i, k in enumerate(t['features'])]
    secs += [(fr(t['outro']), [f['outro'], feats])]; out = []; total = round(f['end'] * FPS)
    for i, (a, dep) in enumerate(secs):
        z = secs[i + 1][0] if i + 1 < len(secs) else total; n = max(1, round((z - a) / 120)); cut = [a + (z - a) * j // n // 2 * 2 for j in range(n)] + [z // 2 * 2 if z < total else z]
        cut[0] = a // 2 * 2; out += [(cut[j], cut[j + 1], digest(common, dep, cut[j], cut[j + 1])) for j in range(n)]
    return out


def render(spec, work, draft):
    f = write_film(spec, work); q = {'w': 960, 'step': 2, 'samples': 4} if draft else {'w': 1920, 'step': 1, 'samples': 32}; d = work / ('draft' if draft else 'final'); d.mkdir(exist_ok=True)
    all_ = chunks(spec, f, work, q); todo = [c for c in all_ if not (d / f'{c[2]}.mp4').exists()]; print(f'渲染：{len(all_)} 块里有 {len(todo)} 块要重渲', flush=True)
    n = min(3, len(todo)); lots = [[] for _ in range(n)]
    for c in sorted(todo, key=lambda c: c[0] - c[1]): min(lots, key=lambda l: sum(x[1] - x[0] for x in l)).append(c)

    def go(i):
        j = work / f'jobs-{i}.json'; j.write_text(json.dumps({'w': q['w'], 'step': q['step'], 'jobs': [{'out': str(d / f'{k}.mp4'), 'a': a, 'z': z} for a, z, k in sorted(lots[i])]}))
        run([node(), HERE / 'render.mjs', 'film', work, q['samples'], j])
    with ThreadPoolExecutor(3) as ex: list(ex.map(go, range(n)))
    (d / 'parts.txt').write_text(''.join(f"file '{c[2]}.mp4'\n" for c in all_)); keep = {c[2] for c in all_}
    run(['ffmpeg', '-v', 'error', '-y', '-f', 'concat', '-i', d / 'parts.txt', '-c', 'copy', d / 'video.mp4'])
    for p in d.glob('*.mp4'):            # 一天前的旧块清掉，今天的留着，改回去不用重渲
        if p.stem not in keep and p.stem != 'video' and time.time() - p.stat().st_mtime > 86400: p.unlink()
    return d / 'video.mp4'


def lint(spec, assets):
    """渲染前一次把问题列全，省得跑到一半才报。"""
    import sfx
    bad = []; need = ('bgm', 'posters', 'icon', 'titles', 'wall', 'pages', 'lookup', 'features', 'outro', 'sfx'); miss = [k for k in need if k not in spec]
    if miss: return ['分镜缺字段：' + '、'.join(miss)]
    if len(spec['titles']) != 4: return ['titles 要正好四个词，少了会空出一截隧道']
    tl = timeline(spec); caps = [p['caption'] for p in spec['pages'] + [spec['lookup']] + spec['features']]
    bad += [f'字幕「{c}」{len(c)} 字，要 5～14 字' for c in caps if not 5 <= len(c) <= 14] + [f'字幕「{c}」重复了' for c in {c for c in caps if caps.count(c) > 1}]
    bad += [f"{p['tag']} 只停 {p['beats']} 拍，媒体库每页至少 5 拍" for p in spec['pages'] if p['beats'] < 5]
    if off := round((tl['outro'] - 3.4) % 4, 2): bad.append(f"片尾没落在小节上：把 pages / features 的总拍数减 {off} 或加 {round(4 - off, 2)}")
    for k in (spec['bgm']['file'], spec['icon'], f"{spec['posters']}/posters.json"):
        if not (assets / k).exists(): bad.append(f'缺素材 {k}')
    for name, src, at, sec, _ in clip_list(spec):
        if not (assets / src).exists(): bad.append(f'缺录屏 {src}'); continue
        dur = float(subprocess.run(['ffprobe', '-v', 'error', '-select_streams', 'v', '-show_entries', 'stream=duration', '-of', 'csv=p=0', str(assets / src)], capture_output=True, text=True).stdout.strip().strip(',') or 0)
        if at + sec > dur + .35: bad.append(f'{src} 从 {at} 秒起要 {sec:.1f} 秒，录像只有 {dur:.1f} 秒')
    for c in spec['sfx']:
        if c['sound'] not in sfx.SOUNDS: bad.append(f"没有「{c['sound']}」这个音效")
        try: sfx.when(c['at'], tl, spec['bgm'])
        except (SystemExit, IndexError): bad.append(f"音效落点写错了：{c['at']}")
    return bad


def new(project):
    project.mkdir(parents=True, exist_ok=True); p = project / 'spec.json'
    if p.exists(): raise SystemExit(f'{p} 已经有了，不覆盖')
    (project / 'clips').mkdir(exist_ok=True); (project / 'posters').mkdir(exist_ok=True); shutil.copy(HERE / 'sample.json', p)
    print(f'分镜：{p}\n还要放进来：posters/（封面图 + posters.json，至少 160 张不重复）、clips/（录屏母版）、bgm.m4a、icon.png\n放好后跑 lint 查一遍')


def main():
    sys.stdout.reconfigure(encoding='utf-8'); ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('project', type=Path); ap.add_argument('do', choices=['new', 'lint', 'draft', 'final', 'still']); ap.add_argument('times', nargs='*')
    ap.add_argument('--samples', type=int, default=6, help='静帧的采样数'); ap.add_argument('--review', action='store_true', help='出片后送模型审片'); ap.add_argument('--note', default='', help='告诉审片模型这一版改了什么')
    o = ap.parse_args(); root = o.project.resolve(); work = root / 'work'
    if o.do == 'new': return new(root)
    spec = json.loads((root / 'spec.json').read_text(encoding='utf-8'))
    if bad := lint(spec, root): sys.exit('分镜或素材有问题：\n  ' + '\n  '.join(bad))
    if o.do == 'lint': return print(f"没问题，全片 {film_json(spec)['end']:.1f} 秒")
    prep(spec, root, work)
    if o.do == 'still': return still(spec, work, o.samples, o.times)
    import check, sfx
    draft = o.do == 'draft'; out = root / f"film{'-draft' * draft}.mp4"; f = film_json(spec); sfx.mix(spec, f, root, work, render(spec, work, draft), out)
    out.with_suffix('.manifest.json').write_text(json.dumps({'video': out.name, 'duration': f['end'], 'segments': []}), encoding='utf-8')
    code = check.report(f, spec, work, out, 30 if draft else 60)
    if o.review: code |= subprocess.run([sys.executable, HERE / 'review.py', out, work / 'film.json', work / 'sfx.json', root / 'review', '--run', '--note', o.note]).returncode
    if not draft and spec.get('publish'): code |= subprocess.run([sys.executable, HERE.parent / 'publish_kit.py', '--spec', root / 'spec.json', '--clips', root, '--video', out, '--out', root / 'kit']).returncode
    print(f'成片：{out}'); sys.exit(code)


if __name__ == '__main__':
    main()
