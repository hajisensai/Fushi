#!/usr/bin/env node
// 调度体检的上报端：把调度器记在 health.json 里的问题（fushi/tool/sched/sched_health.dart，规则与阈值都在那边）
// 变成应用内反馈。一类问题一条；还在就原地更新，恢复就结案，七天内再犯重开同一条。
//
//   node scripts/sched_health.mjs sweep [--state <调度器状态目录>] [--dry-run]
//       读本机的 health.json，把还没送到的送出去。开发机由每 10 分钟的 CI 红巡检带着跑
//       （tool/claude_hooks/ci_red_watch.mjs），云端会话由调度器自己起。全送到才退 0；送不到的留在本机，下次再送。
//   node scripts/sched_health.mjs apply <报告文件> [--session]
//       把一份报告写进反馈库。没有数据库凭据的会话经转交信箱由开发机跑（fushi/tool/cloud_handoff.dart），
//       所以报告是不可信输入：只认 checkReport 里列出的字段。
//
// 写库前先读、写完再读一遍对账（reconcile），重复送、并发送、送到一半断线都不会多建。

import { execFileSync } from 'node:child_process';
import { existsSync, mkdtempSync, readFileSync, renameSync, rmSync, writeFileSync } from 'node:fs';
import { connect } from 'node:net';
import { homedir, tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import {
  DEV_CLI_ORIGIN, contentHash, feedbackInsertStatement, normalizeSubmission, ticketHash,
} from '../src/feedback.js';
import { hex, randomId, sha256 } from '../src/util.js';
import { enableEnvProxy, envFetch } from './env_proxy.mjs';
import { devAccountSql, inlineSql, pickDevAccount, sqlText } from './feedback.mjs';
import { d1, d1Write } from './wrangler.mjs';

/** sched_health.mjs 用到的表与列；由 migrations/*.sql 推出所需迁移，由单测对着真 SQLite 守卫。 */
export const SCHED_HEALTH_SCHEMA = Object.freeze({
  accounts: ['id', 'nickname', 'discriminator', 'role'],
  feedback: [
    'id', 'ticket_hash', 'account_id', 'category', 'title', 'body', 'contact', 'meta',
    'status', 'dev_reply_at', 'created_at', 'updated_at',
    'flags', 'content_hash', 'origin', 'parent_id',
    'install_id', 'install_verified', 'submission_hash',
  ],
  feedback_messages: ['feedback_id', 'author', 'account_id', 'body', 'status', 'created_at'],
});

const REPORTER = 'wBtFO05mSuEKt1Iq';
const HOUR = 3_600_000;
const DAY = 24 * HOUR;
/** 还没好的问题最多这么久更新一次（次数、时长）。 */
export const REFRESH_MS = HOUR;
/** 来源这么久没再说话就当它好了：会话机器可能已被回收，不会再来报「恢复」。 */
export const SOURCE_GONE_MS = DAY;
/** 自动结案后这么久内再犯，重开同一条。 */
export const REOPEN_MS = 7 * DAY;
/** 人工标了不修 / 重复的，这么久内不再报。 */
export const DECLINED_MS = 30 * DAY;
/** 人工结案后还坏着的，等这么久再新建（修复要先合入、调度器要先换代）。 */
export const SETTLED_MS = DAY;

/**
 * 问题类别 → 标题、做法（判据不在 sched_health.dart 的再写在哪）。与 SchedHealthRule 一一对应（schedHealth 测试核对），
 * 除了调度器自己判不出的两条：daemon-hung 在这里判，actions-backlog 由 tool/ci_queue.mjs 判。
 */
export const RULES = {
  'push-stuck': ['往机器推代码快照反复卡死', '看 git push 到该节点为什么没有进展：代理、信箱中转、快照大小、对端磁盘。'],
  'cloud-out': ['有活在等，云机一直没到位', '看叫机器失败的原因：触发令牌、额度、CLI 是否应答、信箱是否可达。'],
  'cloud-no-show': ['叫了好几台云机都没来', '叫了没到，打开该会话看原因（claude.ai/code/ 后面接会话号）：可能被自动模式拦下，也可能到了账号同时运行的上限。触发「受理」和运行「成功」都不代表机器会到。'],
  'queue-stuck': ['作业排队迟迟没有动静', '用 heavy.dart --status 看它在等什么：槽、内存、节点条件，还是放置规则。'],
  'queue-long': ['排队预计时间长时间过长', '看积压来自哪类作业、哪些节点没在干活，决定加机器还是减活。'],
  'task-slow': ['作业用时远超预计', '看是准备、编译还是测试本身慢，以及该节点的估时是否过期。'],
  'slot-idle': ['槽被占着，没有活在跑', '看是谁领了槽没有开工、或做完了没有交还。'],
  'phantom-failure': ['没在该节点跑过的单元被记成失败', '看客户端交回单元时带的避开名单（avoid）是怎么来的。'],
  'daemon-error': ['调度器内部反复出错', '看 daemon.log 里的异常栈。'],
  'daemon-crash': ['调度器反复崩溃', '看 daemon.log 每次最后几行和系统的内存记录。'],
  'daemon-restarts': ['调度器反复重启', '看 daemon.log 里每次退出的理由：是否几个检出的版本互相顶替。'],
  'daemon-hung': ['调度器进程还在，但没有心跳', '看 daemon.log 停在哪一步；确认卡死后再重启。'],
  'actions-backlog': ['GitHub Actions 排队积压', '看还要的 run 是哪些 workflow、有没有该归并的没归并（docs/agent/ci.md「过期 run」），再看能不能由自己的机器代跑。',
    'tool/ci_queue.mjs'],
};
const TARGET = /^[a-z0-9][a-z0-9_.-]{0,39}$/i;
const NUMBERS = { minutes: '分钟', predicted: '预计分钟', machines: '配置机器数', through: '同期成功次数', up: '当时在的台数', of: '最近作业数' };
const WORDS = { kind: '作业类型', others: '还在的云机' };
const SESSIONS = '没来的会话';

/** 自由文本只留说明：去掉网址、路径、邮箱和像密钥的长串（与 schedHealthPlain 同一口径，这边不信对方洗过）。 */
export function plain(text) {
  return String(text).slice(0, 2000)
    .replace(/\s+/g, ' ')
    .replace(/\b[a-z][a-z0-9+.-]*:\/\/\S+/gi, '<url>')
    .replace(/[^\s@]{1,80}@[^\s@]+/g, '<address>')
    .replace(/\b[A-Za-z]:\\[^'";]*/g, '<path>')
    .replace(/[\\/][^\s'":;,)]+/g, '<path>')
    .replace(/[A-Za-z0-9_~+=-]{20,}/g, '<...>')
    .trim().slice(0, 160);
}

/**
 * 只认得的字段才留下；其余一律不要。
 * @returns {{source: string, scope: string, episodes: Array<{rule: string, target: string, since: number, last: number, ended: number | null, count: number, facts: Record<string, number | string>}>}}
 */
export function checkReport(raw, { session = false, now = Date.now() } = {}) {
  if (!raw || raw.v !== 1 || !Array.isArray(raw.episodes)) throw new Error('不是体检报告');
  if (!/^[0-9a-f]{12}$/.test(raw.source)) throw new Error('报告没有来源');
  const time = (v) => (Number.isSafeInteger(v) && v > now - 60 * DAY && v < now + HOUR ? v : null);
  const episodes = raw.episodes.slice(0, 100).flatMap((e) => {
    const since = time(e?.sinceMs);
    const last = time(e?.lastMs);
    if (!e || !Object.hasOwn(RULES, e.rule) || !TARGET.test(e.target) || since === null || last === null) return [];
    const facts = {};
    for (const key of Object.keys(NUMBERS)) {
      if (Number.isSafeInteger(e.facts?.[key]) && e.facts[key] >= 0) facts[key] = e.facts[key];
    }
    for (const key of Object.keys(WORDS)) {
      if (typeof e.facts?.[key] === 'string' && /^[a-z0-9 -]{1,60}$/i.test(e.facts[key])) facts[key] = e.facts[key];
    }
    if (typeof e.facts?.sessions === 'string' && /^session_[0-9A-Za-z]{1,64}( session_[0-9A-Za-z]{1,64}){0,2}$/.test(e.facts.sessions)) {
      facts.sessions = e.facts.sessions;
    }
    if (typeof e.facts?.why === 'string' && e.facts.why) facts.why = plain(e.facts.why);
    return [{ rule: e.rule, target: e.target, since, last, ended: time(e.endedMs),
      count: Number.isSafeInteger(e.count) && e.count > 0 ? Math.min(e.count, 1e6) : 1, facts }];
  });
  return { source: raw.source, scope: session || raw.scope !== 'dev' ? 'session' : 'dev', episodes };
}

const keyOf = (scope, e) => `${scope}:${e.rule}:${e.target}`;
const when = (ms) => `${new Date(ms).toISOString().slice(0, 16).replace('T', ' ')} UTC`;
const isActive = (row) => row.status === 'open' || row.status === 'in_progress';

function titleOf(key) {
  const [scope, rule, target] = key.split(':');
  return `[调度体检] ${RULES[rule][0]}（${scope === 'dev' ? '开发机' : '云端会话'}，${target}）`;
}

/** 正文全由状态生成，所以每次更新都是整段换掉。 */
export function bodyOf(state) {
  const [scope, rule, target] = state.key.split(':');
  const live = Object.values(state.sources);
  const lines = live.sort((a, b) => a.since - b.since).slice(0, 20).map((s) => {
    const facts = Object.entries(s.facts).map(([k, v]) => `${NUMBERS[k] ?? WORDS[k] ?? (k === 'sessions' ? SESSIONS : '原因')} ${v}`);
    return `- ${when(s.since)} 起，最近一次 ${when(s.last)}，最多同时 ${s.count} 次${facts.length ? `；${facts.join('，')}` : ''}`;
  });
  return [
    '调度器自动体检发现、自动登记。恢复后自动结案，七天内再犯会重开本条。',
    `问题：${RULES[rule][0]}\n范围：${scope === 'dev' ? '开发机的共用调度器' : '云端会话自己的调度器'}，${target}\n累计出现：${state.times} 次`,
    live.length ? `现在还有问题的机器（${live.length} 台）：\n${lines.join('\n')}` : '现在没有机器还有这个问题。',
    `怎么查：${RULES[rule][1]}\n判据与阈值：${RULES[rule][2] ?? 'fushi/tool/sched/sched_health.dart'} 的 ${rule}；说明见 docs/agent/heavy-lease.md「自动体检」。`,
  ].join('\n\n');
}

/**
 * 库里最近的一条（[row]，没有为 null）加上 [source] 报的 [e] → 要做什么；null = 库里已经是这样。
 * `e` 为 null 时只清理不再说话的来源。
 */
export function planFor(row, key, source, e, now) {
  const old = row?.state;
  const state = old ? structuredClone(old) : { key, times: 0, sources: {}, seen: {} };
  const known = e !== null && (state.seen[source] ?? 0) >= e.since;
  const mine = state.sources[source];
  if (!row) return e ? create(key, source, e, null) : null;
  if (!isActive(row)) {
    if (!e) return null;
    const quiet = now - row.updated_at;
    if (old.over) {
      // 自动结案的：没报过的才算再犯，近的重开，久的另建。
      if (known) return null;
      if (quiet >= REOPEN_MS) return create(key, source, e, row);
    } else {
      // 人工结案的：尊重它；修好的该生效了还坏着，才另建一条。
      const declined = row.status === 'wont_fix' || row.status === 'duplicate';
      if (e.ended || quiet < (declined ? DECLINED_MS : SETTLED_MS) || e.last - row.updated_at < SETTLED_MS) return null;
      return create(key, source, e, row);
    }
  }

  const said = [];
  if (e && !e.ended) {
    if (known && !mine) return null;
    if (mine && known && e.last - mine.last < REFRESH_MS) return cleaned();
    state.sources[source] = entry(e);
  } else if (e) {
    if (known && !mine) return cleaned();
    delete state.sources[source];
  }
  if (e && !known) {
    state.times += 1;
    state.seen[source] = e.since;
  }
  return cleaned();

  function cleaned() {
    for (const [name, s] of Object.entries(state.sources)) {
      if (now - s.last >= SOURCE_GONE_MS) delete state.sources[name];
    }
    for (const [name, since] of Object.entries(state.seen)) {
      if (now - since > 40 * DAY && !state.sources[name]) delete state.seen[name];
    }
    const over = Object.keys(state.sources).length === 0;
    if (JSON.stringify(state) === JSON.stringify(old)) {
      if (!(over && isActive(row))) return null;
    }
    let status = row.status;
    if (over && isActive(row)) {
      status = 'closed';
      said.push('体检不再发现这个问题，自动结案。');
    } else if (!over && !isActive(row)) {
      status = 'open';
      said.push(`又出现了（第 ${state.times} 次），自动重开。`);
    } else if (over && e) {
      said.push(`又出现过一次（${when(e.since)} 起，${when(e.ended)} 恢复），已恢复，不重开。`);
    }
    state.over = over;
    return { row, state, status, said: said.join('') };
  }
}

const entry = (e) => ({ since: e.since, last: e.last, count: e.count, facts: e.facts });

function create(key, source, e, before) {
  const live = !e.ended;
  return {
    row: null,
    before,
    state: { key, times: 1, sources: live ? { [source]: entry(e) } : {}, seen: { [source]: e.since }, over: !live },
    status: live ? 'open' : 'closed',
    said: live ? '' : `登记时已恢复（${when(e.since)} 起，${when(e.ended)} 恢复），直接结案。`,
  };
}

const FOUND = 'SELECT id, status, updated_at, meta FROM feedback '
  + `WHERE account_id = ${sqlText(REPORTER)} AND json_extract(meta, '$.schedHealth.key')`;

function rowsOf(rows) {
  return rows.map((r) => ({ id: r.id, status: r.status, updated_at: Number(r.updated_at), meta: r.meta, state: JSON.parse(r.meta).schedHealth }));
}

/** 一份计划 → SQL。改动以「还是我读到的那份」为条件：别人先改了就一行不动，由 reconcile 重读重算。 */
export async function sqlFor(plan, now) {
  // write 每次不同，后一句靠它认出前一句是不是自己写成的。
  const meta = JSON.stringify({ schedHealth: { ...plan.state, write: randomId(8) } });
  const key = plan.state.key;
  const id = plan.row?.id ?? randomId(10);
  const out = [];
  if (plan.row) {
    out.push(`UPDATE feedback SET meta = ${sqlText(meta)}, body = ${sqlText(bodyOf(plan.state))}`
      + (plan.said ? `, status = '${plan.status}', updated_at = ${now}, dev_reply_at = ${now}` : '')
      + ` WHERE id = '${id}' AND status = '${plan.row.status}' AND meta = ${sqlText(plan.row.meta)}`);
  } else {
    const sub = normalizeSubmission({
      category: 'bug', title: titleOf(key),
      body: bodyOf(plan.state) + (plan.before ? `\n\n之前的同类反馈：#${plan.before.id}（${plan.before.status}）` : ''),
    });
    const [sql, args] = feedbackInsertStatement({
      id, ticketHash: await ticketHash(randomId(32)), accountId: REPORTER, sub: { ...sub, meta }, now, flags: [],
      contentHash: await contentHash(sub), origin: DEV_CLI_ORIGIN, parentId: null, installId: null, installVerified: false,
      // 同时来的第二条撞唯一索引，建不出来。
      submissionHash: hex(await sha256(new TextEncoder().encode(`sched-health\n${key}\n${plan.before?.id ?? ''}`))),
    });
    out.push(inlineSql(sql, args).replace('INSERT INTO', 'INSERT OR IGNORE INTO'));
    if (plan.status !== 'open') out.push(`UPDATE feedback SET status = '${plan.status}' WHERE id = '${id}'`);
  }
  if (plan.said) {
    const status = plan.status === (plan.row?.status ?? 'open') ? 'NULL' : `'${plan.status}'`;
    out.push(`INSERT INTO feedback_messages (feedback_id, author, account_id, body, status, created_at) `
      + `SELECT id, 'dev', account_id, ${sqlText(plan.said)}, ${status}, ${now} FROM feedback WHERE id = '${id}' AND meta = ${sqlText(meta)}`);
  }
  return `${out.join(';\n')};`;
}

/**
 * 把报告写进库，直到库里就是报告说的样子。
 * @param {{read: (sql: string) => any[] | Promise<any[]>, write: (sql: string) => void | Promise<void>}} db
 */
export async function reconcile(db, report, now = Date.now()) {
  const done = [];
  if (report.episodes.length) pickDevAccount(REPORTER, await db.read(devAccountSql(REPORTER)));
  const settle = async (find, key, e) => {
    for (let turn = 0; ; turn += 1) {
      const [row = null] = rowsOf(await db.read(find));
      const plan = planFor(row, key, report.source, e, now);
      if (!plan) return;
      if (turn === 4) throw new Error(`写不进去：${key}`);
      await db.write(await sqlFor(plan, now));
      done.push(`${plan.row ? `#${plan.row.id}` : '新建'} ${key} → ${plan.status}`);
    }
  };
  for (const e of [...report.episodes].sort((a, b) => a.since - b.since)) {
    const key = keyOf(report.scope, e);
    await settle(`${FOUND} = ${sqlText(key)} ORDER BY created_at DESC, rowid DESC LIMIT 1`, key, e);
  }
  // 顺带：来源都不说话了的，结案。
  for (const row of rowsOf(await db.read(`${FOUND} IS NOT NULL AND status IN ('open', 'in_progress')`))) {
    await settle(`${FOUND} = ${sqlText(row.state.key)} AND id = '${row.id}'`, row.state.key, null);
  }
  return done;
}

const throughWrangler = {
  read: (sql) => d1(sql, '--remote', undefined, { schema: SCHED_HEALTH_SCHEMA })[0],
  write: (sql) => d1Write(sql, '--remote', { schema: SCHED_HEALTH_SCHEMA }),
};

/** D1 的 HTTP 接口：会话机器上没有 wrangler。 */
export function throughApi(env, fetchIt = envFetch(env)) {
  const toml = readFileSync(fileURLToPath(new URL('../wrangler.toml', import.meta.url)), 'utf8');
  const id = /database_id\s*=\s*"([0-9a-f-]{36})"/.exec(toml)[1];
  const url = `https://api.cloudflare.com/client/v4/accounts/${env.CLOUDFLARE_ACCOUNT_ID}/d1/database/${id}/query`;
  const ask = async (sql) => {
    const res = await fetchIt(url, {
      method: 'POST', body: JSON.stringify({ sql }), signal: AbortSignal.timeout(60_000),
      headers: { authorization: `Bearer ${env.CLOUDFLARE_API_TOKEN}`, 'content-type': 'application/json' },
    });
    const said = await res.json().catch(() => null);
    if (!res.ok || !said?.success) throw new Error(`D1 接口拒绝（${res.status}）`);
    return said.result;
  };
  return { read: async (sql) => (await ask(sql))[0].results, write: async (sql) => { await ask(sql); } };
}

function readJson(file) {
  try {
    return JSON.parse(readFileSync(file, 'utf8'));
  } catch {
    return null;
  }
}

function writeJson(file, value) {
  writeFileSync(`${file}.tmp`, JSON.stringify(value));
  renameSync(`${file}.tmp`, file);
}

const nameOf = (e) => `${e.rule}|${e.target}|${e.sinceMs}`;

/** 还没送到的：没送过、送过之后结束了，或还没好而上次送已过去一小时。 */
export function unsent(health, sent) {
  return health.episodes.filter((e) => {
    const was = sent[nameOf(e)];
    if (!was) return true;
    return e.endedMs ? !was.ended : e.lastMs - was.last >= REFRESH_MS;
  });
}

/** 调度器的端口还接不接连接：进程号可能已经是别人的了。 */
function answers(stateDir) {
  const port = readJson(join(stateDir, 'endpoint.json'))?.port;
  if (!Number.isInteger(port) || port < 1 || port > 65_535) return Promise.resolve(false);
  return new Promise((done) => {
    const socket = connect({ host: '127.0.0.1', port, timeout: 5_000 });
    const end = (yes) => { socket.destroy(); done(yes); };
    socket.once('connect', () => end(true)).once('error', () => end(false)).once('timeout', () => end(false));
  });
}

/**
 * 心跳停了而进程还在：连着两次看到同一个心跳才算（机器刚睡醒时，第一次看到的也是旧心跳）。
 * [hung] 是上次留下的，改动写回 memo.hung；返回要一并报的那一段。
 */
export function lookAtBeat(health, memo, alive, now) {
  const late = !health.stopped && now - health.atMs > (health.beatLateMs ?? 600_000);
  const was = memo.hung;
  if (late && alive) {
    const looks = was && was.beat === health.atMs ? was.looks + 1 : 1;
    memo.hung = { beat: health.atMs, looks, last: now };
  } else if (was && !was.ended) {
    if (was.looks < 2) delete memo.hung;
    else memo.hung = { ...was, ended: now };
  }
  const h = memo.hung;
  if (!h || h.looks < 2) return [];
  return [{ rule: 'daemon-hung', target: 'daemon', sinceMs: h.beat, lastMs: h.last, endedMs: h.ended,
    count: 1, facts: { minutes: Math.round((h.last - h.beat) / 60_000) } }];
}

export function stateDirOf(env, platform = process.platform) {
  // 与调度器同样的拼法：哪个平台都用 /，不随跑这段代码的机器变。
  const base = env.FUSHI_HEAVY_DIR
    || (platform === 'win32' ? `${env.LOCALAPPDATA ?? `${homedir()}/AppData/Local`}/fushi-heavy`
      : `${env.HOME ?? homedir()}/.cache/fushi-heavy`);
  return `${base}/sched`;
}

/** tool/ci_queue.mjs 记 Actions 队列的地方；问题段的格式与 health.json 相同。 */
export const actionsFileOf = (stateDir) => join(stateDir, 'actions-queue.json');

/** 送一份报告：开发机直接写库；会话有数据库凭据就走接口，没有就转交给开发机。 */
async function send(report, env) {
  const checked = checkReport(report);
  if (report.scope !== 'session') return reconcile(throughWrangler, checked);
  if (env.CLOUDFLARE_API_TOKEN && env.CLOUDFLARE_ACCOUNT_ID) {
    try {
      return await reconcile(throughApi(env), checked);
    } catch (error) {
      if (!env.FUSHI_CLOUD_BASE) throw error;
      console.error(`${error.message}；改走转交`);
    }
  }
  if (!env.FUSHI_CLOUD_BASE) throw new Error('这台机器没有可用的上报途径');
  const dir = mkdtempSync(join(tmpdir(), 'fushi-health-'));
  try {
    const file = join(dir, 'report.json');
    writeFileSync(file, JSON.stringify(report));
    execFileSync(join(env.FUSHI_CLOUD_BASE, 'bin', 'fushi-handoff'), ['sched-health', file], { stdio: 'ignore', timeout: 7 * 60_000 });
    return ['已转交'];
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

/** @returns {Promise<string[]>} 做了什么；没有要送的为空。抛错 = 没送到，本机的「已送」记录不变。 */
export async function sweep(stateDir, { dryRun = false, now = Date.now(), alive = answers, deliver = (r) => send(r, process.env) } = {}) {
  const health = readJson(join(stateDir, 'health.json'));
  if (health?.v !== 1) return [];
  const memoFile = join(stateDir, 'health-sent.json');
  const memo = readJson(memoFile) ?? {};
  const sent = memo.sent ?? {};
  const late = !health.stopped && now - health.atMs > (health.beatLateMs ?? 600_000);
  const hung = lookAtBeat(health, memo, late && await alive(stateDir), now);
  // Actions 只有一个队列，由开发机看。
  const actions = health.scope === 'dev' ? readJson(actionsFileOf(stateDir))?.episodes ?? [] : [];
  const all = { ...health, episodes: [...health.episodes, ...hung, ...actions] };
  const todo = unsent(all, sent);
  // 每小时看一次：开着的条目里，来源早就不说话的要结案。
  const clean = health.scope === 'dev' && now - (memo.cleaned ?? 0) >= REFRESH_MS;
  if (dryRun) return todo.map((e) => `${keyOf(health.scope, e)}${e.endedMs ? '（已恢复）' : ''}`);
  // 先记下心跳看到第几次：送不送得到都算看过。
  if (JSON.stringify(readJson(memoFile)?.hung) !== JSON.stringify(memo.hung)) writeJson(memoFile, memo);
  if (!todo.length && !clean) return [];
  // 一次最多三十段：转交信箱一份的长度有限。
  const did = [];
  for (let at = 0; at === 0 || at < todo.length; at += 30) {
    did.push(...await deliver({ v: 1, source: health.source, scope: health.scope, episodes: todo.slice(at, at + 30) }));
  }
  const names = new Set(all.episodes.map(nameOf));
  for (const e of todo) sent[nameOf(e)] = { last: e.lastMs, ended: Boolean(e.endedMs) };
  memo.sent = Object.fromEntries(Object.entries(sent).filter(([name]) => names.has(name)));
  memo.cleaned = now;
  writeJson(memoFile, memo);
  return did;
}

async function main(argv) {
  const [cmd, file] = argv;
  const say = (did) => console.log(did.length ? did.join('\n') : '没有要写的');
  if (cmd === 'sweep') {
    const at = argv.indexOf('--state');
    const dir = at >= 0 ? argv[at + 1] : stateDirOf(process.env);
    if (!dir) throw new Error('--state 要给目录');
    say(await sweep(dir, { dryRun: argv.includes('--dry-run') }));
  } else if (cmd === 'apply' && file && existsSync(file)) {
    say(await reconcile(throughWrangler, checkReport(JSON.parse(readFileSync(file, 'utf8')), { session: argv.includes('--session') })));
  } else {
    throw new Error('用法：sched_health.mjs sweep [--state <目录>] [--dry-run] | apply <报告文件> [--session]');
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  Promise.resolve().then(() => {
    enableEnvProxy();
    return main(process.argv.slice(2));
  }).catch((error) => {
    console.error(plain(error.message));
    process.exitCode = 1;
  });
}
