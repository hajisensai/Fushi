import { describe, expect, it } from 'vitest';
import { makeEnv } from './harness.js';
import { decisionReader, httpBackend, main } from '../scripts/decisions.mjs';

function fixture() {
  const db = makeEnv().DB.raw;
  const reads = [];
  const backend = decisionReader((sql) => {
    const rows = db.prepare(sql).all();
    reads.push({ sql, rows: rows.length });
    return rows;
  });
  const insert = db.prepare("INSERT INTO decisions(id, kind, title, ask, rec, created_at, updated_at, verdict, verdict_at) VALUES (?, 'pr', '标题', '提问', 'do', ?, 1, ?, 10)");
  const note = db.prepare("INSERT INTO decision_notes(decision_id, author, body, created_at) VALUES (?, 'claude', ?, ?)");
  return { db, insert, note, backend, reads };
}

describe('拍板 CLI 直连读取', () => {
  it('show 只读指定卡和它的留言，旧卡不受列表窗口限制', async () => {
    const { insert, note, backend, reads } = fixture();
    insert.run('old', 1, 'do');
    note.run('old', '后写', 20);
    note.run('old', '先写', 10);
    for (let i = 0; i < 501; i++) {
      insert.run('new' + i, 2, null);
      note.run('new' + i, '无关', 10);
    }
    const out = [];
    await main(['show', 'old'], (line) => out.push(line), { backend });
    expect(out.join('')).toMatch(/先写[\s\S]*后写/);
    expect(reads.map((r) => r.rows)).toEqual([1, 2]);
    expect(reads[1].sql).toContain('WHERE n.decision_id IN');
    await expect(main(['show', 'missing'], undefined, { backend })).rejects.toThrow('没有这条');
    expect(reads).toHaveLength(3);
    await expect(main(['show', "x'"], undefined, { backend })).rejects.toThrow('不合法');
    expect(reads).toHaveLength(3);
  });

  it('跨状态分页与详情分页保留所有旧待办、同时间项、解释与等待语义', async () => {
    const { db, insert, note, backend, reads } = fixture();
    for (let i = 0; i < 103; i++) insert.run('task' + i, 1, 'do');
    insert.run('answered', 3, 'explain');
    note.run('answered', '已说明', 11);
    insert.run('pending', 3, 'mockup');
    note.run('pending', '早于拍板', 9);
    insert.run('waiting', 3, 'do');
    db.prepare("UPDATE decisions SET blocked_on = 'external:user' WHERE id = 'waiting'").run();
    for (let i = 0; i < 1001; i++) insert.run('recent' + i, 4, null);
    const out = [];
    await main(['list', '--raw'], (line) => out.push(line), { backend });
    const rows = JSON.parse(out[0]);
    expect(rows.map((r) => r.id)).toEqual(['pending', ...Array.from({ length: 103 }, (_, i) => 'task' + i).sort()]);
    expect(rows[0].stage).toBe('explain');
    expect(reads.map((r) => r.rows)).toEqual([1000, 107, 100, 1, 4, 0]);
    expect((await backend.loadStage('wait')).rows.map((r) => r.id)).toEqual(['waiting']);
    expect((await backend.loadStage('todo')).rows.at(-1).id).toBe('answered');
    const all = await backend.loadStage('all');
    expect(all.total).toBe(1107);
    expect(new Set(all.rows.map((r) => r.id)).size).toBe(all.total);
  });

  it('HTTP show 使用已有的单卡端点', async () => {
    const urls = [];
    const backend = httpBackend({ token: 'local', base: 'https://example.invalid', fetchImpl: async (url) => {
      urls.push(url);
      return Response.json({ item: { id: 'old' } });
    } });
    expect(await backend.loadOne('old')).toEqual({ id: 'old' });
    expect(urls).toEqual(['https://example.invalid/v1/decisions/old']);
  });
});
