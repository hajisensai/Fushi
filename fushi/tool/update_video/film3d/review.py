"""多模态审片：把成片压小、切出胶片条，交给能看视频听声音的模型，拿回带时间码的意见。

  python review.py <成片.mp4> <film.json> <sfx.json> <输出目录> [--run] [--note 这一版改了什么] [--model gemini-4-neon-high]
                   [--view stranger|phone]   路人视角 / 手机小屏（默认 director，拿着分段说明细审）
                   [--by codex]   换 GPT 审（默认 gpt-6.3-astra）

不带 --run 只备好材料。只给它看输出目录里的审片版，不给仓库和书库。
agy 读视频有体积上限（11.8 MB 会被悄悄降级成一行文字描述，模型就开始瞎猜），所以审片版压到 5 MB 以内，
并要求它先答几个提示词里没给答案的问题（飞出来的词是什么、怎么读），答错就整份作废、退出 1。
codex 不收视频文件，但能听声音：给它整条原声和每秒 4 张带时间码的画面（sheets/，走 codex_media.py），同样要答对金字和听到声音才算数。文案只由 agy 审，codex 那份不含文案。两份各用各的输出目录。
stranger 只给成片、不给任何说明，问它这是什么、哪一秒想划走、想不想下载；phone 把画面缩到手机竖屏里横条那么大、
声音切掉低频再审，专看认不认得出。这两种由 agy 看完整视频，各用各的输出目录。
输出目录里有上一轮的 review.json 时，会把上次的「必须改 / 建议改」带上，请它逐条看改好没有。
"""
import argparse, json, subprocess, sys
from pathlib import Path

import check, codex_media

S = {'type': 'string'}; N = {'type': 'number'}; B = {'type': 'boolean'}
OBJ = lambda **p: {'type': 'object', 'required': list(p), 'properties': p, 'additionalProperties': False}
ARR = lambda **p: {'type': 'array', 'items': OBJ(**p)}
SCHEMA = OBJ(
    evidence=OBJ(saw_video=B, heard_audio=B, words_in_order=S, gold_word=S, gold_word_reading=S, gold_word_time=N, music=S, effects_heard=S),
    fixed=ARR(what=S, status={'type': 'string', 'enum': ['改好了', '没改好', '看不出来']}, note=S),
    issues=ARR(start=N, end=N, severity={'type': 'string', 'enum': ['必须改', '建议改', '小毛病']}, what=S, fix=S),
    sfx=ARR(time=N, verdict={'type': 'string', 'enum': ['保留', '调小', '调大', '删掉', '换声音', '新增']}, sound=S, why=S),
    copy=ARR(current=S, problem=S, options={'type': 'array', 'items': S}),
    summary=S)

PROMPT = """你是动态设计和声音设计的审片人。{watch}这是 Fushi 的宣传短片，{end:.1f} 秒。Fushi 把番剧、漫画、小说、有声书、音乐放在一个应用里看。strips/ 里是关键转场的逐帧胶片条，文件名是起止秒数，用来核对画面连不连贯。只读这个目录，不要写文件、不要联网。

背景：发在 B 站，目标是吸引没听过 Fushi 的二次元用户，不主打学日语，文案别往「学日语」上靠。录屏必须是真实操作，不做推镜缩放。配乐每分钟 {bpm:.0f} 拍，{drop:.2f} 秒起势。

各段：
{parts}

现在的音效：
{cues}
{note}
依次回答：
1. evidence：先证明你真的看到、听到了。没有看到画面或没有听到声音就如实填 false，不要猜。
   gold_word 是查词那段飞出来的金色大字，gold_word_reading 是它上方的假名。
2. fixed：上一轮的意见逐条看改好没有；没有上一轮就留空。
3. issues：逐段找真正影响观感的问题。重点看：开头大字出现和交接是否干净；媒体库三页之间是否连贯、每页停得够不够久；有没有闪、跳、停顿；文字是否看得清、停留够不够读完。没问题就不要凑数。
4. sfx：逐个判断现有音效该不该留、是否对上动作、会不会吵或廉价；确实缺的才新增。原则是宁少勿多，只给有重量的动作配。
{copy}summary：先说开头三秒抓不抓人、哪一段最可能让人划走、整体质感和音画配合怎么样，再列最该先改的三件事。

全部用中文，按给定的 JSON 结构输出。"""


COPY = '5. copy：文案哪里别扭、空泛或说不清，每条给 2～3 个替换。要求：口语、短、说用户得到什么；字幕条 6～12 个字；不夸大，不用感叹号，不写「赋能」「一站式」「神器」这类套话。没问题的不用列。' + '\n'


VIEWS = {
 'stranger': (OBJ(product=S, audience=S, features=ARR(time=N, understood=S, sure=B), hook=S, leave=ARR(time=N, why=S), confusing=ARR(time=N, what=S), remembered=S,
                  download=OBJ(answer={'type': 'string', 'enum': ['想', '不想', '再看看']}, why=S), missing=S, heard_audio=B),
  '''你在 B 站首页随手点开了 {video}（带声音），之前没听过它讲的东西，也没有任何说明。完整看完、听完，只凭看到和听到的回答，不要猜制作者的意图，不要客气，不要给修改方案。只读这一个视频，不要看目录里别的文件，不要联网。
product：这是什么软件，一句话。audience：像是给谁用的。features：按出现顺序写你看懂了它能做什么，没把握的 sure 填 false。hook：前三秒看到什么，会不会继续看。leave：哪一秒想划走，为什么；没有就留空。confusing：哪里看不懂在演示什么。remembered：看完只记得的一件事。download：想不想下载，为什么。missing：下载之前最想知道、但片里没说清的。heard_audio：真的听到声音才填 true。
全部用中文，按给定的 JSON 结构输出。'''),
 'phone': (OBJ(texts=ARR(time=N, read_as=S, legible={'type': 'string', 'enum': ['清楚', '费力', '认不出']}), actions=ARR(time=N, what=S, visible={'type': 'string', 'enum': ['清楚', '费力', '看不见']}), sound=ARR(time=N, what=S), worst=S, heard_audio=B),
  '''{video} 模拟手机竖着拿、不全屏、用外放看视频：画面就这么小，声音没有低频。看完整片并听声音，不要放大、不要抽帧截图，不要看目录里别的文件，不要联网。
texts：片中每条说明文字和大字，照你认出来的写，认不出就写认不出。actions：画面里每次点击、拖动、弹出、亮起，这个大小看不看得见。sound：外放时听不清、被盖住、刺耳的地方。worst：最该放大或加强的三处。heard_audio：真的听到声音才填 true。
全部用中文，按给定的 JSON 结构输出。''')}


def view(o):
    schema, prompt = VIEWS[o.view]; o.out.mkdir(parents=True, exist_ok=True); v = o.out / 'video.mp4'; phone = o.view == 'phone'
    subprocess.run(['ffmpeg', '-v', 'error', '-y', '-i', o.video, '-map_metadata', '-1', '-vf', f"scale={400 if phone else 960}:-2:flags=lanczos,fps=30", '-c:v', 'libx264', '-preset', 'medium', '-b:v', '220k', '-maxrate', '440k', '-bufsize', '440k',
                    *(['-af', 'highpass=f=350,highpass=f=350,lowpass=f=9000', '-ac', '1'] if phone else []), '-c:a', 'aac', '-b:a', '96k', '-movflags', '+faststart', v], check=True)
    (o.out / 'schema.json').write_text(json.dumps(schema), encoding='utf-8'); print(f'{o.view}：{v.stat().st_size / 1e6:.1f} MB → {o.out}')
    if not o.run: return
    got = json.loads(agy(prompt.format(video=v.name), o.model or 'gemini-4-neon-high', o.out)); got = got.get('structured_output') or json.loads(got['response'])
    (o.out / 'view.json').write_text(json.dumps(got, ensure_ascii=False, indent=1), encoding='utf-8'); print(f"意见 → {o.out / 'view.json'}")
    if not got['heard_audio']: sys.exit('它没听到声音，这份作废')


def agy(prompt, model, cwd):
    r = subprocess.run(['agy', '-p', prompt, '--model', model, '--sandbox', '--new-project', '--output-format', 'json', '--json-schema', 'schema.json'], cwd=cwd, capture_output=True, stdin=subprocess.DEVNULL, text=True, encoding='utf-8', timeout=900)
    if r.returncode: sys.exit(f'agy 退出 {r.returncode}：{r.stderr[-400:]}')
    return r.stdout


def unwrap(p):
    d = json.loads(p.read_text(encoding='utf-8'))
    if 'evidence' in d: return d
    return d.get('structured_output') or json.loads(d['response'])


def markdown(r):
    order = {'必须改': 0, '建议改': 1, '小毛病': 2}; e = r['evidence']
    out = ['# 审片意见', '', r['summary'], '', f"看到：{e['words_in_order']}", '', f"听到：{e['music']}；音效：{e['effects_heard']}", '']
    if r['fixed']: out += ['## 上一轮的意见', ''] + [f"- **{x['status']}** {x['what']}：{x['note']}" for x in r['fixed']] + ['']
    out += ['## 画面', ''] + [f"- **{x['severity']}** {x['start']:.1f}–{x['end']:.1f}s {x['what']}\n  → {x['fix']}" for x in sorted(r['issues'], key=lambda x: (order[x['severity']], x['start']))]
    out += ['', '## 音效', ''] + [f"- {x['time']:.2f}s {x['sound']}：**{x['verdict']}**，{x['why']}" for x in sorted(r['sfx'], key=lambda x: x['time'])]
    if r.get('copy'): out += ['', '## 文案', ''] + [f"- 「{x['current']}」{x['problem']} → {' / '.join(x['options'])}" for x in r['copy']]
    return '\n'.join(out) + '\n'


def stills(video, out, end, fps=4, grid=20):
    """给不收视频的模型：每秒 fps 张带时间码的画面，grid 张拼一张。返回相对路径。"""
    d = out / 'sheets'; d.mkdir(exist_ok=True); [p.unlink() for p in d.iterdir()]
    label = "drawtext=fontfile='C\\:/Windows/Fonts/arial.ttf':text='%{pts\\:flt}':fontsize=20:fontcolor=white:box=1:boxcolor=black:x=4:y=4"
    subprocess.run(['ffmpeg', '-v', 'error', '-y', '-i', video, '-vf', f'fps={fps},scale=480:-2,{label},tile=4x{grid // 4}', '-fps_mode', 'passthrough', '-q:v', '4', d / '%03d.jpg'], check=True)
    return [f'sheets/{p.name}' for p in sorted(d.iterdir())]


def main():
    a = argparse.ArgumentParser(); [a.add_argument(k, type=Path) for k in ('video', 'film', 'cues', 'out')]
    a.add_argument('--run', action='store_true'); a.add_argument('--note', default='', help='补充说明，比如这一版改了什么、上一轮的意见'); a.add_argument('--view', choices=('director', *VIEWS), default='director'); a.add_argument('--by', choices=('agy', 'codex'), default='agy'); a.add_argument('--model'); o = a.parse_args(); gpt = o.by == 'codex'; model = o.model or ('gpt-6.3-astra' if gpt else 'gemini-4-neon-high')
    if o.view != 'director': return view(o)
    f = json.loads(o.film.read_text(encoding='utf-8')); cues = json.loads(o.cues.read_text(encoding='utf-8')); t = f['timeline']; at = lambda k: f['bgm']['first'] + f['bgm']['beat'] * k
    old = o.out / 'review.json'; note = o.note
    if old.exists():
        try: note += '\n上一轮的意见：\n' + '\n'.join(f"- {x['start']:.1f}s {x['what']}" for x in unwrap(old)['issues'] if x['severity'] != '小毛病')
        except (ValueError, KeyError): pass
    (o.out / 'strips').mkdir(parents=True, exist_ok=True); [p.unlink() for p in (o.out / 'strips').iterdir()]
    small = o.out / 'review.mp4'; kbps = int(4.4 * 8000 / f['end']) - 96
    subprocess.run(['ffmpeg', '-v', 'error', '-y', '-i', o.video, '-vf', 'scale=960:-2:flags=lanczos,fps=30', '-c:v', 'libx264', '-preset', 'slow', '-b:v', f'{kbps}k', '-maxrate', f'{kbps * 2}k', '-bufsize', f'{kbps * 2}k', '-c:a', 'aac', '-b:a', '96k', '-movflags', '+faststart', small], check=True)
    for k in [*t['titles'], t['wall'], t['drop'], *t['pages'][1:], *t['features'], t['lookup'] + f['lookup']['clickBeat'] + 2, *([t['recap']] if 'recap' in t else []), t['outro'], t['outro'] + 4.5]:
        s = max(0, at(k) - .35); check.strip(o.video, o.out / 'strips' / f'{s:05.2f}-{s + 1:05.2f}.jpg', s, s + 1)
    pics = stills(o.video, o.out, f['end']) if gpt else []
    watch = f'附上的声音是整片原声（{f["end"]:.1f} 秒，从头到尾没剪过）；附上的图是同一条片每秒 4 张的连续画面，每格左上角是秒数，按从左到右、从上到下看。最后几张是 strips/ 里的转场胶片条。把声音和同一秒的画面对起来看，当成在看视频；不要用工具，材料都已附上。' if gpt else f'看并听这个目录里的 {small.name}，带声音。'
    text = lambda p: f"[{p['tag']}] " + ' / '.join(c['text'] for c in p['captions'])
    rows = [(k, f'标题「{w}」') for k, w in zip(t['titles'], f['titles'])] + [(t['wall'], f"封面墙：大字「{f['wall']['word']}」，小字「{f['wall']['line']}」"), (t['drop'], '起势，封面墙炸开')]
    rows += [(k, f"媒体库：[{p['tag']}] {p['caption']}") for k, p in zip(t['pages'], f['pages'])]
    rows += [(k, f"功能：{text(p)}" + ('，点字幕后飞出一个立体的词' if i == f['lookup']['index'] else '')) for i, (k, p) in enumerate(zip(t['features'], f['features']))] + ([(t['recap'], f"放过的屏幕一起亮：{text(f['recap'])}")] if 'recap' in f else []) + [(t['outro'], f"片尾：「{f['outro']['word']}」「{f['outro']['line']}」")]
    beats = lambda sec: (sec - f['bgm']['first']) / f['bgm']['beat']; pt = f.get('party', {})
    rows += [(beats(a), '副歌：灯光推亮、纸片变密、喷一轮拉炮（舞台不换）' + (f"，{z:.1f}s 慢慢收回来" if z else '，一直到片尾')) for a, z in pt.get('on', [])] + [(beats(k), f"跟着歌词蹦出一个「{pt['word']}」") for k in pt.get('pops', [])]; rows.sort(key=lambda r: r[0])
    schema = json.loads(json.dumps(SCHEMA))
    if gpt: schema['properties'].pop('copy'); schema['required'].remove('copy')
    (o.out / 'schema.json').write_text(json.dumps(schema), encoding='utf-8')
    (o.out / 'prompt.txt').write_text(PROMPT.format(watch=watch, copy='文案另有人审，不要评价文案。\n' if gpt else COPY, end=f['end'], bpm=60 / f['bgm']['beat'], drop=at(t['drop']), parts='\n'.join(f'- {at(k):.1f}s {v}' for k, v in rows), cues='\n'.join(f"- {c['time']:.2f}s {c['sound']} {c['gain']}dB" for c in cues) or '- 没有', note=f'\n{note.strip()}\n' if note.strip() else ''), encoding='utf-8')
    print(f'审片版 {small.stat().st_size / 1e6:.1f} MB，胶片条 {len(list((o.out / "strips").iterdir()))} 张 → {o.out}')
    if o.run:
        prompt = (o.out / 'prompt.txt').read_text(encoding='utf-8')
        if gpt:
            sound = o.out / 'sound.mp3'; subprocess.run(['ffmpeg', '-v', 'error', '-y', '-i', o.video, '-vn', '-b:a', '128k', sound], check=True)
            try: reply = codex_media.ask(prompt, o.out, pics + [f'strips/{p.name}' for p in sorted((o.out / 'strips').iterdir())], [sound.name], model=model, schema=schema)
            except RuntimeError as x: sys.exit(str(x))
        else:
            reply = agy(prompt, model, o.out)
        old.write_text(reply, encoding='utf-8'); got = unwrap(old); e = got['evidence']; norm = lambda x: ''.join(c for c in x if c.isalnum())
        (o.out / 'review.md').write_text(markdown(got), encoding='utf-8'); print(f'意见 → {o.out / "review.md"}')
        want = {'金字': (f['lookup']['word'], e['gold_word']), '假名': (f['lookup']['reading'], e['gold_word_reading'])}
        wrong = [f'{k}答成「{v}」' for k, (w, v) in want.items() if norm(w) not in norm(v)] + ['没听到声音'] * (not e['heard_audio']) + ['没看到画面'] * (not e['saw_video'])
        if wrong: sys.exit('它没真看，这份作废：' + '、'.join(wrong))


if __name__ == '__main__':
    main()
