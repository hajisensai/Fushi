"""音效：气流、重击这类由 numpy 合成；翻书、点击、卡扣这类用项目目录里的实录素材（只用 CC0 的）。按分镜里的落点混进配乐。

分镜的 sfx 是一组 {"at": 落点, "sound": 名字, "gain": 相对落点处配乐的分贝, 可选 "len" / "pan" / "duck" / "pitch"（半音）}。
实录素材写 "sound": "file:相对项目目录的路径"，另可选 "to"（声像走到哪）、"wet"（混响，0 贴耳、.5 远处）。
混完会按手机外放（350 Hz 以下放不出来）再量一遍，哪一声听不见就报出来。
功能段写 "audio": {"gain", "duck"} 就把录像原声放出来，并让配乐让开 duck 分贝：歌词段放正在唱的那首，朗读段放朗读。
落点写「段名[.序号][±拍]」：titles.0、wall、drop、pages.1、lookup+3、features.2-0.5、outro+4.7。
"""
import json, re, subprocess
import numpy as np

SR = 48000
rng = np.random.default_rng(7)
T = lambda s: np.arange(int(s * SR)) / SR
db = lambda x: 10 ** (x / 20)


def fftconv(a, b):
    n = len(a) + len(b) - 1; m = 1 << (n - 1).bit_length()
    return np.fft.irfft(np.fft.rfft(a, m) * np.fft.rfft(b, m), m)[:n]


def band(x, lo, hi):
    f = np.fft.rfftfreq(len(x), 1 / SR); g = 1 / (1 + (lo / np.maximum(f, 1)) ** 4) / (1 + (f / hi) ** 4)
    return np.fft.irfft(np.fft.rfft(x) * g, len(x))


def room(x, sec=.9, wet=.25, hi=7000):
    """两路不相关的指数衰减噪声当混响，单声道进、双声道出。"""
    out = []
    for _ in range(2):
        ir = band(rng.standard_normal(int(sec * SR)) * np.exp(-T(sec) * 6.9 / sec), 250, hi); ir /= np.sqrt((ir ** 2).sum())
        w = fftconv(x, ir); d = np.zeros(len(w)); d[:len(x)] = x; out.append(d + w * wet)
    return np.stack(out)


def panned(x, a=0., b=None):
    p = np.linspace(a, a if b is None else b, x.shape[-1]); p = (p + 1) * np.pi / 4
    x = np.stack([x, x]) if x.ndim == 1 else x
    return x * np.stack([np.cos(p), np.sin(p)]) * np.sqrt(2)


def sweep(sec, f0, f1, f2, peak=.5, width=.55, sharp=2.):
    """气流声：噪声过一个会移动的带通，中心频率 f0 → f1（峰值处）→ f2。"""
    n = int(sec * SR); N, hop = 2048, 512; x = rng.standard_normal(n + 2 * N); w = np.hanning(N + 1)[:-1]; y = np.zeros(n + 2 * N)
    f = np.maximum(np.fft.rfftfreq(N, 1 / SR), 20)
    for i in range(0, n + N, hop):
        u = min(1, max(0, (i - N / 2) / n)); k = u / peak if u < peak else (u - peak) / (1 - peak)
        c = np.exp(np.interp(k, [0, 1], np.log([f0, f1] if u < peak else [f1, f2])))
        y[i:i + N] += np.fft.irfft(np.fft.rfft(x[i:i + N] * w) * np.exp(-(np.log(f / c) / width) ** 2 / 2) * np.sqrt(300 / c)) * w
    y = y[N:N + n]; u = np.linspace(0, 1, n)
    return y * np.where(u < peak, (u / peak) ** sharp, (1 - (u - peak) / (1 - peak)) ** (sharp * .8))


# ── 每个函数返回 (双声道波形, 落点在波形里的秒数) ──

def whoosh(sec=.6, pan=0.):
    """大字从镜头两侧掠过。"""
    return panned(sweep(sec, 260, 1500, 500, .45), -pan, pan), sec * .45


def slide(sec=.75, pan=-.7):
    """一整块屏滑走：低一些、软一些，跟着屏幕从中间移到一边。"""
    x = sweep(sec, 180, 900, 320, .42, .6, 1.6) + .35 * sweep(sec, 1800, 4200, 2200, .42, .4, 2.4)
    return panned(x, -pan * .2, pan), sec * .42


def pop(sec=.3, pan=0., pitch=0.):
    """大字弹到位：一记短而厚的闷弹，像指节敲在木箱上，不带气泡声。"""
    t = T(sec); f = 2 ** (pitch / 12); ph = 2 * np.pi * f * np.cumsum(92 + 120 * np.exp(-t * 70)) / SR
    x = np.sin(ph) * np.exp(-t * 20) + .22 * np.sin(ph * 2.76) * np.exp(-t * 48) + .3 * band(rng.standard_normal(len(t)), 350, 1900) * np.exp(-t * 95)
    return panned(room(x, .35, .14, 3500), pan), .006


def popper(sec=1.5, pan=0.):
    """拉炮：一声短促的爆响，后面跟着纸片散开的沙沙声。"""
    t = T(sec); n = rng.standard_normal(len(t)); f = rng.standard_normal(len(t))
    x = np.sin(2 * np.pi * np.cumsum(120 + 260 * np.exp(-t * 60)) / SR) * np.exp(-t * 26) + 1.1 * band(n, 500, 5200) * np.exp(-t * 55)
    grit = np.interp(t, np.arange(0, sec + .02, .011), rng.random(int((sec + .02) / .011) + 2)[:len(np.arange(0, sec + .02, .011))] ** 5)   # 一片一片的，不是一整片嘶声
    x += .55 * band(f, 2600, 9000) * grit * np.minimum(1, t / .09) * np.exp(-np.maximum(0, t - .1) * 3.1)
    return room(x, .7, .2, 7000), .004


def impact(sec=1.6, pan=0.):
    """起势 / 落定：低频下坠 + 一层碎掉的空气。"""
    t = T(sec); ph = 2 * np.pi * np.cumsum(44 + 70 * np.exp(-t * 16)) / SR
    x = np.sin(ph) * np.exp(-t * 4.2) + .5 * np.sin(2 * ph) * np.exp(-t * 11) + .5 * np.sin(4 * ph) * np.exp(-t * 9) + .9 * band(rng.standard_normal(len(t)), 160, 700) * np.exp(-t * 12) + .5 * band(rng.standard_normal(len(t)), 120, 2600) * np.exp(-t * 20)
    return room(band(x, 48, 6000), 1.4, .3, 4500), .006      # 切掉超低频，不压配乐的底鼓


def riser(sec=1.4, pan=0.):
    """起势前的上扬，落点就是结束的那一刻。"""
    x = sweep(sec, 300, 5200, 6000, .97, .5, 2.4); t = T(sec); u = t / sec
    x = x / np.abs(x).max() + .25 * np.sin(2 * np.pi * np.cumsum(180 * 2 ** (u * 2)) / SR) * u ** 3
    return room(x, .35, .15), sec * .97


def flutter(sec=1.8, pan=0.):
    """一大片卡片翻动、拼拢：很多下纸片声，由疏到密再收住。"""
    n = int(sec * SR); out = np.zeros((2, n + SR // 4))
    for u in rng.beta(2.6, 1.7, int(110 * sec)):
        L = int(SR * rng.uniform(.012, .045)); f = rng.uniform(1100, 4200); g = band(rng.standard_normal(L), f * .6, f * 1.9) * np.hanning(L) ** .7
        g /= np.abs(g).max() + 1e-9; p = (rng.uniform(-.8, .8) + 1) * np.pi / 4; i = int(u * n); a = rng.uniform(.15, 1) ** 2
        out[0, i:i + L] += g * a * np.cos(p); out[1, i:i + L] += g * a * np.sin(p)
    return out, sec * .85


def reveal(sec=1.1, pan=0.):
    """外壳从左到右一路剥落、露出里面的字：带颗粒的扫掠，不是一记重锤。"""
    n = int(sec * SR); body = panned(sweep(sec, 420, 2600, 3800, .7, .6, 1.5), -.75, .75); body /= np.abs(body).max(); g = np.zeros((2, n + SR // 2))
    for u in np.sort(rng.uniform(0, 1, int(90 * sec))):
        L = int(SR * rng.uniform(.006, .022)); c = rng.uniform(2200, 7000); k = band(rng.standard_normal(L), c * .7, c * 1.5) * np.hanning(L); k /= np.abs(k).max() + 1e-9
        i = int(u * n); q = (np.clip(-.75 + 1.5 * u + rng.uniform(-.2, .2), -1, 1) + 1) * np.pi / 4; v = rng.uniform(.1, .6) * np.sin(np.pi * min(1, u + .1)) ; g[0, i:i + L] += k * v * np.cos(q); g[1, i:i + L] += k * v * np.sin(q)
    g[:, :n] += body * .8; return g, sec * .35


def click(sec=.09, pan=0.):
    """点一下。"""
    t = T(sec); x = np.sin(2 * np.pi * 1650 * t) * np.exp(-t * 190) + .5 * np.sin(2 * np.pi * 3100 * t) * np.exp(-t * 320) + .25 * band(rng.standard_normal(len(t)), 2500, 9000) * np.exp(-t * 500)
    return panned(room(x, .15, .08), pan), .001


def bell(f, sec, bright=1.):
    t = T(sec); return sum(a * np.sin(2 * np.pi * f * r * t + p) * np.exp(-t * d) for r, a, d, p in ((1, 1, 3.2, 0), (2.0, .45 * bright, 5, 1), (3.01, .25 * bright, 8, 2), (5.2, .1 * bright, 14, 3)))


def sparkle(sec=1.3, pan=0., root=880.):
    """一串细小的金粒落下来：五声音阶的小铃，越来越密。"""
    n = int(sec * SR); m = np.zeros(n + SR); scale = [0, 2, 4, 7, 9, 12, 14, 16, 19, 21, 24]
    for u in np.sort(rng.beta(2.2, 1.6, int(26 * sec))):
        b = bell(root * 2 ** (scale[rng.integers(3, 11)] / 12) * 2, .35, .6) * rng.uniform(.2, .8); i = int(u * n); m[i:i + len(b)] += b
    return room(m, 1.1, .5, 9000), sec * .85


def chime(sec=2., pan=0., root=440.):
    """答案落定：两三个和弦音一起亮起来。"""
    x = np.zeros(int(sec * SR))
    for k, (st, a) in enumerate(((0, 1), (7, .7), (12, .8), (16, .45))):
        b = bell(root * 2 ** (st / 12), sec, .7) * a; i = int(k * .022 * SR); x[i:] += b[:len(x) - i]
    return room(x, 1.6, .45, 8000), .02


def settle(sec=.5, pan=0.):
    """屏幕停稳：很轻的一下，像厚玻璃放到桌上。"""
    t = T(sec); x = np.sin(2 * np.pi * 96 * t) * np.exp(-t * 24) + .3 * np.sin(2 * np.pi * 410 * t) * np.exp(-t * 60) + .1 * band(rng.standard_normal(len(t)), 600, 3000) * np.exp(-t * 90)
    return panned(room(x, .5, .16), pan), .003


SOUNDS = {f.__name__: f for f in (whoosh, slide, pop, popper, impact, reveal, riser, flutter, click, sparkle, chime, settle)}


def sample(path, pan=0., to=None, pitch=0., wet=.12, sec=None):
    """实录素材：去掉前面的空白，按半音变速，落点是它真正响起来的那一刻。"""
    x = read(path, sec or 4).mean(0); e = np.abs(x); e /= e.max() + 1e-9; on = int(np.argmax(e > .1)); z = len(x) - int(np.argmax(e[::-1] > .004)); x = x[max(0, on - 240):z]; hit = min(on, 240) / SR
    if pitch: k = 2 ** (pitch / 12); x = np.interp(np.arange(0, len(x) - 1, k), np.arange(len(x)), x); hit /= k
    return panned(room(x, .5, wet), pan, to), hit


def heard(fx, music, at, hi=0):
    """这一声比同一刻的配乐高多少分贝；hi 以下按手机喇叭衰减。"""
    a, b = max(0, int((at - .04) * SR)), int((at + .3) * SR); f = np.fft.rfftfreq(b - a, 1 / SR); g = np.minimum(1, (np.maximum(f, 1) / hi) ** 3) if hi else 1
    p = lambda x: (np.abs(np.fft.rfft(x[:, a:b].mean(0), b - a) * g) ** 2).sum() + 1e-12
    return float(10 * np.log10(p(fx) / p(music)))


def when(at, tl, bgm):
    m = re.fullmatch(r'([a-z]+)(?:\.(\d+))?([+-][\d.]+)?', at)
    if not m or m[1] not in tl: raise SystemExit(f'音效落点写错了：{at}')
    v = tl[m[1]]; v = v[int(m[2] or 0)] if isinstance(v, list) else v
    return bgm['first'] + bgm['beat'] * (v + float(m[3] or 0))


def offset(clip, at, song, start, sec=4., reach=1.5):
    """录像里放的就是配乐时，录像 at 秒处的声音该对配乐 start 秒。返回（录像起点要往后挪多少秒，相似度）。"""
    a = read(clip, at + sec + 2 * reach + 1).mean(0)[::6]; b = read(song, start + sec + reach + 1).mean(0)[::6]; r = SR / 6
    lead = max(0., at - reach); near = a[int(lead * r):int((at + sec + reach) * r)]; k = int((start + .6) * r); want = b[k:k + int((sec - .6) * r)]      # 头 0.6 秒常是刚起播，不算
    n = 1 << (len(near) + len(want)).bit_length(); c = np.fft.irfft(np.fft.rfft(near, n) * np.conj(np.fft.rfft(want, n)), n)[:len(near) - len(want)]
    e = np.cumsum(np.r_[0., near.astype(np.float64) ** 2]); c = c / (np.sqrt((e[len(want):] - e[:-len(want)])[:len(c)] * (want ** 2).sum()) + 1e-9); i = int(np.argmax(c))
    return lead + i / r - at - .6, float(c[i])


def key_root(x):
    """从配乐里估一个最常出现的音，让铃声不跟配乐打架。"""
    m = x.mean(0); N = 16384; p = np.zeros(12); f = np.fft.rfftfreq(N, 1 / SR); ok = (f > 110) & (f < 1800); pc = np.round(12 * np.log2(f[ok] / 440)).astype(int) % 12
    for i in range(0, len(m) - N, N): np.add.at(p, pc, np.abs(np.fft.rfft(m[i:i + N] * np.hanning(N)))[ok])
    maj = np.array([6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88])
    k = int(np.argmax([np.corrcoef(np.roll(maj, i), p)[0, 1] for i in range(12)])); return 440 * 2 ** ((k if k < 6 else k - 12) / 12), 'A A# B C C# D D# E F F# G G#'.split()[k]


def read(path, sec):
    r = subprocess.run(['ffmpeg', '-v', 'error', '-i', str(path), '-t', str(sec), '-ac', '2', '-ar', str(SR), '-f', 'f32le', '-'], capture_output=True, check=True)
    x = np.frombuffer(r.stdout, np.float32).reshape(-1, 2).T.astype(float); n = int(sec * SR); return np.pad(x[:, :n], ((0, 0), (0, max(0, n - x.shape[1]))))


def peak_rms(x, win=.05):
    e = np.convolve((x ** 2).mean(0), np.ones(int(win * SR)) / int(win * SR), 'same'); return np.sqrt(e.max() + 1e-12)


def ramp(t, start, sec):
    """0→1 的平滑过渡，从 start 起用 sec 秒。"""
    k = np.clip((t - start) / sec, 0, 1); return k * k * (3 - 2 * k)


def from_device(music, spans, tl, bgm):
    """这几段配乐听起来像从那台设备里放出来的（窄、薄、居中），到点一下子铺满全场。"""
    t = np.arange(music.shape[1]) / SR; out = music.copy()
    for a, z in spans:
        a, z = when(a, tl, bgm), when(z, tl, bgm); i, j = max(0, int((a - .5) * SR)), int((z + .1) * SR); x = music[:, i:j]; y = band(x.mean(0), 380, 4200)
        y *= np.sqrt((x ** 2).mean()) / (np.sqrt((y ** 2).mean()) + 1e-9) * db(-5); w = ramp(t[i:j], a, .3) * ramp(-t[i:j], -z, .02); out[:, i:j] = x * (1 - w) + y * w
    return out


def no_vocal(music, spans, tl, bgm):
    """这几段要听录像里的人说话：去掉配乐居中的人声频段，只留低频、高频和两侧的伴奏。"""
    t = np.arange(music.shape[1]) / SR; out = music.copy()
    for a, z in spans:
        a, z = when(a, tl, bgm), when(z, tl, bgm); i, j = max(0, int((a - .5) * SR)), int((z + .5) * SR); x = music[:, i:j]
        w = ramp(t[i:j], a - .2, .4) * ramp(-t[i:j], -z - .2, .4); out[:, i:j] = x - w * band(x.mean(0), 220, 7500)
    return out


def even(x, win=.35, most=7.):
    """把说话的几句拉到差不多响：轻的那句提一点、喊的那句压一点，最多动 most 分贝；停顿处不提底噪。"""
    B = SR // 100; n = x.shape[1] // B; w = np.hanning(int(win * 100)); w /= w.sum()      # 按 10 毫秒一格算，整片也只有一万格
    if n <= len(w): return x
    e = np.sqrt(np.convolve((x[:, :n * B] ** 2).mean(0).reshape(n, B).mean(1), w, 'same') + 1e-12); ok = e > e.max() * .06
    g = np.where(ok, np.clip(.7 * 20 * np.log10(np.median(e[ok]) / e), -most, most), 0)
    return x * db(np.interp(np.arange(x.shape[1]), (np.arange(n) + .5) * B, np.convolve(g, w, 'same')))


def mix(spec, film, assets, work, video, out):
    end = film['end']; music = read(assets / spec['bgm']['file'], end); n = music.shape[1]; root, name = key_root(music)
    music = from_device(music, spec['bgm'].get('device', []), film['timeline'], spec['bgm'])
    music = no_vocal(music, spec['bgm'].get('novocal', []), film['timeline'], spec['bgm'])
    fx = np.zeros_like(music); duck = np.zeros(n); keep = np.ones(n); log = []; t = np.arange(n) / SR
    for c in spec.get('sfx', []):
        at = when(c['at'], film['timeline'], spec['bgm']); kw = {k: c[k] for k in ('pan', 'pitch') if k in c}
        if 'len' in c: kw['sec'] = c['len']
        if c['sound'] in ('sparkle', 'chime'): kw['root'] = root * (2 if c['sound'] == 'sparkle' else 1)
        if c['sound'].startswith('file:'): x, hit = sample(assets / c['sound'][5:], **kw, **{k: c[k] for k in ('to', 'wet') if k in c})
        else: x, hit = SOUNDS[c['sound']](**kw)
        i = int((at - hit) * SR); a, b = max(0, i), min(n, i + x.shape[1])
        near = music[:, max(0, int((at - .5) * SR)):int((at + .5) * SR)]; ref = max(np.sqrt((near ** 2).mean()), .02)
        x = x / peak_rms(x) * ref * db(c['gain']); fx[:, a:b] += x[:, a - i:b - i]
        if c.get('duck'): duck = np.maximum(duck, c['duck'] * np.where(t < at, np.exp(-((at - t) / .05) ** 2), np.exp(-(t - at) / .28)))
        log.append({'time': round(at, 3), **c})
    beat = lambda k: spec['bgm']['first'] + spec['bgm']['beat'] * k; tl = film['timeline']; ends = tl['features'][1:] + [tl.get('recap', tl['outro'])]; li = film.get('lookup', {}).get('index', tl['features'].index(tl['lookup']))
    talk = [(p, beat(tl['features'][i] + p['audio'].get('in', .4)), beat(min(ends[i], tl['features'][i] + p['audio'].get('out', 1e9))) + .02, beat(tl['features'][i] - (0 if i == li else 1.6))) for i, p in enumerate(spec['features']) if 'audio' in p]   # 默认等这块屏停稳再出声
    for p, a, z, zero in talk:
        src = read(assets / p['src'], p['from'] + z - zero + 1)
        off = p['from'] - zero; tail = p['audio'].get('fade', 0); g = ramp(t, a - .08, .22) * (ramp(-t, -z - .02, tail) if tail else ramp(-t, -z - .3, .3)); rel = p['audio'].get('release', .36); d = ramp(t, a - .5, .5) * (ramp(-t, -z - .04, .16) if tail else ramp(-t, -z - rel * .5, rel)); j = np.clip(((t + off) * SR).astype(int), 0, src.shape[1] - 1)
        x = even(src[:, j] * g); near = music[:, int(a * SR):int(z * SR)]; ref = np.sqrt((near ** 2).mean()); loud = np.sqrt((x ** 2).mean(0)); loud = np.sqrt((loud[loud > loud.max() * .1] ** 2).mean())
        fx += x / loud * ref * db(p['audio']['gain']); keep = np.minimum(keep, 1 - d * (1 - db(-p['audio']['duck']))); log.append({'time': round(a, 3), 'sound': f"录像原声：{p['tag']}（到 {z:.1f}s）", 'gain': p['audio']['gain']})
    bed = music * db(-duck) * keep; quiet = []
    for c in log:
        if 'at' not in c or c['sound'] == 'riser': continue
        c['headphone'], c['phone'] = round(heard(fx, bed, c['time']), 1), round(heard(fx, bed, c['time'], 350), 1)
        if c['phone'] < -10: quiet.append(f"{c['time']:.1f}s {c['sound'].split('/')[-1]}（{c['phone']:.0f} dB）")
    if quiet: print('手机外放听不清的音效：' + '、'.join(quiet))
    log.sort(key=lambda c: c['time']); m = bed + fx; fade = np.clip((end - t) / 1.2, 0, 1); m *= fade
    (work / 'sfx.json').write_text(json.dumps(log, ensure_ascii=False, indent=1), encoding='utf-8')
    raw = m.T.astype(np.float32).tobytes(); (fx.T * fade[:, None]).astype(np.float32).tofile(work / 'fx.f32')
    subprocess.run(['ffmpeg', '-v', 'error', '-y', '-f', 'f32le', '-ar', str(SR), '-ac', '2', '-i', '-', '-i', str(video), '-map', '1:v', '-map', '0:a', '-c:v', 'copy', '-af', 'loudnorm=I=-14.5:TP=-1.5:LRA=11', '-ar', str(SR), '-c:a', 'aac', '-b:a', '256k', '-t', str(end), '-movflags', '+faststart', str(out)], input=raw, check=True)
    print(f'混音：{len(log)} 个音效，配乐主音 {name} → {out}')
