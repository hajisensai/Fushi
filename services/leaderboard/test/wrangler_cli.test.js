// 拍板台 / 反馈 / 部署前置门等脚本的 wrangler 失败路径与缺失迁移诊断测试。
// 用真 node:sqlite + 假 wrangler.js 子进程 / 可注入 spawn 复现 wrangler 3.x 的真实输出形状
// （--json 错误写在 stdout 且 stderr 为空；--file 错误带 ANSI 颜色写在 stderr 且 stdout 为横幅），
// 不依赖网络与线上凭据。

import { createRequire } from 'node:module';
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { afterEach, describe, expect, it } from 'vitest';
import { makeEnv } from './harness.js';
import {
  MIGRATIONS_DIR, d1, d1Write, formatWranglerError, parseMigrations, parseSchemaError,
  parseWranglerJson, parseWranglerJsonValue, requiredMigrations, wrangler,
} from '../scripts/wrangler.mjs';
import {
  FEEDBACK_SCHEMA, devAccountSql, dupLookupSql, existingIdsSql, fixedSql, inlineSql, listSql, main as feedbackMain,
  newEntries, newSql, replySql, showSql, statusRowSql, statusSql, summarizeSql,
} from '../scripts/feedback.mjs';
import { scanQueue } from '../scripts/feedback_queue.mjs';
import {
  DECISIONS_SCHEMA, addSql, closeSql, decisionReader, main as decisionsMain, noteSql, planSql, verdictSql,
} from '../scripts/decisions.mjs';
import {
  SCHED_HEALTH_SCHEMA, checkReport, reconcile,
} from '../scripts/sched_health.mjs';
import { wranglerJson } from '../scripts/deploy_preflight.mjs';
import { SET_FILES_SQL, blockDecisionPlan, unblockDecisionPlan } from '../src/decisions.js';

const { DatabaseSync } = createRequire(import.meta.url)('node:sqlite');

const tempDirs = [];
const openDbs = [];
function makeTempDir(prefix = 'fushi-wrangler-test-') {
  const dir = mkdtempSync(join(tmpdir(), prefix));
  tempDirs.push(dir);
  return dir;
}

afterEach(() => {
  while (openDbs.length) openDbs.pop().close();
  while (tempDirs.length) rmSync(tempDirs.pop(), { recursive: true, force: true });
});

/** 在临时 serviceDir 里放一个可执行脚本充当 node_modules/wrangler/bin/wrangler.js（走真实 spawnSync 子进程）。 */
function makeStubServiceDir(scriptSource) {
  const dir = makeTempDir();
  const binDir = join(dir, 'node_modules', 'wrangler', 'bin');
  mkdirSync(binDir, { recursive: true });
  writeFileSync(join(binDir, 'wrangler.js'), scriptSource, 'utf8');
  writeFileSync(join(dir, 'wrangler.toml'), 'name = "fushi-leaderboard"\n', 'utf8');
  return dir;
}

/**
 * 建一个用真 SQLite 驱动的 wrangler 后端（支持真实子进程或同进程快速 spawn）：
 *  - 先按 applied 列表执行真实 migrations/*.sql，并（若 recordMigrations 为真）建 d1_migrations 表记账；
 *  - 收到 `--json --command <sql>` 时按 wrangler 3.x 口径：成功出 JSON 数组到 stdout，失败把
 *    `{"error":{"text":"...: SQLITE_ERROR"}}` 打到 stdout、stderr 留空、退 1；
 *  - 收到 `--file <path>` 时按 wrangler 3.x 口径：横幅打到 stdout、失败把带 ANSI 颜色的 ERROR 打到 stderr、退 1。
 */
function makeSqliteWrangler({
  applied = [], recordMigrations = true, recordedNames = null, seed = null, childProcess = false,
} = {}) {
  const dir = makeTempDir('fushi-wrangler-db-');
  const dbPath = childProcess ? join(dir, 'local.sqlite') : ':memory:';
  const db = new DatabaseSync(dbPath);
  if (!childProcess) openDbs.push(db);
  if (recordMigrations) {
    db.exec('CREATE TABLE IF NOT EXISTS d1_migrations (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT UNIQUE, applied_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP)');
  }
  for (const name of applied) {
    db.exec(readFileSync(join(MIGRATIONS_DIR, name), 'utf8'));
  }
  if (recordMigrations) {
    for (const name of (recordedNames ?? applied)) {
      db.prepare('INSERT INTO d1_migrations (name) VALUES (?)').run(name);
    }
  }
  if (seed) seed(db);

  const binDir = join(dir, 'node_modules', 'wrangler', 'bin');
  mkdirSync(binDir, { recursive: true });
  writeFileSync(join(dir, 'wrangler.toml'), 'name = "fushi-leaderboard"\n', 'utf8');

  if (childProcess) {
    db.close();
    writeFileSync(join(binDir, 'wrangler.js'), `
import { readFileSync } from 'node:fs';
import { DatabaseSync } from 'node:sqlite';

const args = process.argv.slice(2);
const isJson = args.includes('--json');
const cmdIdx = args.indexOf('--command');
const fileIdx = args.indexOf('--file');
const db = new DatabaseSync(${JSON.stringify(dbPath)});
try {
  if (cmdIdx >= 0) {
    const stmt = db.prepare(args[cmdIdx + 1]);
    const rows = stmt.columns().length > 0 ? stmt.all() : (stmt.run(), []);
    process.stdout.write(JSON.stringify([{ results: rows, success: true, meta: { rows_read: rows.length } }]) + '\\n');
  } else if (fileIdx >= 0) {
    const sql = readFileSync(args[fileIdx + 1], 'utf8');
    if (!isJson) process.stdout.write('🌀 Executing on local database fushi-leaderboard\\n');
    db.exec(sql);
    if (isJson) process.stdout.write(JSON.stringify([{ results: [], success: true }]) + '\\n');
  }
} catch (e) {
  const text = e.message + ': SQLITE_ERROR';
  if (isJson) {
    process.stdout.write('\\n' + JSON.stringify({ error: { text } }, null, 2) + '\\n');
  } else {
    process.stderr.write('\\u001b[31m✘ [ERROR]\\u001b[0m \\u001b[1m' + text + '\\u001b[0m\\n');
  }
  process.exit(1);
} finally {
  db.close();
}
`, 'utf8');
    return { wranglerOpts: { serviceDir: dir } };
  }

  writeFileSync(join(binDir, 'wrangler.js'), '', 'utf8');
  const spawn = (_cmd, argv, opts) => {
    const args = argv.slice(1);
    const isJson = args.includes('--json');
    const cmdIdx = args.indexOf('--command');
    const fileIdx = args.indexOf('--file');
    let stdout = '';
    let stderr = '';
    let status = 0;
    try {
      if (cmdIdx >= 0) {
        const stmt = db.prepare(args[cmdIdx + 1]);
        const rows = stmt.columns().length > 0 ? stmt.all() : (stmt.run(), []);
        stdout = `${JSON.stringify([{ results: rows, success: true, meta: { rows_read: rows.length } }])}\n`;
      } else if (fileIdx >= 0) {
        const sql = readFileSync(args[fileIdx + 1], 'utf8');
        if (!isJson) stdout = '🌀 Executing on local database fushi-leaderboard\n';
        db.exec(sql);
        if (isJson) stdout = `${JSON.stringify([{ results: [], success: true }])}\n`;
      }
    } catch (e) {
      status = 1;
      const text = `${e.message}: SQLITE_ERROR`;
      if (isJson) stdout = `\n${JSON.stringify({ error: { text } }, null, 2)}\n`;
      else stderr = `\u001b[31m✘ [ERROR]\u001b[0m \u001b[1m${text}\u001b[0m\n`;
    }
    const asBuf = opts?.encoding === 'buffer';
    return {
      status,
      stdout: asBuf ? Buffer.from(stdout, 'utf8') : stdout,
      stderr: asBuf ? Buffer.from(stderr, 'utf8') : stderr,
    };
  };
  return { wranglerOpts: { serviceDir: dir, spawn } };
}

const ALL_MIGRATIONS = parseMigrations(MIGRATIONS_DIR).files;

/**
 * 报错首行点名的迁移恰好是 schema 需要、库里又没有的那些（无关迁移一条不混），条数也对得上。
 * 期望值由 schema 推出：以后给脚本加列、加迁移，这里跟着变，不写死条数。
 */
function expectMissing(message, schema, applied) {
  const firstLine = message.split('\n')[0];
  const missing = requiredMigrations(schema).filter((f) => !applied.includes(f));
  expect(ALL_MIGRATIONS.filter((f) => firstLine.includes(f))).toEqual(missing);
  expect(firstLine).toContain(`共 ${missing.length} 条未上线`);
}

describe('wrangler 失败输出原文（stdout + stderr）', () => {
  it('真实子进程：错误只在 stdout（stderr 为空，典型 --json 失败）时完整保留 stdout 原文', () => {
    const serviceDir = makeStubServiceDir(`
      process.stdout.write('\\n{\\n  "error": {\\n    "text": "no such column: d.blocked_on at offset 7: SQLITE_ERROR"\\n  }\\n}\\n');
      process.exit(1);
    `);
    let caught;
    try {
      wrangler(['d1', 'execute', 'fushi-leaderboard', '--remote', '--json', '--command', 'SELECT 1'], { serviceDir });
    } catch (e) {
      caught = e;
    }
    expect(caught).toBeInstanceOf(Error);
    expect(caught.message).toContain('stdout:');
    expect(caught.message).toContain('no such column: d.blocked_on at offset 7: SQLITE_ERROR');
    expect(caught.message).not.toContain('stderr:');
  });

  it('真实子进程：stdout 与 stderr 都有内容时两者原文一并保留；binary 模式（Buffer）同样解码输出', () => {
    const serviceDir = makeStubServiceDir(`
      process.stdout.write('Proxy notice on stdout\\n{"error":{"text":"token expired"}}\\n');
      process.stderr.write('WARNING: something on stderr\\nERROR: auth failed\\n');
      process.exit(2);
    `);
    for (const binary of [false, true]) {
      let caught;
      try {
        wrangler(['r2', 'object', 'get', 'bucket/key', '--pipe'], { serviceDir, binary });
      } catch (e) {
        caught = e;
      }
      expect(caught).toBeInstanceOf(Error);
      expect(caught.message).toContain('失败（2）');
      expect(caught.message).toContain('stdout:');
      expect(caught.message).toContain('Proxy notice on stdout');
      expect(caught.message).toContain('token expired');
      expect(caught.message).toContain('stderr:');
      expect(caught.message).toContain('ERROR: auth failed');
    }
  });

  it('stdout 与 stderr 均为空时给出明确说明，不抛异常；非 JSON 输出也带出 stdout 原文', () => {
    expect(formatWranglerError(['d1', 'execute', 'db'], { status: 1, stdout: '', stderr: '' }))
      .toContain('stdout 与 stderr 均为空');
    expect(() => parseWranglerJson('<html>502 Bad Gateway</html>')).toThrow(/502 Bad Gateway/);
    expect(() => parseWranglerJsonValue('plain text failure', ['deployments', 'status'])).toThrow(/plain text failure/);
  });

  it('鉴权失败时 wrangler 附带的 whoami（邮箱 / 账户名 / 账户 id）不进报错，错误本身保留', () => {
    // 输出形状照 wrangler 3.114 main() 的 isAuthenticationError 分支：stderr 报错，stdout 最后是 whoami。
    const message = formatWranglerError(['deployments', 'status'], {
      status: 1,
      stdout: '\n📎 It looks like you are authenticating Wrangler via a custom API token set in an environment variable.\n'
        + 'Getting User settings...\n👋 You are logged in with an User API Token, associated with the email owner@example.com.\n'
        + '│ Account Name │ Account ID │\n│ Owner Home │ 0123456789abcdef │\n',
      stderr: '✘ [ERROR] A request to the Cloudflare API failed. Authentication error [code: 10000]\n',
    });
    expect(message).toContain('Authentication error [code: 10000]');
    expect(message).toContain('custom API token set in an environment variable');
    expect(message).toContain('账户信息已略去');
    expect(message).not.toMatch(/owner@example\.com|Owner Home|0123456789abcdef/);
  });

  it('deploy_preflight.mjs 的 wranglerJson 失败时同样保留 stdout 与 stderr 原文', () => {
    const serviceDir = makeStubServiceDir(`
      process.stdout.write('{"error":{"text":"D1_ERROR: authentication failed [code: 10000]"}}');
      process.stderr.write('extra stderr detail');
      process.exit(1);
    `);
    let caught;
    try {
      wranglerJson(['d1', 'execute', 'fushi-leaderboard', '--remote', '--json', '--command', 'SELECT 1'], { serviceDir });
    } catch (e) {
      caught = e;
    }
    expect(caught).toBeInstanceOf(Error);
    expect(caught.message).toContain('D1_ERROR: authentication failed [code: 10000]');
    expect(caught.message).toContain('extra stderr detail');
  });
});

describe('脚本用到的迁移没上线时先说明缺哪几条，再附原文', () => {
  it('decisions.mjs list（真实子进程）：只缺 0033_decision_blocks.sql 时开头先点名它（不误报无关迁移），再附 stdout 原文', async () => {
    const applied = ALL_MIGRATIONS.filter((f) => f < '0033');
    const { wranglerOpts } = makeSqliteWrangler({ applied, childProcess: true });
    let caught;
    try {
      await decisionsMain(['list', '--local'], () => {}, { wranglerOpts });
    } catch (e) {
      caught = e;
    }
    expect(caught).toBeInstanceOf(Error);
    expect(caught.message.split('\n')[0]).toContain('0033_decision_blocks.sql');
    expectMissing(caught.message, DECISIONS_SCHEMA, applied);
    expect(caught.message).toContain('wrangler d1 migrations apply fushi-leaderboard --local');
    expect(caught.message).toContain('stdout:');
    expect(caught.message).toContain('no such column: d.blocked_on');
    expect(caught.message.indexOf('0033_decision_blocks.sql')).toBeLessThan(caught.message.indexOf('stdout:'));
  });

  it('decisions.mjs list：同时缺多条拍板台迁移（0022 / 0023 / 0033）时全部列出，不混入 notices / api_keys 等无关迁移', async () => {
    const applied = ALL_MIGRATIONS.filter((f) => f <= '0021_install_stats_snapshot.sql');
    const { wranglerOpts } = makeSqliteWrangler({ applied });
    let caught;
    try {
      await decisionsMain(['list', '--local'], () => {}, { wranglerOpts });
    } catch (e) {
      caught = e;
    }
    expect(caught).toBeInstanceOf(Error);
    const firstLine = caught.message.split('\n')[0];
    expectMissing(caught.message, DECISIONS_SCHEMA, applied);
    expect(firstLine).toContain('0022_decision_original.sql');
    expect(firstLine).toContain('0023_decision_files.sql');
    expect(firstLine).toContain('0033_decision_blocks.sql');
    expect(caught.message).toContain('no such column: d.blocked_on');
  });

  it('decisions.mjs close（d1Write --file，ANSI 错误在 stderr、横幅在 stdout）：识别缺列并先列缺失迁移，同时保留 stdout 与 stderr', async () => {
    const applied = ALL_MIGRATIONS.filter((f) => f < '0033');
    const { wranglerOpts } = makeSqliteWrangler({
      applied,
      seed: (db) => db.exec("INSERT INTO decisions (id, kind, title, ask, rec, created_at, updated_at) VALUES ('d1', 'pr', 't', 'a', 'do', 1, 1)"),
    });
    let caught;
    try {
      await decisionsMain(['close', 'd1', '--text', '已处理', '--local'], () => {}, { wranglerOpts });
    } catch (e) {
      caught = e;
    }
    expect(caught).toBeInstanceOf(Error);
    expect(caught.message.split('\n')[0]).toContain('0033_decision_blocks.sql');
    expect(caught.message).toContain('stdout:');
    expect(caught.message).toContain('Executing on local database');
    expect(caught.message).toContain('stderr:');
    expect(caught.message).toContain('no such column: p.blocked_on');
  });

  it('feedback.mjs queue：同时缺 0028_feedback_repo_bug.sql 与 0033_decision_blocks.sql 时全部点名，不误报 srs / ai_usage 等迁移', async () => {
    const applied = ALL_MIGRATIONS.filter((f) => f < '0028');
    const { wranglerOpts } = makeSqliteWrangler({
      applied,
      seed: (db) => {
        db.exec("INSERT INTO feedback (id, ticket_hash, category, title, body, created_at, updated_at) VALUES ('fb00000001', 'h', 'bug', 't', 'b', 1, 1)");
        db.exec("INSERT INTO decisions (id, kind, title, ask, rec, created_at, updated_at) VALUES ('dec1', 'pr', 't', 'a', 'do', 1, 1)");
      },
    });
    let caught;
    try {
      await feedbackMain(['queue', '--local'], () => {}, { wranglerOpts, merged: new Set() });
    } catch (e) {
      caught = e;
    }
    expect(caught).toBeInstanceOf(Error);
    const firstLine = caught.message.split('\n')[0];
    expectMissing(caught.message, FEEDBACK_SCHEMA, applied);
    expect(firstLine).toContain('0028_feedback_repo_bug.sql');
    expect(firstLine).toContain('0033_decision_blocks.sql');
    expect(caught.message).toContain('stdout:');
    expect(caught.message).toContain('SQLITE_ERROR');
  });

  it('空库（未跑任何迁移、连 d1_migrations 表也没有）：先列出脚本所需的全部迁移并说明 d1_migrations 未初始化', async () => {
    const { wranglerOpts } = makeSqliteWrangler({ applied: [], recordMigrations: false });
    let caught;
    try {
      await decisionsMain(['list', '--local'], () => {}, { wranglerOpts });
    } catch (e) {
      caught = e;
    }
    expect(caught).toBeInstanceOf(Error);
    const firstLine = caught.message.split('\n')[0];
    expect(firstLine).toContain('d1_migrations 表尚未初始化');
    for (const f of requiredMigrations(DECISIONS_SCHEMA)) expect(firstLine).toContain(f);
    expect(caught.message).toContain('no such table: decisions');
  });

  it('feedback.mjs new：缺 0016_feedback_submission_key.sql 时识别 INSERT 缺列并先列缺失迁移', async () => {
    const applied = ALL_MIGRATIONS.filter((f) => f < '0016');
    const { wranglerOpts } = makeSqliteWrangler({
      applied,
      seed: (db) => db.exec("INSERT INTO accounts (id, email_hash, nickname, discriminator, role, created_at) VALUES ('dev1', 'h', '哈吉', 1, 'dev', 0)"),
    });
    let caught;
    try {
      await feedbackMain(
        ['new', '--as', '哈吉', '--category', 'bug', '--title', '测试', '--text', '正文', '--local'],
        () => {},
        { wranglerOpts },
      );
    } catch (e) {
      caught = e;
    }
    expect(caught).toBeInstanceOf(Error);
    expect(caught.message).toContain('0016_feedback_submission_key.sql');
    expect(caught.message).toContain('has no column named submission_hash');
  });

  it('feedback.mjs new 写库失败且回查已写入状态也失败时，保留原始 d1Write 报错不被二次错误盖掉', async () => {
    const serviceDir = makeStubServiceDir('');
    let n = 0;
    const fakeSpawn = () => {
      n += 1;
      if (n === 1) {
        return { status: 0, stdout: JSON.stringify([{ results: [{ id: 'dev1', nickname: '哈吉', discriminator: 1 }], success: true }]), stderr: '' };
      }
      if (n === 2) {
        return { status: 0, stdout: JSON.stringify([{ results: [], success: true }]), stderr: '' };
      }
      if (n === 3) {
        return { status: 1, stdout: '{"error":{"text":"D1 write quota exceeded"}}', stderr: '' };
      }
      return { status: 1, stdout: '{"error":{"text":"secondary lookup failed"}}', stderr: '' };
    };
    let caught;
    try {
      await feedbackMain(
        ['new', '--as', '哈吉', '--category', 'bug', '--title', '测试', '--text', '正文', '--remote'],
        () => {},
        { wranglerOpts: { serviceDir, spawn: fakeSpawn } },
      );
    } catch (e) {
      caught = e;
    }
    expect(caught).toBeInstanceOf(Error);
    expect(caught.message).toContain('D1 write quota exceeded');
    expect(caught.message).toContain('回查已写入状态失败');
    expect(caught.message).toContain('secondary lookup failed');
  });

  it('d1_migrations 已记录迁移但库里仍缺列时，点名定义该列的迁移并提示核对目标库', async () => {
    const applied = ALL_MIGRATIONS.filter((f) => f < '0033');
    const { wranglerOpts } = makeSqliteWrangler({ applied, recordedNames: ALL_MIGRATIONS });
    let caught;
    try {
      await decisionsMain(['list', '--local'], () => {}, { wranglerOpts });
    } catch (e) {
      caught = e;
    }
    expect(caught).toBeInstanceOf(Error);
    expect(caught.message.split('\n')[0]).toContain('0033_decision_blocks.sql');
    expect(caught.message.split('\n')[0]).toContain('d1_migrations 已记录为已应用');
    expect(caught.message).toContain('no such column: d.blocked_on');
  });

  it('非缺表 / 缺列错误（如鉴权失败）不多调 d1_migrations，直接带出 stdout 与 stderr 原文', () => {
    const serviceDir = makeStubServiceDir('');
    const calls = [];
    const fakeSpawn = (_cmd, args) => {
      calls.push(args);
      return {
        status: 1,
        stdout: '{"error":{"text":"Authentication error [code: 10000]"}}',
        stderr: 'wrangler auth warning',
      };
    };
    let caught;
    try {
      d1('SELECT d.blocked_on FROM decisions d', '--remote', undefined, {
        schema: DECISIONS_SCHEMA, serviceDir, spawn: fakeSpawn,
      });
    } catch (e) {
      caught = e;
    }
    expect(calls).toHaveLength(1);
    expect(caught.message).toContain('Authentication error [code: 10000]');
    expect(caught.message).toContain('wrangler auth warning');
    expect(caught.message).not.toContain('缺少脚本用到的数据库迁移');
  });

  it('查 d1_migrations 本身失败时回退到静态 migrations/*.sql 匹配，不吞原报错', () => {
    const serviceDir = makeStubServiceDir('');
    let n = 0;
    const fakeSpawn = () => {
      n += 1;
      if (n === 1) {
        return { status: 1, stdout: '{"error":{"text":"no such column: d.blocked_on at offset 7: SQLITE_ERROR"}}', stderr: '' };
      }
      return { status: 1, stdout: '{"error":{"text":"network timeout"}}', stderr: '' };
    };
    let caught;
    try {
      d1('SELECT d.blocked_on FROM decisions d', '--remote', undefined, {
        schema: DECISIONS_SCHEMA, serviceDir, spawn: fakeSpawn,
      });
    } catch (e) {
      caught = e;
    }
    expect(n).toBe(2);
    expect(caught.message).toContain('0033_decision_blocks.sql');
    expect(caught.message).toContain('no such column: d.blocked_on');
  });

  it('诊断自身抛错（声明的列在迁移里已不存在）时，原始报错照样完整抛出，诊断的错附在后面', () => {
    const serviceDir = makeStubServiceDir('');
    const spawn = () => ({ status: 1, stdout: '{"error":{"text":"no such column: d.blocked_on: SQLITE_ERROR"}}', stderr: '' });
    const opts = { schema: { decisions: ['renamed_away'] }, serviceDir, spawn };
    for (const call of [() => d1('SELECT d.blocked_on FROM decisions d', '--remote', undefined, opts), () => d1Write('SELECT 1', '--remote', opts)]) {
      let caught;
      try {
        call();
      } catch (e) {
        caught = e;
      }
      expect(caught.message).toMatch(/^wrangler d1 execute[^]*no such column: d\.blocked_on[^]*\n缺失迁移诊断失败：迁移声明里的列不存在：decisions\.renamed_away$/);
      expect(caught.status).toBe(1);
    }
  });

  it('d1Write：非 schema 错误同样带出 stdout / stderr 且不额外查库', () => {
    const serviceDir = makeStubServiceDir('');
    const calls = [];
    const fakeSpawn = (_cmd, args) => {
      calls.push(args);
      return { status: 1, stdout: 'remote import error on stdout', stderr: 'detail on stderr' };
    };
    expect(() => d1Write('UPDATE decisions SET state = "done"', '--remote', {
      schema: DECISIONS_SCHEMA, serviceDir, spawn: fakeSpawn,
    })).toThrow(/remote import error on stdout[\s\S]*detail on stderr/);
    expect(calls).toHaveLength(1);
  });

  it('parseSchemaError 覆盖 SQLite / D1 常见缺表与缺列原文格式（含 ANSI 颜色码）', () => {
    expect(parseSchemaError('{"error":{"text":"no such table: decisions: SQLITE_ERROR"}}'))
      .toEqual({ kind: 'table', table: 'decisions' });
    expect(parseSchemaError('{"error":{"text":"no such column: d.blocked_on at offset 7: SQLITE_ERROR"}}'))
      .toEqual({ kind: 'column', qualifier: 'd', column: 'blocked_on' });
    expect(parseSchemaError('', '\u001b[31m✘ [ERROR]\u001b[0m \u001b[1mno such column: blocked_on: SQLITE_ERROR\u001b[0m'))
      .toEqual({ kind: 'column', qualifier: null, column: 'blocked_on' });
    expect(parseSchemaError('{"error":{"text":"table decisions has no column named original: SQLITE_ERROR"}}'))
      .toEqual({ kind: 'column', table: 'decisions', column: 'original' });
    expect(parseSchemaError('{"error":{"text":"UNIQUE constraint failed"}}')).toBeNull();
  });
});

describe('迁移解析与脚本 schema 声明漂移守卫（真 SQLite）', () => {
  it('parseMigrations 与真 SQLite 跑完全部迁移后的表与列 100% 一致', () => {
    const catalog = parseMigrations(MIGRATIONS_DIR);
    const raw = makeEnv().DB.raw;
    const liveTables = raw.prepare("SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%' ORDER BY name")
      .all().map((r) => r.name);
    expect([...catalog.tables.keys()].sort()).toEqual(liveTables);
    for (const table of liveTables) {
      const liveCols = raw.prepare(`PRAGMA table_info(${table})`).all().map((c) => c.name).sort();
      const parsedCols = [...catalog.columns.keys()]
        .filter((k) => k.startsWith(`${table}.`))
        .map((k) => k.slice(table.length + 1))
        .sort();
      expect(parsedCols, `表 ${table} 的列清单与真库不一致`).toEqual(liveCols);
    }
  });

  /** 只跑指定迁移文件的最小真库：任何脚本用到了未声明的列，这里会立刻因缺列炸红。 */
  function minimalDb(migrations) {
    const db = new DatabaseSync(':memory:');
    openDbs.push(db);
    for (const f of migrations) db.exec(readFileSync(join(MIGRATIONS_DIR, f), 'utf8'));
    return db;
  }

  it('只跑 DECISIONS_SCHEMA 对应的迁移即可跑通拍板台脚本全部读写 SQL', async () => {
    const db = minimalDb(requiredMigrations(DECISIONS_SCHEMA));
    const now = Date.UTC(2026, 11, 1);
    db.exec(addSql([{ id: 'd1', kind: 'pr', title: '标题', ask: '问题', rec: 'do', original: '原文' }], now).sql);
    db.exec(verdictSql('d1', 'do', now + 1));
    db.exec(noteSql('d1', '开始处理', now + 2));
    db.exec(`${inlineSql(SET_FILES_SQL, ['d1', '[]', now + 3])};`);
    expect(db.prepare('SELECT files FROM decisions WHERE id = ?').get('d1').files).toBe('[]');

    const read = async (sql, args) => db.prepare(inlineSql(sql, args)).all();
    const blocked = await blockDecisionPlan(read, 'd1', { external: 'author' }, '等回复', now + 4);
    db.exec(planSql(blocked.plan));
    const unblocked = await unblockDecisionPlan(read, 'd1', '收到了', now + 5);
    db.exec(planSql(unblocked.plan));

    const reader = decisionReader((sql) => db.prepare(sql).all());
    expect((await reader.loadStage('action')).rows.map((r) => r.id)).toEqual(['d1']);
    expect((await reader.loadOne('d1')).id).toBe('d1');
    db.exec(closeSql('d1', 'done', '完成', now + 6));
  });

  it('只跑 FEEDBACK_SCHEMA 对应的迁移即可跑通反馈脚本全部读写 SQL', async () => {
    const db = minimalDb(requiredMigrations(FEEDBACK_SCHEMA));
    const now = Date.UTC(2026, 11, 1);
    db.exec("INSERT INTO accounts (id, email_hash, nickname, discriminator, role, created_at) VALUES ('dev1', 'h', '哈吉', 1, 'dev', 0)");
    expect(db.prepare(devAccountSql('哈吉')).all()).toHaveLength(1);
    const entries = await newEntries([{ category: 'bug', title: '测试', body: '正文' }]);
    const existing = db.prepare(dupLookupSql(entries.map((e) => e.hash), now)).all();
    const { ids: [id], sql } = await newSql(entries, { id: 'dev1' }, now, existing);
    db.exec(sql);
    expect(db.prepare(existingIdsSql([id])).all()).toHaveLength(1);
    expect(db.prepare(listSql({ status: 'active' })).all()).toHaveLength(1);
    expect(db.prepare(listSql({ status: 'flagged' })).all()).toHaveLength(0);
    const [rowSql, msgSql] = showSql(id);
    expect(db.prepare(rowSql).get().id).toBe(id);
    expect(db.prepare(msgSql).all()).toEqual([]);
    db.exec(summarizeSql(id, '总结', now + 1));
    db.exec(replySql({ [id]: '回复' }, 'dev1', now + 2));
    const row = db.prepare(statusRowSql(id)).get();
    db.exec(statusSql(row, 'dev1', 'in_progress', '处理中', now + 3));
    db.exec(fixedSql(id, 'a'.repeat(40), 'app', now + 4));
    db.exec("INSERT INTO decisions (id, kind, title, ask, rec, created_at, updated_at) VALUES ('c1', 'pr', 't', 'a', 'do', 1, 1)");
    expect(scanQueue((q) => db.prepare(q).all(), new Set()).counts.total).toBe(1);
  });

  it('只跑 SCHED_HEALTH_SCHEMA 对应的迁移即可跑通调度体检脚本全部读写 SQL', async () => {
    const db = minimalDb(requiredMigrations(SCHED_HEALTH_SCHEMA));
    const now = Date.UTC(2026, 11, 1);
    db.exec("INSERT INTO accounts (id, email_hash, nickname, discriminator, role, created_at) VALUES ('wBtFO05mSuEKt1Iq', 'h', 'bot', 1, 'dev', 0)");
    const io = { read: (sql) => db.prepare(sql).all(), write: (sql) => db.exec(sql) };
    const report = checkReport({
      v: 1,
      source: 'aaaaaaaaaaaa',
      scope: 'dev',
      episodes: [{ rule: 'push-stuck', target: 'cloud', sinceMs: now, lastMs: now, count: 2, facts: {} }],
    }, { now });
    expect(await reconcile(io, report, now)).toHaveLength(1);
  });
});
