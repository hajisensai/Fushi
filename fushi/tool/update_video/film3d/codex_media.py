"""让 Codex 带着声音和图片回答一次。`codex exec` 只收图片，app-server 的 localAudio 才收声音，所以走这里。

只读沙箱、不留会话、不批准任何操作。返回最后一条回复的文字；失败抛 RuntimeError。
"""
import json, queue, subprocess, threading, time
from pathlib import Path


def ask(prompt, cwd, images=(), audio=(), model='gpt-6.3-astra', effort='high', schema=None, timeout=1200):
    cwd = Path(cwd).resolve()
    p = subprocess.Popen(['codex', 'app-server'], cwd=cwd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, encoding='utf-8', errors='replace')
    inbox = queue.Queue(); end = time.monotonic() + timeout

    def pump():
        for line in p.stdout: inbox.put(line)
        inbox.put(None)

    def send(**m): p.stdin.write(json.dumps(m) + '\n'); p.stdin.flush()

    def receive():
        while True:
            try: line = inbox.get(timeout=max(.1, end - time.monotonic()))
            except queue.Empty: raise RuntimeError(f'codex {timeout} 秒没答完') from None
            if line is None: raise RuntimeError('codex app-server 提前退出')
            try: m = json.loads(line)
            except ValueError: continue
            if 'method' in m and 'id' in m: send(id=m['id'], error={'code': -32601, 'message': 'review only'}); continue
            return m

    def call(i, method, params):
        send(id=i, method=method, params=params)
        while True:
            m = receive()
            if m.get('id') == i:
                if 'error' in m: raise RuntimeError(f"{method}：{m['error'].get('message')}")
                return m['result']

    threading.Thread(target=pump, daemon=True).start()
    try:
        call(1, 'initialize', {'clientInfo': {'name': 'film-review', 'version': '1'}}); send(method='initialized')
        thread = call(2, 'thread/start', {'cwd': str(cwd), 'model': model, 'sandbox': 'read-only', 'approvalPolicy': 'never', 'ephemeral': True})['thread']['id']
        items = [{'type': 'text', 'text': prompt}] + [{'type': 'localImage', 'path': str((cwd / x).resolve())} for x in images] + [{'type': 'localAudio', 'path': str((cwd / x).resolve())} for x in audio]
        send(id=3, method='turn/start', params={'threadId': thread, 'input': items, 'effort': effort, **({'outputSchema': schema} if schema else {})})
        answer = ''
        while True:
            m = receive()
            if m.get('id') == 3 and 'error' in m: raise RuntimeError(f"turn/start：{m['error'].get('message')}")
            q = m.get('params') or {}
            if m.get('method') == 'item/completed' and q.get('item', {}).get('type') == 'agentMessage': answer = q['item'].get('text', '')
            if m.get('method') == 'turn/completed':
                if q['turn']['status'] != 'completed': raise RuntimeError(f"codex {q['turn']['status']}：{(q['turn'].get('error') or {}).get('message')}")
                return answer
    finally:
        p.kill(); p.wait()
