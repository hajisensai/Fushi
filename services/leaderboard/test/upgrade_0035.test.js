import { createRequire } from 'node:module';
import { readFileSync, readdirSync } from 'node:fs';
import { describe, expect, it } from 'vitest';

const { DatabaseSync } = createRequire(import.meta.url)('node:sqlite');
const dir = new URL('../migrations/', import.meta.url);
const sql = (name) => readFileSync(new URL(name, dir), 'utf8');

describe('已运行初版 0035 的生产库', () => {
  it('不重放旧迁移也能补齐统计索引和侧文件字段', () => {
    const db = new DatabaseSync(':memory:');
    try {
      for (const name of readdirSync(dir).filter((n) => n.endsWith('.sql') && n < '0035').sort()) {
        db.exec(sql(name));
      }
      db.exec('CREATE INDEX idx_install_days_version_first ON install_days(version, day) WHERE verified = 1');
      for (const name of ['0035_srs_donation_content.sql', '0036_srs_donation_side_objects.sql',
        '0037_install_days_verified_day.sql']) db.exec(sql(name));
      const plan = db.prepare('EXPLAIN QUERY PLAN SELECT day FROM install_days INDEXED BY idx_install_days_verified_day WHERE verified = 1 ORDER BY day LIMIT 1').all();
      expect(plan.map((p) => p.detail).join(' ')).toContain('idx_install_days_verified_day');
      const fields = new Map(db.prepare("PRAGMA table_info('srs_donations')").all().map((c) => [c.name, c]));
      for (const key of ['content_bytes', 'content_updated_at', 'extras_obj', 'content_obj']) {
        expect(fields.get(key).notnull).toBe(0);
      }
      expect(fields.get('content_gen')).toMatchObject({ notnull: 1, dflt_value: '0' });
    } finally {
      db.close();
    }
  });
});
