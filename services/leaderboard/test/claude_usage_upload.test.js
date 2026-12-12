import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { appendFileSync, existsSync, mkdirSync, mkdtempSync, rmSync, statSync, utimesSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { CHECKPOINT_MS, aggregate, emptyCache, loadCache, saveCache } from '../../../tool/claude_usage_upload.mjs';

// 上传端的增量扫描：每个会话日志只解析上次之后追加的完整行，结果必须与整份重扫一致。
const NOW = Date.UTC(2026, 11, 4, 12);
const DAY = '2026-12-04';

/** 一行 assistant 用量日志。 */
const line = (id, output, { model = 'claude-opus-5-5', day = DAY, req = 'r' } = {}) =>
  `${JSON.stringify({
    type: 'assistant',
    timestamp: `${day}T01:00:00Z`,
    requestId: `${req}${id}`,
    message: { id: `m${id}`, model, usage: { input_tokens: 1, output_tokens: output, cache_read_input_tokens: 10, cache_creation_input_tokens: 2 } },
  })}\n`;

let dir;
beforeEach(() => {
  dir = mkdtempSync(join(tmpdir(), 'usage-scan-'));
  mkdirSync(join(dir, 'p'));
});
afterEach(() => rmSync(dir, { recursive: true, force: true }));

const full = () => aggregate(dir, 3, NOW);
const total = (rows) => rows.reduce((a, r) => ({ requests: a.requests + r.requests, output: a.output + r.output }), { requests: 0, output: 0 });

describe('claude_usage_upload 增量扫描', () => {
  it('追加的行只读一次，结果与整份重扫一致', () => {
    const f = join(dir, 'p', 'a.jsonl');
    writeFileSync(f, line(1, 5) + line(2, 7));
    const cache = emptyCache();
    expect(total(aggregate(dir, 3, NOW, cache))).toEqual({ requests: 2, output: 12 });
    appendFileSync(f, line(3, 11) + line(1, 9));
    const rows = aggregate(dir, 3, NOW, cache);
    expect(rows).toEqual(full());
    expect(total(rows)).toEqual({ requests: 3, output: 27 });
  });

  it('没写完的末行不算，写完后从它的开头接着读', () => {
    const f = join(dir, 'p', 'a.jsonl');
    const l2 = line(2, 7);
    writeFileSync(f, line(1, 5) + l2.slice(0, 40));
    const cache = emptyCache();
    expect(total(aggregate(dir, 3, NOW, cache))).toEqual({ requests: 1, output: 5 });
    appendFileSync(f, l2.slice(40));
    expect(total(aggregate(dir, 3, NOW, cache))).toEqual({ requests: 2, output: 12 });
  });

  it('文件被重写（同长或更长、文件头不同）就整份重读，不留旧行的用量', () => {
    const f = join(dir, 'p', 'a.jsonl');
    writeFileSync(f, line(1, 5));
    const cache = emptyCache();
    aggregate(dir, 3, NOW, cache);
    writeFileSync(f, line(8, 3) + line(9, 4));
    const rows = aggregate(dir, 3, NOW, cache);
    expect(rows).toEqual(full());
    expect(total(rows)).toEqual({ requests: 2, output: 7 });
  });

  it('文件变短就整份重读', () => {
    const f = join(dir, 'p', 'a.jsonl');
    writeFileSync(f, line(1, 5) + line(2, 7));
    const cache = emptyCache();
    aggregate(dir, 3, NOW, cache);
    writeFileSync(f, line(1, 5));
    expect(total(aggregate(dir, 3, NOW, cache))).toEqual({ requests: 1, output: 5 });
  });

  it('删掉的、移出时间窗的日志随之移出缓存和结果；同一响应跨文件取输出最大的一条', () => {
    const a = join(dir, 'p', 'a.jsonl');
    const b = join(dir, 'p', 'b.jsonl');
    const c = join(dir, 'p', 'c.jsonl');
    writeFileSync(a, line(1, 5));
    writeFileSync(b, line(1, 9) + line(2, 1));
    writeFileSync(c, line(3, 100));
    const cache = emptyCache();
    expect(total(aggregate(dir, 3, NOW, cache))).toEqual({ requests: 3, output: 110 });
    rmSync(b);
    const old = new Date(NOW - 30 * 86400 * 1000);
    utimesSync(c, old, old);
    const rows = aggregate(dir, 3, NOW, cache);
    expect(total(rows)).toEqual({ requests: 1, output: 5 });
    expect(Object.keys(cache.files)).toEqual([a]);
  });

  it('缓存落盘读回后照样增量；坏的或旧版本的缓存当空的', () => {
    const f = join(dir, 'p', 'a.jsonl');
    const path = join(dir, 'cache.json');
    writeFileSync(f, line(1, 5));
    const cache = loadCache(path);
    aggregate(dir, 3, NOW, cache);
    saveCache(path, cache);
    appendFileSync(f, line(2, 7));
    expect(total(aggregate(dir, 3, NOW, loadCache(path)))).toEqual({ requests: 2, output: 12 });
    writeFileSync(path, '{not json');
    expect(loadCache(path)).toEqual(emptyCache());
    writeFileSync(path, JSON.stringify({ version: 0, files: {} }));
    expect(loadCache(path)).toEqual(emptyCache());
  });

  it('窄窗口建的缓存给宽窗口用：更早的日子不漏，与新缓存的宽窗口结果一致', () => {
    const f = join(dir, 'p', 'a.jsonl');
    writeFileSync(f, line(1, 5, { day: '2026-11-30' }) + line(2, 7, { day: '2026-12-02' }) + line(3, 11));
    const cache = emptyCache();
    expect(total(aggregate(dir, 2, NOW, cache))).toEqual({ requests: 2, output: 18 });
    const wide = aggregate(dir, 5, NOW, cache);
    expect(wide).toEqual(aggregate(dir, 5, NOW));
    expect(total(wide)).toEqual({ requests: 3, output: 23 });
    // 再收窄回去照样对，缓存项随之收窄。
    expect(aggregate(dir, 2, NOW, cache)).toEqual(aggregate(dir, 2, NOW));
    expect(aggregate(dir, 5, NOW, cache)).toEqual(wide);
  });

  it('扫描中途定时落缓存：被杀在半途，落下的缓存接着用结果照样对', () => {
    for (let i = 0; i < 4; i++) writeFileSync(join(dir, 'p', `f${i}.jsonl`), line(i, i + 1));
    let t = 0;
    const clock = () => (t += CHECKPOINT_MS);
    const snapshots = [];
    const cache = emptyCache();
    aggregate(dir, 3, NOW, cache, { clock, checkpoint: () => snapshots.push(JSON.parse(JSON.stringify(cache))) });
    expect(snapshots.length).toBeGreaterThanOrEqual(3);
    const first = snapshots[0];
    const files = Object.keys(first.files);
    expect(files.length).toBe(1);
    expect(first.files[files[0]].offset).toBe(statSync(files[0]).size);
    appendFileSync(join(dir, 'p', 'f3.jsonl'), line(9, 50));
    expect(aggregate(dir, 3, NOW, first)).toEqual(full());
  });

  it('读缓存时删掉已死进程留下的临时文件，活着的进程的不动', () => {
    const path = join(dir, 'cache.json');
    const dead = `${path}.2147483646.tmp`;
    const live = `${path}.${process.ppid}.tmp`;
    const other = `${path}.bak`;
    for (const p of [dead, live, other]) writeFileSync(p, 'x');
    loadCache(path);
    expect(existsSync(dead)).toBe(false);
    expect(existsSync(live)).toBe(true);
    expect(existsSync(other)).toBe(true);
  });
});
