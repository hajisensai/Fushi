// 处理台 /dev/usage 的明细汇总：把本机 Claude Code / Codex 的会话日志按
// 「UTC 日 × harness × 模型 × 项目 × 身份（主会话 / 子代理类型）」汇总，另出每日「会话 × 模型」明细（费用、冷启动、主会话上下文）与模型单价。
// 由 tool/claude_usage_upload.mjs 调用并上传到 POST /v1/ci/usage/detail（服务端 services/leaderboard/src/ai_usage_detail.js）。
//
// 口径参照 NekroAI/kitestring 的用量页（只照口径重写，没有搬它的代码）：
//   - 新计算 = input + 缓存写 + output；缓存命中率 = 缓存读 / (input + 缓存写 + 缓存读)。
//   - 冷启动：一次回复重建的缓存 > COLD_THRESHOLD，且读到的缓存不到上一次回复上下文的一半。
//     原因按顺序判：会话第一条 start（不上报）→ 中间压缩过 compact → 换了模型 model → 距上次回复超过缓存档位 idle → other。
//   - 主会话 / 子任务：Claude Code 的 <会话>/subagents/agent-*.jsonl 与 isSidechain 行是子任务；Codex 看 session_meta 的 subagent 来源。
//   - 身份（agent）：主会话是 main；Claude Code 子代理取旁边 agent-*.meta.json 的 agentType（scout / worker / reviewer …），
//     workflow 里的代理加 wf: 前缀；读不到类型的子任务记 unknown。
// 比公开页 /usage 多发的内容：会话 id 前 12 位与项目目录名。项目名只有白名单前缀（默认 fushi）的原样发，
// 其余在本机换成「项目 #xxxx」（名字哈希的前 4 位，同一个项目始终同一个代号）再发，真名不出这台机器。
// 不发提示词、回复或文件路径。

import { readFileSync, readdirSync, statSync, existsSync, writeFileSync, mkdirSync } from 'node:fs';
import { homedir } from 'node:os';
import { createHash } from 'node:crypto';
import { basename, dirname, join, sep } from 'node:path';

const DAY_MS = 86400 * 1000;
export const COLD_THRESHOLD = 15000;
/** 每天每台机器最多上报的明细行 / 会话行（与服务端 DETAIL_LIMITS 对齐）。 */
export const MAX_DETAIL_ROWS = 600;
export const MAX_SESSION_ROWS = 400;
export const MODEL_RE = /^[A-Za-z0-9._:@/-]{1,128}$/;
/** 身份（子代理类型）允许的字符，与服务端 AGENT_RE 对齐。 */
export const AGENT_RE = /^[A-Za-z0-9._:-]{1,64}$/;
const PRICE_URL = 'https://models.dev/api.json';
const PRICE_TTL_MS = DAY_MS;

const GENERIC_DIRS = new Set(['main', 'master', 'trunk', 'src', 'repo', 'app', 'dev', 'development', 'project', 'code', 'workspace']);

/**
 * cwd → 项目名：末级目录；在 worktree 里时取所属仓库的名字；末级目录是 main / src 这类通用名时带上上一级；
 * Claude 桌面端的临时工作区、~/.claude 内部目录与系统临时目录各并成一项。
 * @param {string} cwd
 * @returns {string}
 */
export function projectName(cwd) {
  if (typeof cwd !== 'string' || !cwd) return '';
  const parts = cwd.split(/[\\/]+/).filter(Boolean);
  if (!parts.length) return '';
  if (parts.includes('scratch-workspaces')) return '(scratch)';
  // <repo>/.worktrees/<x>、<repo>/.claude/worktrees/<x> → repo
  const wt = parts.findIndex((p, i) => (p === '.worktrees' || (p === 'worktrees' && parts[i - 1] === '.claude')));
  let root = parts;
  if (wt > 0) root = parts.slice(0, wt - (parts[wt] === 'worktrees' ? 1 : 0));
  else if (parts.includes('.claude')) return '(.claude)';
  else if (parts.some((p) => /^(temp|tmp)$/i.test(p))) return '(临时目录)';
  let name = root.at(-1) || parts.at(-1);
  if (wt <= 0 && root.length >= 2 && /-(wt|worktrees)$/.test(root.at(-2))) name = root.at(-2).replace(/-(wt|worktrees)$/, '');
  else if (root.length >= 2 && GENERIC_DIRS.has(name.toLowerCase()) && !/^[A-Za-z]:$/.test(root.at(-2))) name = `${root.at(-2)}/${name}`;
  // eslint-disable-next-line no-control-regex
  return name.replace(/[\u0000-\u001f\u007f]/g, '').slice(0, 64);
}

/** 默认只有这些前缀的项目名原样上传。 */
export const DEFAULT_SHOW_PROJECTS = ['fushi'];

/**
 * 不在白名单里的项目名换成代号。空名与 (scratch) 这类归并桶不是真名，原样保留。
 * @param {string} name
 * @param {string[]} show  原样显示的项目名前缀（不分大小写）
 * @returns {string}
 */
export function maskProject(name, show = DEFAULT_SHOW_PROJECTS) {
  if (!name || name.startsWith('(')) return name;
  const lower = name.toLowerCase();
  if (show.some((p) => p && lower.startsWith(p.toLowerCase()))) return name;
  return `项目 #${createHash('sha256').update(lower).digest('hex').slice(0, 4)}`;
}

/** @param {string} dir @param {number} sinceMs @returns {Generator<{path: string, birth: number}>} */
function* jsonlFiles(dir, sinceMs) {
  let entries;
  try {
    entries = readdirSync(dir, { withFileTypes: true });
  } catch {
    return;
  }
  for (const e of entries) {
    const p = join(dir, e.name);
    if (e.isDirectory()) yield* jsonlFiles(p, sinceMs);
    else if (e.name.endsWith('.jsonl')) {
      const st = statSync(p);
      if (st.mtimeMs >= sinceMs) yield { path: p, birth: st.birthtimeMs || st.mtimeMs };
    }
  }
}

/**
 * @typedef {{key: string, at: number, model: string, input: number, output: number, cacheRead: number,
 *   cacheWrite: number, cacheWrite1h: number, ttl: number, compactedBefore: boolean}} Call
 * @typedef {{harness: string, sid: string, project: string, sub: boolean, agent: string, calls: Call[]}} Lane
 */

/**
 * 子代理文件的身份：读同名 .meta.json 的 agentType；workflow 目录下（或 meta 标了 inWorkflowRun）的加 wf: 前缀。
 * @param {string} path  agent-*.jsonl 的路径
 * @returns {string}
 */
export function subagentIdentity(path) {
  const parts = path.split(/[\\/]+/);
  let wf = parts.includes('workflows');
  let type = 'unknown';
  try {
    const meta = JSON.parse(readFileSync(path.replace(/\.jsonl$/, '.meta.json'), 'utf8'));
    if (typeof meta.agentType === 'string' && AGENT_RE.test(meta.agentType)) type = meta.agentType;
    if (meta.inWorkflowRun === true) wf = true;
  } catch {
    // 老版本没有 meta 文件：类型未知。
  }
  const id = wf ? `wf:${type}` : type;
  return AGENT_RE.test(id) ? id : 'unknown';
}

/**
 * 解析一个 Claude Code 会话文件。同一次 API 响应（message.id + requestId）会因流式落盘写多行，取 output 最大的一条。
 * @param {string} path
 * @returns {Lane | null}
 */
export function parseClaudeFile(path) {
  const subFile = path.split(sep).includes('subagents');
  /** @type {Map<string, Call & {sub: boolean}>} */
  const calls = new Map();
  let sid = '';
  let cwd = '';
  let compacted = false;
  let ttl = 0;
  for (const line of readFileSync(path, 'utf8').split('\n')) {
    const hasUsage = line.includes('"usage"');
    if (!hasUsage && !line.includes('compact_boundary')) continue;
    let d;
    try {
      d = JSON.parse(line);
    } catch {
      continue;
    }
    if (d.type === 'system' && d.subtype === 'compact_boundary') {
      compacted = true;
      continue;
    }
    const m = d.message;
    const u = m && m.usage;
    if (d.type !== 'assistant' || !u || !m.id || typeof m.model !== 'string' || !MODEL_RE.test(m.model)) continue;
    const at = Date.parse(d.timestamp || '');
    if (!Number.isFinite(at)) continue;
    if (!sid && typeof d.sessionId === 'string') sid = d.sessionId;
    if (!cwd && typeof d.cwd === 'string') cwd = d.cwd;
    const cw = u.cache_creation_input_tokens || 0;
    const cw1h = Math.min(cw, u.cache_creation?.ephemeral_1h_input_tokens || 0);
    if (cw1h > 0) ttl = 3600;
    else if (cw > 0) ttl = 300;
    const key = `${m.id}|${d.requestId}`;
    const rec = {
      key, at, model: m.model,
      input: u.input_tokens || 0,
      output: u.output_tokens || 0,
      cacheRead: u.cache_read_input_tokens || 0,
      cacheWrite: cw,
      cacheWrite1h: cw1h,
      ttl,
      compactedBefore: compacted,
      sub: subFile || d.isSidechain === true,
    };
    compacted = false;
    const prev = calls.get(key);
    if (!prev) calls.set(key, rec);
    else if (rec.output >= prev.output) calls.set(key, { ...rec, at: prev.at, compactedBefore: prev.compactedBefore });
  }
  if (!calls.size) return null;
  const list = [...calls.values()];
  return {
    harness: 'claude',
    sid: (sid || basename(path, '.jsonl')).slice(0, 12),
    project: projectName(cwd),
    sub: subFile || list.every((c) => c.sub),
    agent: subFile ? subagentIdentity(path) : 'unknown',
    calls: list,
  };
}

/**
 * 解析一个 Codex rollout 文件。优先用 token_usage_record（按 response_id 去重）；老版本只有 token_count 时用它的 last_token_usage。
 * @param {string} path
 * @returns {Lane | null}
 */
export function parseCodexFile(path) {
  /** @type {Call[]} */
  const calls = [];
  const seen = new Set();
  let sid = '';
  let cwd = '';
  let sub = false;
  let agent = 'subagent';
  let model = '';
  let compacted = false;
  let hasRecords = false;
  let lastTotal = -1;
  const push = (key, at, u) => {
    const cr = u.cached_input_tokens || 0;
    const cw = u.cache_write_input_tokens || 0;
    calls.push({
      key, at, model: model || 'unknown',
      input: Math.max((u.input_tokens || 0) - cr - cw, 0),
      output: u.output_tokens || 0,
      cacheRead: cr, cacheWrite: cw, cacheWrite1h: 0, ttl: 300,
      compactedBefore: compacted,
    });
    compacted = false;
  };
  for (const line of readFileSync(path, 'utf8').split('\n')) {
    if (!/"(token_count|token_usage_record|turn_context|session_meta|compacted|context_compacted)"/.test(line)) continue;
    let d;
    try {
      d = JSON.parse(line);
    } catch {
      continue;
    }
    const p = d.payload || {};
    if (d.type === 'session_meta') {
      if (p.parent_thread_id || p.source?.subagent || p.thread_source === 'subagent') sub = true;
      // 子代理算进发起它的会话：session_id / parent_thread_id 是父会话，id 是子代理自己的线程。
      if (!sid) sid = String((sub && (p.session_id || p.parent_thread_id)) || p.id || p.session_id || '');
      if (!cwd && typeof p.cwd === 'string') cwd = p.cwd;
      // agent_path 是具体任务名（每次不同），不当身份；只认 role。
      const role = p.source?.subagent?.thread_spawn?.agent_role || p.agent_role || p.agent_type;
      if (typeof role === 'string' && AGENT_RE.test(role) && role !== 'main') agent = role;
      continue;
    }
    if (d.type === 'turn_context') {
      if (typeof p.model === 'string' && MODEL_RE.test(p.model)) model = p.model;
      if (!cwd && typeof p.cwd === 'string') cwd = p.cwd;
      continue;
    }
    if (d.type === 'compacted' || p.type === 'context_compacted') {
      compacted = true;
      continue;
    }
    const at = Date.parse(d.timestamp || '');
    if (!Number.isFinite(at)) continue;
    if (d.type === 'token_usage_record' && p.usage) {
      if (!hasRecords) {
        // 同一文件里 record 与 token_count 是同一批请求的两种写法，见到 record 后只认它。
        hasRecords = true;
        calls.length = 0;
      }
      const key = `codex|${p.response_id || `${sid}:${calls.length}`}`;
      if (seen.has(key)) continue;
      seen.add(key);
      push(key, at, p.usage);
    } else if (!hasRecords && d.type === 'event_msg' && p.type === 'token_count' && p.info?.last_token_usage) {
      const total = p.info.total_token_usage?.total_tokens ?? -2;
      if (total === lastTotal) continue;
      lastTotal = total;
      push(`codex|${sid}:${calls.length}:${at}`, at, p.info.last_token_usage);
    }
  }
  if (!calls.length) return null;
  return { harness: 'codex', sid: (sid || basename(path, '.jsonl')).slice(0, 12), project: projectName(cwd), sub, agent, calls };
}

const emptyRow = () => ({
  requests: 0, input: 0, output: 0, cacheRead: 0, cacheWrite: 0, cacheWrite1h: 0,
  coldN: 0, coldIdle: 0, coldCompact: 0, coldModel: 0, coldOther: 0,
});
const COLD_FIELD = { idle: 'coldIdle', compact: 'coldCompact', model: 'coldModel', other: 'coldOther' };

/**
 * 汇总最近 days 天的明细。
 * @param {{claude?: string, codex?: string}} dirs
 * @param {number} days
 * @param {number} now
 * @param {{showProjects?: string[]}} [opts]
 * @returns {{day: string, rows: object[], sessions: object[]}[]}
 */
export function aggregateDetail(dirs, days, now = Date.now(), { showProjects = DEFAULT_SHOW_PROJECTS } = {}) {
  const firstDay = new Date(now - days * DAY_MS).toISOString().slice(0, 10);
  const sinceMs = Date.parse(`${firstDay}T00:00:00Z`);
  const files = [];
  if (dirs.claude) for (const f of jsonlFiles(dirs.claude, sinceMs)) files.push({ ...f, parse: parseClaudeFile });
  if (dirs.codex) for (const f of jsonlFiles(dirs.codex, sinceMs)) files.push({ ...f, parse: parseCodexFile });
  // fork / 续接会把父会话的行原样抄进新文件：按创建时间从早到晚处理，先见到的文件算数，后面的重复行只推进状态。
  files.sort((a, b) => a.birth - b.birth);
  const counted = new Set();
  /** @type {Map<string, Map<string, any>>} */
  const rowsByDay = new Map();
  /** @type {Map<string, Map<string, any>>} */
  const sessByDay = new Map();
  for (const f of files) {
    let lane;
    try {
      lane = f.parse(f.path);
    } catch {
      continue;
    }
    if (!lane) continue;
    lane.project = maskProject(lane.project, showProjects);
    let lastAt = 0;
    let lastCtx = 0;
    let lastTtl = 0;
    let lastModel = '';
    for (const c of lane.calls) {
      const rebuild = lane.harness === 'codex' ? (c.cacheWrite || c.input) : c.cacheWrite;
      let cause = '';
      if (rebuild > COLD_THRESHOLD && c.cacheRead * 2 < lastCtx + 1) {
        if (!lastAt) cause = 'start';
        else if (c.compactedBefore) cause = 'compact';
        else if (lastModel && c.model && lastModel !== c.model) cause = 'model';
        else if ((c.at - lastAt) / 1000 > (lastTtl || 300)) cause = 'idle';
        else cause = 'other';
      }
      lastAt = c.at;
      lastTtl = c.ttl;
      lastModel = c.model;
      lastCtx = lane.harness === 'codex'
        ? Math.max(c.input + c.cacheRead + c.cacheWrite, c.cacheRead + c.cacheWrite)
        : c.input + c.cacheWrite + c.cacheRead;
      if (counted.has(c.key)) continue;
      counted.add(c.key);
      const day = new Date(c.at).toISOString().slice(0, 10);
      if (day < firstDay) continue;
      const sub = lane.sub || c.sub === true;
      const kind = sub ? 'sub' : 'main';
      // 主会话文件里夹的 isSidechain 行（老版本的子任务）不知道类型。
      const agent = !sub ? 'main' : lane.sub ? lane.agent : 'unknown';
      let rows = rowsByDay.get(day);
      if (!rows) rowsByDay.set(day, (rows = new Map()));
      const rk = `${lane.harness}|${c.model}|${lane.project}|${agent}`;
      let r = rows.get(rk);
      if (!r) rows.set(rk, (r = { harness: lane.harness, model: c.model, project: lane.project, kind, agent, ...emptyRow() }));
      let sess = sessByDay.get(day);
      if (!sess) sessByDay.set(day, (sess = new Map()));
      // 会话行按模型与身份分开：混用几个模型时费用各按各的单价算；子代理按类型分开，页面才能看出每个会话里谁花的。
      const sk = `${lane.harness}|${lane.sid}|${c.model}|${agent}`;
      let s = sess.get(sk);
      if (!s) {
        sess.set(sk, (s = {
          sid: lane.sid, harness: lane.harness, project: lane.project, model: c.model, agent,
          requests: 0, mainN: 0, mainCtx: 0, input: 0, output: 0, cacheRead: 0, cacheWrite: 0, cacheWrite1h: 0,
          coldN: 0, coldTokens: 0, causes: new Map(),
        }));
      }
      for (const t of [r, s]) {
        t.requests += 1;
        t.input += c.input;
        t.output += c.output;
        t.cacheRead += c.cacheRead;
        t.cacheWrite += c.cacheWrite;
        t.cacheWrite1h += c.cacheWrite1h;
      }
      if (!sub) {
        s.mainN += 1;
        s.mainCtx += c.input + c.cacheWrite + c.cacheRead;
      }
      if (cause && cause !== 'start') {
        r.coldN += 1;
        r[COLD_FIELD[cause]] += rebuild;
        s.coldN += 1;
        s.coldTokens += rebuild;
        s.causes.set(cause, (s.causes.get(cause) || 0) + rebuild);
      }
    }
  }
  const top = (m) => [...m.entries()].sort((a, b) => b[1] - a[1])[0]?.[0] || '';
  const out = [];
  for (const day of [...rowsByDay.keys()].sort((a, b) => a.localeCompare(b))) {
    let rows = [...rowsByDay.get(day).values()];
    if (rows.length > MAX_DETAIL_ROWS) {
      // 行数超限：留新计算最多的，其余按 harness × 模型 × 身份并到项目「(其它)」。
      const fresh = (r) => r.input + r.cacheWrite + r.output;
      rows.sort((a, b) => fresh(b) - fresh(a));
      const keep = rows.slice(0, MAX_DETAIL_ROWS - 100);
      const folded = new Map();
      for (const r of rows.slice(MAX_DETAIL_ROWS - 100)) {
        const k = `${r.harness}|${r.model}|${r.agent}`;
        let t = folded.get(k);
        if (!t) folded.set(k, (t = { harness: r.harness, model: r.model, project: '(其它)', kind: r.kind, agent: r.agent, ...emptyRow() }));
        for (const f of Object.keys(emptyRow())) t[f] += r[f];
      }
      rows = [...keep, ...[...folded.values()].slice(0, 100)];
    }
    // 超限时留用量最大的（输出按 5 倍、缓存读按一成折算，和计费比例接近）。
    const weight = (s) => s.input + s.cacheWrite + s.output * 5 + s.cacheRead * 0.1;
    const sessions = [...sessByDay.get(day).values()].map(({ causes, ...s }) => ({ ...s, coldCause: top(causes) }))
      .sort((a, b) => weight(b) - weight(a)).slice(0, MAX_SESSION_ROWS);
    out.push({ day, rows, sessions });
  }
  return out;
}

// ---- 模型单价（models.dev，USD / 百万 token）----

const FIRST_PARTY = new Set(['anthropic', 'openai', 'google', 'xai', 'deepseek', 'moonshotai', 'zhipuai', 'alibaba']);
const CLOUD = new Set(['amazon-bedrock', 'google-vertex', 'google-vertex-anthropic', 'azure', 'azure-cognitive-services']);
const SUFFIXES = ['-tiered-xhigh', '-tiered-high', '-tiered-medium', '-tiered-low', '-tiered', '-customtools', '-xhigh', '-high',
  '-medium', '-low', '-minimal', '-thinking', '-fast', '-latest', '-preview', '-experimental', '-exp'];

/**
 * models.dev 的 api.json → 模型 id（小写）→ 单价。同一 id 多家都有时官方优先。
 * @param {any} api
 * @returns {Map<string, {in: number, out: number, cw: number, cr: number, rank: number}>}
 */
export function buildPriceIndex(api) {
  const index = new Map();
  const put = (id, p) => {
    const cur = index.get(id);
    if (!cur || p.rank < cur.rank) index.set(id, p);
  };
  for (const [pid, provider] of Object.entries(api || {})) {
    const base = FIRST_PARTY.has(pid) ? 0 : CLOUD.has(pid) ? 2 : 3;
    for (const [mid, m] of Object.entries(provider?.models || {})) {
      const c = m?.cost;
      if (!c || !(c.input >= 0) || !(c.output >= 0)) continue;
      const explicit = c.cache_read !== undefined && c.cache_write !== undefined;
      const p = {
        in: c.input, out: c.output,
        cw: c.cache_write >= 0 ? c.cache_write : c.input,
        cr: c.cache_read >= 0 ? c.cache_read : c.input,
        rank: base + (explicit ? 0 : 0.5),
      };
      const id = mid.toLowerCase();
      put(id, p);
      if (id.includes('/')) put(id.slice(id.lastIndexOf('/') + 1), { ...p, rank: p.rank + 2 });
    }
  }
  return index;
}

/**
 * 日志里的模型名 → 可能的价目 id（从精确到宽松）。
 * @param {string} model
 * @returns {string[]}
 */
export function modelCandidates(model) {
  const out = [];
  const add = (s) => {
    if (s && !out.includes(s)) out.push(s);
  };
  let s = model.toLowerCase().trim();
  add(s);
  s = s.replace(/\[[^\]]*\]$/, '');
  add(s);
  if (s.includes('/')) s = s.slice(s.lastIndexOf('/') + 1);
  s = s.replace(/^(us|eu|apac|global|au|jp)\./, '').replace(/^anthropic\./, '');
  s = s.replace(/[:@][^:@]*$/, '');
  add(s);
  s = s.replace(/-v\d+$/, '');
  add(s);
  s = s.replace(/-(\d{4}-\d{2}-\d{2}|\d{8}|\d{2}-\d{4})$/, '');
  add(s);
  for (let changed = true; changed;) {
    changed = false;
    for (const suf of SUFFIXES) {
      if (s.endsWith(suf)) {
        s = s.slice(0, -suf.length);
        add(s);
        changed = true;
      }
    }
  }
  for (const c of [...out]) {
    if (!c.startsWith('claude-')) continue;
    add(c.replace(/-(\d+)-(\d+)$/, '-$1.$2'));
    add(c.replace(/-(\d+)\.(\d+)$/, '-$1-$2'));
  }
  return out;
}

/**
 * @param {Map<string, any>} index
 * @param {string[]} models
 * @returns {{model: string, in: number, out: number, cw: number, cr: number}[]}
 */
export function resolvePrices(index, models) {
  const out = [];
  for (const model of models) {
    for (const c of modelCandidates(model)) {
      const p = index.get(c);
      if (p) {
        out.push({ model, in: p.in, out: p.out, cw: p.cw, cr: p.cr });
        break;
      }
    }
  }
  return out;
}

/**
 * 取价目索引：~/.fushi/models-dev.json 缓存一天，过期重拉；拉不到就用旧缓存，都没有返回 null（这次不传单价）。
 * @param {string} cacheDir
 * @param {number} now
 * @returns {Promise<Map<string, any> | null>}
 */
export async function loadPriceIndex(cacheDir = join(homedir(), '.fushi'), now = Date.now()) {
  const file = join(cacheDir, 'models-dev.json');
  let cached = null;
  if (existsSync(file)) {
    try {
      if (now - statSync(file).mtimeMs < PRICE_TTL_MS) return buildPriceIndex(JSON.parse(readFileSync(file, 'utf8')));
      cached = JSON.parse(readFileSync(file, 'utf8'));
    } catch {
      cached = null;
    }
  }
  try {
    const res = await fetch(PRICE_URL, { signal: AbortSignal.timeout(20000) });
    if (!res.ok) throw new Error(`HTTP ${res.status}`);
    const text = await res.text();
    const api = JSON.parse(text);
    mkdirSync(dirname(file), { recursive: true });
    writeFileSync(file, text);
    return buildPriceIndex(api);
  } catch (e) {
    console.error(`models.dev 价目拉取失败：${String(e.message || e)}`);
    return cached ? buildPriceIndex(cached) : null;
  }
}
