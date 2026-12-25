"""多模态审片：把成片压小、切出胶片条，交给能看视频听声音的模型，拿回带时间码的意见。

  python review.py <成片.mp4> <film.json> <sfx.json> <输出目录> [--run] [--note 这一版改了什么] [--model gemini-4-neon-high]

不带 --run 只备好材料。只给它看输出目录里的审片版，不给仓库和书库。
agy 读视频有体积上限（11.8 MB 会被悄悄降级成一行文字描述，模型就开始瞎猜），所以审片版压到 5 MB 以内，
并要求它先答几个提示词里没给答案的问题（飞出来的词是什么、怎么读），答错就整份作废、退出 1。
输出目录里有上一轮的 review.json 时，会把上次的「必须改 / 建议改」带上，请它逐条看改好没有。
"""
import argparse, json, subprocess, sys
from pathlib import Path

import check

S = {'type': 'string'}; N = {'type': 'number'}; B = {'type': 'boolean'}
OBJ = lambda **p: {'type': 'object', 'required': list(p), 'properties': p}
ARR = lambda **p: {'type': 'array', 'items': OBJ(**p)}
SCHEMA = OBJ(
    evidence=OBJ(saw_video=B, heard_audio=B, words_in_order=S, gold_word=S, gold_word_reading=S, gold_word_time=N, music=S, effects_heard=S),
    fixed=ARR(what=S, status={'type': 'string', 'enum': ['改好了', '没改好', '看不出来']}, note=S),
    issues=ARR(start=N, end=N, severity={'type': 'string', 'enum': ['必须改', '建议改', '小毛病']}, what=S, fix=S),
    sfx=ARR(time=N, verdict={'type': 'string', 'enum': ['保留', '调小', '调大', '删掉', '换声音', '新增']}, sound=S, why=S),
    copy=ARR(current=S, problem=S, options={'type': 'array', 'items': S}),
    summary=S)

PROMPT = """你是动态设计和声音设计的审片人。看并听这个目录里的 {video}（{end:.1f} 秒，带声音），这是日语学习应用 Fushi 的宣传短片。strips/ 里是关键转场的逐帧胶片条，文件名是起止秒数，用来核对画面连不连贯。只读这个目录，不要写文件、不要联网。

背景：受众是边看番剧、漫画、小说边学日语的中文用户。录屏必须是真实操作，不做推镜缩放。配乐每分钟 {bpm:.0f} 拍，{drop:.2f} 秒起势。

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
5. copy：文案哪里别扭、空泛或说不清，每条给 2～3 个替换。要求：口语、短、说用户得到什么；字幕条 6～12 个字；不夸大，不用感叹号，不写「赋能」「一站式」「神器」这类套话。没问题的不用列。
6. summary：最该先改的三件事。

全部用中文，按给定的 JSON 结构输出。"""


def unwrap(p):
    d = json.loads(p.read_text(encoding='utf-8')); return d.get('structured_output') or json.loads(d['response'])


def markdown(r):
    order = {'必须改': 0, '建议改': 1, '小毛病': 2}; e = r['evidence']
    out = ['# 审片意见', '', r['summary'], '', f"看到：{e['words_in_order']}", '', f"听到：{e['music']}；音效：{e['effects_heard']}", '']
    if r['fixed']: out += ['## 上一轮的意见', ''] + [f"- **{x['status']}** {x['what']}：{x['note']}" for x in r['fixed']] + ['']
    out += ['## 画面', ''] + [f"- **{x['severity']}** {x['start']:.1f}–{x['end']:.1f}s {x['what']}\n  → {x['fix']}" for x in sorted(r['issues'], key=lambda x: (order[x['severity']], x['start']))]
    out += ['', '## 音效', ''] + [f"- {x['time']:.2f}s {x['sound']}：**{x['verdict']}**，{x['why']}" for x in sorted(r['sfx'], key=lambda x: x['time'])]
    return '\n'.join(out + ['', '## 文案', ''] + [f"- 「{x['current']}」{x['problem']} → {' / '.join(x['options'])}" for x in r['copy']]) + '\n'


def main():
    a = argparse.ArgumentParser(); [a.add_argument(k, type=Path) for k in ('video', 'film', 'cues', 'out')]
    a.add_argument('--run', action='store_true'); a.add_argument('--note', default='', help='补充说明，比如这一版改了什么、上一轮的意见'); a.add_argument('--model', default='gemini-4-neon-high'); o = a.parse_args()
    f = json.loads(o.film.read_text(encoding='utf-8')); cues = json.loads(o.cues.read_text(encoding='utf-8')); t = f['timeline']; at = lambda k: f['bgm']['first'] + f['bgm']['beat'] * k
    old = o.out / 'review.json'; note = o.note
    if old.exists():
        try: note += '\n上一轮的意见：\n' + '\n'.join(f"- {x['start']:.1f}s {x['what']}" for x in unwrap(old)['issues'] if x['severity'] != '小毛病')
        except (ValueError, KeyError): pass
    (o.out / 'strips').mkdir(parents=True, exist_ok=True); [p.unlink() for p in (o.out / 'strips').iterdir()]
    small = o.out / 'review.mp4'; kbps = int(4.4 * 8000 / f['end']) - 96
    subprocess.run(['ffmpeg', '-v', 'error', '-y', '-i', o.video, '-vf', 'scale=960:-2:flags=lanczos,fps=30', '-c:v', 'libx264', '-preset', 'slow', '-b:v', f'{kbps}k', '-maxrate', f'{kbps * 2}k', '-bufsize', f'{kbps * 2}k', '-c:a', 'aac', '-b:a', '96k', '-movflags', '+faststart', small], check=True)
    for k in [*t['titles'], t['wall'], t['drop'], *t['pages'][1:], t['lookup'], t['lookup'] + 5, *t['features'], t['outro'], t['outro'] + 4.5]:
        s = max(0, at(k) - .35); check.strip(o.video, o.out / 'strips' / f'{s:05.2f}-{s + 1:05.2f}.jpg', s, s + 1)
    rows = [(k, f'标题「{w}」') for k, w in zip(t['titles'], f['titles'])] + [(t['wall'], f"封面墙：大字「{f['wall']['word']}」，小字「{f['wall']['line']}」"), (t['drop'], '起势，封面墙炸开')]
    rows += [(k, f"媒体库：[{p['tag']}] {p['caption']}") for k, p in zip(t['pages'], f['pages'])] + [(t['lookup'], f"查词：[{f['lookup']['tag']}] {f['lookup']['caption']}，随后飞出一个词")]
    rows += [(k, f"功能：[{p['tag']}] {p['caption']}") for k, p in zip(t['features'], f['features'])] + [(t['outro'], f"片尾：「{f['outro']['word']}」「{f['outro']['line']}」")]
    (o.out / 'schema.json').write_text(json.dumps(SCHEMA), encoding='utf-8')
    (o.out / 'prompt.txt').write_text(PROMPT.format(video=small.name, end=f['end'], bpm=60 / f['bgm']['beat'], drop=at(t['drop']), parts='\n'.join(f'- {at(k):.1f}s {v}' for k, v in rows), cues='\n'.join(f"- {c['time']:.2f}s {c['sound']} {c['gain']}dB" for c in cues) or '- 没有', note=f'\n{note.strip()}\n' if note.strip() else ''), encoding='utf-8')
    print(f'审片版 {small.stat().st_size / 1e6:.1f} MB，胶片条 {len(list((o.out / "strips").iterdir()))} 张 → {o.out}')
    if o.run:
        r = subprocess.run(['agy', '-p', (o.out / 'prompt.txt').read_text(encoding='utf-8'), '--model', o.model, '--sandbox', '--new-project', '--output-format', 'json', '--json-schema', 'schema.json'], cwd=o.out, capture_output=True, stdin=subprocess.DEVNULL, text=True, encoding='utf-8', timeout=900)
        if r.returncode: sys.exit(f'agy 退出 {r.returncode}：{r.stderr[-400:]}')
        old.write_text(r.stdout, encoding='utf-8'); got = unwrap(old); e = got['evidence']; norm = lambda x: ''.join(c for c in x if c.isalnum())
        (o.out / 'review.md').write_text(markdown(got), encoding='utf-8'); print(f'意见 → {o.out / "review.md"}')
        want = {'金字': (f['lookup']['word'], e['gold_word']), '假名': (f['lookup']['reading'], e['gold_word_reading'])}
        wrong = [f'{k}答成「{v}」' for k, (w, v) in want.items() if norm(w) not in norm(v)] + ['没听到声音'] * (not e['heard_audio']) + ['没看到画面'] * (not e['saw_video'])
        if wrong: sys.exit('它没真看，这份作废：' + '、'.join(wrong))


if __name__ == '__main__':
    main()
