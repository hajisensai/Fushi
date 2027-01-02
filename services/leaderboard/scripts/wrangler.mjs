// 本服务脚本共用的 wrangler 调用、报错输出与缺失迁移诊断。
//
// 为什么收成单一实现：
//   - wrangler 3.x 带 `--json` 失败时把错误 JSON 写在 stdout、stderr 为空；只读 stderr 会吐出一句
//     没有任何详情的笼统报错。`formatWranglerError` 始终同时带上 stdout 与 stderr 原文。
//   - `d1` / `d1Write` 撞上缺表 / 缺列（SQLITE_ERROR）时，先查库里的 `d1_migrations` 对照脚本用到的
//     迁移清单（由 `migrations/*.sql` 自动解析，不手写文件名），在报错开头先列出缺哪几条未上线，
//     再附上原始 wrangler 命令与 stdout / stderr 原文。正常路径不额外调 wrangler。

import { spawnSync } from 'node:child_process';
import { existsSync, mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { wranglerProxyEnv } from './env_proxy.mjs';

export const SERVICE_DIR = fileURLToPath(new URL('..', import.meta.url));
export const DATABASE = 'fushi-leaderboard';
export const MIGRATIONS_DIR = join(SERVICE_DIR, 'migrations');

const OUTPUT_LIMIT = 4000;

function toText(value) {
  if (value === undefined || value === null) return '';
  return Buffer.isBuffer(value) ? value.toString('utf8') : String(value);
}

function tailText(text, limit = OUTPUT_LIMIT) {
  if (text.length <= limit) return text;
  return `…（前略 ${text.length - limit} 字符）\n${text.slice(-limit)}`;
}

function trimBlankEdges(text) {
  return text.replace(/^(?:\r?\n)+|(?:\r?\n)+$/g, '');
}

/**
 * 去掉 ANSI 颜色控制符（用于从非 --json 的 stderr 里识别 SQLITE_ERROR，不影响报错里保留原文）。
 * @param {string} text
 * @returns {string}
 */
export function stripAnsi(text) {
  // eslint-disable-next-line no-control-regex
  return String(text ?? '').replace(/\x1b\[[0-9;?]*[A-Za-z]/g, '');
}

/**
 * 本服务目录下装的 wrangler 入口。新 worktree 没有 node_modules（setup_worktree 不装 npm 依赖）：
 * 缺了直接报「先 npm ci」，而不是让 node 吐一段 Cannot find module 被包成「wrangler 失败（1）」。
 */
export function wranglerBin(serviceDir = SERVICE_DIR) {
  const bin = join(serviceDir, 'node_modules', 'wrangler', 'bin', 'wrangler.js');
  if (!existsSync(bin)) {
    throw new Error(`缺 wrangler（${bin} 不存在）：先在 ${serviceDir} 下执行 npm ci 装依赖，再重跑本命令`);
  }
  return bin;
}

/**
 * wrangler 进程非零退出时的错误文案：始终带上 stdout 与 stderr 的原文（两者都不丢）。
 * @param {string[]} args
 * @param {{status?: number|null, signal?: string|null, stdout?: string|Buffer|null, stderr?: string|Buffer|null}} res
 * @returns {string}
 */
export function formatWranglerError(args, res) {
  const cmd = args.slice(0, 3).join(' ');
  const code = res.status ?? res.signal ?? 'unknown';
  const stdout = trimBlankEdges(toText(res.stdout));
  const stderr = trimBlankEdges(toText(res.stderr));
  const parts = [`wrangler ${cmd} 失败（${code}）`];
  if (stdout.trim()) parts.push(`stdout:\n${tailText(stdout)}`);
  if (stderr.trim()) parts.push(`stderr:\n${tailText(stderr)}`);
  if (parts.length === 1) parts.push('（stdout 与 stderr 均为空）');
  return parts.join('\n');
}

const WRANGLER_COMMANDS = Object.freeze({
  'd1 execute': {
    positional: [(v) => /^[A-Za-z0-9_][A-Za-z0-9_.-]*$/.test(v)],
    booleans: new Set(['--remote', '--local', '--json', '--yes']),
    valued: new Set(['--command', '--file', '--config']),
  },
  'r2 object': {
    positional: [
      (v) => v === 'get' || v === 'put' || v === 'delete',
      (v) => v.length > 0 && !v.startsWith('-'),
    ],
    booleans: new Set(['--local', '--remote', '--pipe']),
    valued: new Set(['--file', '--content-type', '--config']),
  },
  'deployments status': {
    positional: [],
    booleans: new Set(['--json']),
    valued: new Set(['--config']),
  },
});

function checkArgString(value, label) {
  if (typeof value !== 'string' || value.length === 0 || value.includes('\0')) {
    throw new Error(`非法的 wrangler 参数（${label}）`);
  }
  return value;
}

/**
 * 校验传给 wrangler 子进程的参数列表（子命令白名单 + 位置参数与选项白名单），防止参数篡改 / flag 注入。
 * @param {string[]} args
 * @returns {string[]}
 */
export function validateWranglerArgs(args) {
  if (!Array.isArray(args) || args.length < 2) {
    throw new Error('wrangler 参数不能为空且至少包含子命令');
  }
  const cmd0 = checkArgString(args[0], '子命令');
  const cmd1 = checkArgString(args[1], '子命令');
  const key = `${cmd0} ${cmd1}`;
  const spec = Object.hasOwn(WRANGLER_COMMANDS, key) ? WRANGLER_COMMANDS[key] : null;
  if (!spec) {
    throw new Error(`不允许的 wrangler 子命令：${key}`);
  }

  /** @type {string[]} */
  const safe = [cmd0, cmd1];
  let i = 2;
  for (let p = 0; p < spec.positional.length; p += 1) {
    const val = checkArgString(args[i], `${key} 位置参数 #${p + 1}`);
    if (!spec.positional[p](val)) {
      throw new Error(`非法的 wrangler 参数（${key} 位置参数 #${p + 1}）：${val}`);
    }
    safe.push(val);
    i += 1;
  }

  while (i < args.length) {
    const flag = checkArgString(args[i], '选项');
    if (spec.booleans.has(flag)) {
      safe.push(flag);
      i += 1;
    } else if (spec.valued.has(flag)) {
      if (i + 1 >= args.length) throw new Error(`wrangler 选项缺少取值：${flag}`);
      const val = checkArgString(args[i + 1], flag);
      safe.push(flag, val);
      i += 2;
    } else {
      throw new Error(`不允许的 wrangler 选项或多余参数：${flag}`);
    }
  }
  return safe;
}

/**
 * 执行本目录锁定的 wrangler；非零退出时抛出的 Error 同时附带 stdout / stderr 原文。
 * @param {string[]} args
 * @param {{binary?: boolean, serviceDir?: string, spawn?: typeof spawnSync, env?: Record<string, string|undefined>}} [opts]
 * @returns {string|Buffer}
 */
export function wrangler(args, { binary = false, serviceDir = SERVICE_DIR, spawn = spawnSync, env = process.env } = {}) {
  const rawArgs = Array.isArray(args) && args.includes('--config')
    ? args
    : (Array.isArray(args) ? [...args, '--config', join(serviceDir, 'wrangler.toml')] : args);
  const fullArgs = validateWranglerArgs(rawArgs);
  const bin = wranglerBin(serviceDir);
  const res = spawn(process.execPath, [bin, ...fullArgs], {
    cwd: serviceDir,
    env: wranglerProxyEnv(env),
    shell: false,
    encoding: binary ? 'buffer' : 'utf8',
    maxBuffer: 64 * 1024 * 1024,
  });
  if (res.error) throw res.error;
  if (res.status !== 0) {
    const err = new Error(formatWranglerError(fullArgs, res));
    err.stdout = toText(res.stdout);
    err.stderr = toText(res.stderr);
    err.status = res.status;
    err.signal = res.signal;
    throw err;
  }
  return res.stdout;
}

/** wrangler 在 JSON 前可能多打一行提示（如检测到代理）：从第一行以 [ 开头处起解析。 */
export function parseWranglerJson(stdout, meter) {
  const text = toText(stdout);
  const at = text.startsWith('[') ? 0 : text.indexOf('\n[') + 1;
  if (at < 0 || text[at] !== '[') {
    const body = trimBlankEdges(text);
    throw new Error(`wrangler 输出不是 JSON：${body ? `\nstdout:\n${tailText(body)}` : '（stdout 为空）'}`);
  }
  return JSON.parse(text.slice(at)).map((r) => {
    if (r.success === false) throw new Error('D1 查询未成功');
    if (meter) {
      if (Number.isSafeInteger(r.meta?.rows_read) && r.meta.rows_read >= 0) meter.rows += r.meta.rows_read;
      else meter.incomplete = true;
    }
    return r.results ?? [];
  });
}

/** 解析对象或数组形式的 wrangler `--json` 输出（deploy_preflight 等命令返回值可能是 `{...}` 或 `[...]`）。 */
export function parseWranglerJsonValue(stdout, args = []) {
  const text = toText(stdout);
  const at = text.search(/^[[{]/m);
  if (at < 0) {
    const label = args.length ? ` ${args.slice(0, 2).join(' ')}` : '';
    const body = trimBlankEdges(text);
    throw new Error(`wrangler${label} 没有返回 JSON${body ? `\nstdout:\n${tailText(body)}` : '（stdout 为空）'}`);
  }
  return JSON.parse(text.slice(at));
}

// ---- 迁移 DDL 解析与缺失迁移诊断 ----

function stripSqlComments(sql) {
  let out = '';
  let i = 0;
  while (i < sql.length) {
    const ch = sql[i];
    const next = sql[i + 1];
    if (ch === "'") {
      out += ch;
      i += 1;
      while (i < sql.length) {
        out += sql[i];
        if (sql[i] === "'") {
          if (sql[i + 1] === "'") {
            out += sql[i + 1];
            i += 2;
            continue;
          }
          i += 1;
          break;
        }
        i += 1;
      }
    } else if (ch === '-' && next === '-') {
      i += 2;
      while (i < sql.length && sql[i] !== '\n') i += 1;
    } else if (ch === '/' && next === '*') {
      i += 2;
      while (i < sql.length && !(sql[i] === '*' && sql[i + 1] === '/')) i += 1;
      i += 2;
      out += ' ';
    } else {
      out += ch;
      i += 1;
    }
  }
  return out;
}

function splitTopLevel(text, sep) {
  const parts = [];
  let start = 0;
  let depth = 0;
  for (let i = 0; i < text.length; i += 1) {
    const ch = text[i];
    if (ch === "'" || ch === '"') {
      i += 1;
      while (i < text.length) {
        if (text[i] === ch) {
          if (text[i + 1] === ch) {
            i += 2;
            continue;
          }
          break;
        }
        i += 1;
      }
    } else if (ch === '(') {
      depth += 1;
    } else if (ch === ')') {
      depth = Math.max(0, depth - 1);
    } else if (ch === sep && depth === 0) {
      parts.push(text.slice(start, i));
      start = i + 1;
    }
  }
  parts.push(text.slice(start));
  return parts;
}

function extractParensBody(text, openIndex) {
  let depth = 0;
  for (let i = openIndex; i < text.length; i += 1) {
    const ch = text[i];
    if (ch === "'" || ch === '"') {
      i += 1;
      while (i < text.length) {
        if (text[i] === ch) {
          if (text[i + 1] === ch) {
            i += 2;
            continue;
          }
          break;
        }
        i += 1;
      }
    } else if (ch === '(') {
      depth += 1;
    } else if (ch === ')') {
      depth -= 1;
      if (depth === 0) return text.slice(openIndex + 1, i);
    }
  }
  return '';
}

function unquoteIdent(raw) {
  return raw.replace(/^["`\[]|["`\]]$/g, '').toLowerCase();
}

const IDENT = '(?:"[^"]+"|`[^`]+`|\\[[^\\]]+\\]|[A-Za-z_][A-Za-z0-9_]*)';
const TABLE_CONSTRAINT_RE = /^(?:PRIMARY|UNIQUE|CHECK|FOREIGN|CONSTRAINT)\b/i;
const CREATE_TABLE_RE = new RegExp(`^CREATE\\s+TABLE\\s+(?:IF\\s+NOT\\s+EXISTS\\s+)?(${IDENT})\\s*\\(`, 'i');
const ALTER_ADD_COL_RE = new RegExp(`^ALTER\\s+TABLE\\s+(${IDENT})\\s+ADD\\s+(?:COLUMN\\s+)?(${IDENT})\\b`, 'i');
const ALTER_DROP_COL_RE = new RegExp(`^ALTER\\s+TABLE\\s+(${IDENT})\\s+DROP\\s+(?:COLUMN\\s+)?(${IDENT})\\b`, 'i');
const ALTER_RENAME_RE = new RegExp(`^ALTER\\s+TABLE\\s+(${IDENT})\\s+RENAME\\s+TO\\s+(${IDENT})\\b`, 'i');
const DROP_TABLE_RE = new RegExp(`^DROP\\s+TABLE\\s+(?:IF\\s+EXISTS\\s+)?(${IDENT})\\b`, 'i');
const COL_DEF_RE = new RegExp(`^(${IDENT})\\b`);

/**
 * 解析 migrations/*.sql（按 wrangler d1 migrations apply 同序），得到每张表与每列首次出现的迁移文件。
 * @param {string} [migrationsDir]
 * @returns {{files: string[], tables: Map<string, string>, columns: Map<string, string>, byColumn: Map<string, Array<{table: string, file: string}>>}}
 */
export function parseMigrations(migrationsDir = MIGRATIONS_DIR) {
  const files = readdirSync(migrationsDir).filter((f) => f.endsWith('.sql')).sort();
  /** @type {Map<string, string>} */
  const tables = new Map();
  /** @type {Map<string, string>} */
  const columns = new Map();
  /** @type {Map<string, {tableFile: string, cols: Map<string, string>}>} */
  const dropped = new Map();

  for (const file of files) {
    const clean = stripSqlComments(readFileSync(join(migrationsDir, file), 'utf8'));
    for (const rawStmt of splitTopLevel(clean, ';')) {
      const stmt = rawStmt.trim();
      if (!stmt) continue;
      let m = CREATE_TABLE_RE.exec(stmt);
      if (m) {
        const table = unquoteIdent(m[1]);
        if (!tables.has(table)) tables.set(table, file);
        const body = extractParensBody(stmt, m[0].length - 1);
        for (const item of splitTopLevel(body, ',')) {
          const def = item.trim();
          if (!def || TABLE_CONSTRAINT_RE.test(def)) continue;
          const cm = COL_DEF_RE.exec(def);
          if (cm) {
            const key = `${table}.${unquoteIdent(cm[1])}`;
            if (!columns.has(key)) columns.set(key, file);
          }
        }
        continue;
      }
      m = ALTER_ADD_COL_RE.exec(stmt);
      if (m) {
        columns.set(`${unquoteIdent(m[1])}.${unquoteIdent(m[2])}`, file);
        continue;
      }
      m = ALTER_DROP_COL_RE.exec(stmt);
      if (m) {
        columns.delete(`${unquoteIdent(m[1])}.${unquoteIdent(m[2])}`);
        continue;
      }
      m = DROP_TABLE_RE.exec(stmt);
      if (m) {
        const table = unquoteIdent(m[1]);
        const prevCols = new Map();
        const prefix = `${table}.`;
        for (const [k, v] of [...columns.entries()]) {
          if (k.startsWith(prefix)) {
            prevCols.set(k.slice(prefix.length), v);
            columns.delete(k);
          }
        }
        if (tables.has(table)) {
          dropped.set(table, { tableFile: tables.get(table), cols: prevCols });
          tables.delete(table);
        }
        continue;
      }
      m = ALTER_RENAME_RE.exec(stmt);
      if (m) {
        const from = unquoteIdent(m[1]);
        const to = unquoteIdent(m[2]);
        const old = dropped.get(to);
        tables.set(to, old?.tableFile ?? tables.get(from) ?? file);
        tables.delete(from);
        const fromPrefix = `${from}.`;
        const moved = [];
        for (const [k, v] of [...columns.entries()]) {
          if (k.startsWith(fromPrefix)) {
            moved.push([k.slice(fromPrefix.length), v]);
            columns.delete(k);
          }
        }
        for (const [col, v] of moved) {
          columns.set(`${to}.${col}`, old?.cols.get(col) ?? v);
        }
        dropped.delete(to);
      }
    }
  }

  /** @type {Map<string, Array<{table: string, file: string}>>} */
  const byColumn = new Map();
  for (const [key, file] of columns.entries()) {
    const dot = key.indexOf('.');
    const table = key.slice(0, dot);
    const col = key.slice(dot + 1);
    if (!byColumn.has(col)) byColumn.set(col, []);
    byColumn.get(col).push({ table, file });
  }
  return { files, tables, columns, byColumn };
}

function orderByCatalog(list, catalog) {
  const rank = new Map(catalog.files.map((f, i) => [f, i]));
  return [...new Set(list)].sort((a, b) => (rank.get(a) ?? Infinity) - (rank.get(b) ?? Infinity));
}

/**
 * 脚本声明的表与列 → 需要已上线的迁移文件名（按 migrations/ 升序去重）。
 * 表或列在 migrations/ 里找不到时立刻报错，防止声明漂移。
 * @param {Record<string, string[]>} schema
 * @param {string|ReturnType<typeof parseMigrations>} [migrationsOrCatalog]
 * @returns {string[]}
 */
export function requiredMigrations(schema, migrationsOrCatalog = MIGRATIONS_DIR) {
  const catalog = typeof migrationsOrCatalog === 'string' ? parseMigrations(migrationsOrCatalog) : migrationsOrCatalog;
  const needed = [];
  for (const [rawTable, cols] of Object.entries(schema)) {
    const table = rawTable.toLowerCase();
    const tf = catalog.tables.get(table);
    if (!tf) throw new Error(`迁移声明里的表不存在：${table}`);
    needed.push(tf);
    for (const rawCol of cols) {
      const col = rawCol.toLowerCase();
      const cf = catalog.columns.get(`${table}.${col}`);
      if (!cf) throw new Error(`迁移声明里的列不存在：${table}.${col}`);
      needed.push(cf);
    }
  }
  return orderByCatalog(needed, catalog);
}

function extractWranglerJsonErrorText(stdout) {
  const s = toText(stdout);
  const at = s.search(/^\{/m);
  if (at < 0) return null;
  try {
    const parsed = JSON.parse(s.slice(at));
    return typeof parsed?.error?.text === 'string' ? parsed.error.text : null;
  } catch {
    return null;
  }
}

/**
 * 从 wrangler 的 stdout / stderr 识别 SQLite 缺表 / 缺列报错。
 * @param {string} stdout
 * @param {string} [stderr]
 * @returns {{kind: 'table', table: string}|{kind: 'column', table?: string, qualifier?: string|null, column: string}|null}
 */
export function parseSchemaError(stdout, stderr = '') {
  const candidates = [
    extractWranglerJsonErrorText(stdout),
    stripAnsi(stdout),
    stripAnsi(stderr),
  ].filter(Boolean);
  for (const text of candidates) {
    let m = /no such table:\s*(?:[A-Za-z_][A-Za-z0-9_]*\.)?["'`\[]?([A-Za-z_][A-Za-z0-9_]*)["'`\]]?/i.exec(text);
    if (m) return { kind: 'table', table: m[1].toLowerCase() };
    m = /table\s+["'`\[]?([A-Za-z_][A-Za-z0-9_]*)["'`\]]?\s+has no column named\s+["'`\[]?([A-Za-z_][A-Za-z0-9_]*)["'`\]]?/i.exec(text);
    if (m) return { kind: 'column', table: m[1].toLowerCase(), column: m[2].toLowerCase() };
    m = /no such column:\s*(?:["'`\[]?([A-Za-z_][A-Za-z0-9_]*)["'`\]]?\.)?["'`\[]?([A-Za-z_][A-Za-z0-9_]*)["'`\]]?/i.exec(text);
    if (m) {
      return {
        kind: 'column',
        qualifier: m[1] ? m[1].toLowerCase() : null,
        column: m[2].toLowerCase(),
      };
    }
  }
  return null;
}

const SQL_KEYWORDS = new Set([
  'where', 'set', 'join', 'left', 'right', 'inner', 'outer', 'cross', 'full',
  'on', 'using', 'order', 'group', 'having', 'limit', 'offset', 'union',
  'intersect', 'except', 'values', 'select', 'as', 'and', 'or', 'when', 'then',
  'else', 'end', 'by', 'asc', 'desc', 'returning',
]);

function extractSqlTables(sql) {
  const clean = stripSqlComments(String(sql ?? ''));
  const tables = new Set();
  const aliases = new Map();
  const re = new RegExp(`\\b(?:FROM|JOIN|UPDATE|INTO)\\s+(${IDENT})(?:\\s+(?:AS\\s+)?(${IDENT}))?`, 'gi');
  let m;
  while ((m = re.exec(clean)) !== null) {
    const table = unquoteIdent(m[1]);
    tables.add(table);
    if (m[2]) {
      const alias = unquoteIdent(m[2]);
      if (!SQL_KEYWORDS.has(alias)) aliases.set(alias, table);
    }
  }
  return { tables, aliases };
}

/**
 * 把 SQLite 缺表 / 缺列报错静态对应到 migrations/*.sql 里定义该表 / 列的迁移文件。
 * @param {NonNullable<ReturnType<typeof parseSchemaError>>} schemaErr
 * @param {string} sql
 * @param {ReturnType<typeof parseMigrations>} catalog
 * @returns {string[]}
 */
export function migrationsForSchemaError(schemaErr, sql, catalog) {
  if (schemaErr.kind === 'table') {
    const file = catalog.tables.get(schemaErr.table);
    return file ? [file] : [];
  }
  const { tables, aliases } = extractSqlTables(sql);
  const resolvedTable = schemaErr.table
    ?? (schemaErr.qualifier
      ? (catalog.tables.has(schemaErr.qualifier) ? schemaErr.qualifier : aliases.get(schemaErr.qualifier))
      : null);
  if (resolvedTable) {
    const file = catalog.columns.get(`${resolvedTable}.${schemaErr.column}`);
    if (file) return [file];
  }
  const hits = [];
  for (const t of tables) {
    const file = catalog.columns.get(`${t}.${schemaErr.column}`);
    if (file) hits.push(file);
  }
  if (hits.length) return orderByCatalog(hits, catalog);
  const any = catalog.byColumn.get(schemaErr.column) ?? [];
  return orderByCatalog(any.map((e) => e.file), catalog);
}

/**
 * D1 查询因缺表 / 缺列失败时，查库里已应用的 `d1_migrations`（不可查时回退静态 DDL 匹配），
 * 给出「缺哪几条未上线」的开头说明。非缺表 / 缺列报错返回 null，不额外调 wrangler。
 * @param {{sql: string, where: string, err: Error & {stdout?: string, stderr?: string},
 *   schema?: Record<string, string[]>, serviceDir?: string, migrationsDir?: string, spawn?: typeof spawnSync}} input
 * @returns {{missing: string[], uninitialized: boolean, appliedKnown: boolean, staticMatches: string[], summary: string}|null}
 */
export function diagnoseMissingMigrations({
  sql, where, err, schema, serviceDir = SERVICE_DIR, migrationsDir = MIGRATIONS_DIR, spawn = spawnSync, env = process.env,
}) {
  const schemaErr = parseSchemaError(err.stdout ?? err.message, err.stderr ?? '');
  if (!schemaErr) return null;
  const catalog = parseMigrations(migrationsDir);
  const staticMatches = migrationsForSchemaError(schemaErr, sql, catalog);
  const needed = orderByCatalog([
    ...(schema ? requiredMigrations(schema, catalog) : []),
    ...staticMatches,
  ], catalog);

  /** @type {Set<string>|null} */
  let applied = null;
  let uninitialized = false;
  try {
    const out = wrangler(
      ['d1', 'execute', DATABASE, where, '--json', '--command', 'SELECT name FROM d1_migrations ORDER BY id'],
      { serviceDir, spawn, env },
    );
    const [rows] = parseWranglerJson(out);
    applied = new Set(rows.map((r) => r.name));
  } catch (probeErr) {
    const pe = parseSchemaError(probeErr.stdout ?? probeErr.message, probeErr.stderr ?? '');
    if (pe?.kind === 'table' && pe.table === 'd1_migrations') {
      applied = new Set();
      uninitialized = true;
    }
  }

  const missing = applied !== null ? needed.filter((f) => !applied.has(f)) : staticMatches;
  const applyHint = `wrangler d1 migrations apply ${DATABASE} ${where}`;
  if (missing.length > 0 && applied !== null) {
    const initNote = uninitialized ? '，d1_migrations 表尚未初始化' : '';
    const summary = `缺少脚本用到的数据库迁移（共 ${missing.length} 条未上线${initNote}）：${missing.join('、')}\n`
      + `请先执行：${applyHint}`;
    return { missing, uninitialized, appliedKnown: true, staticMatches, summary };
  }
  if (missing.length > 0) {
    const summary = `可能缺少数据库迁移（按报错对照 migrations/ 命中，且查询 d1_migrations 失败）：${missing.join('、')}\n`
      + `请先执行：${applyHint}`;
    return { missing, uninitialized: false, appliedKnown: false, staticMatches, summary };
  }
  if (staticMatches.length > 0 && applied !== null) {
    const what = schemaErr.kind === 'table'
      ? `表 ${schemaErr.table}`
      : `列 ${schemaErr.table ?? schemaErr.qualifier ?? '?'}.${schemaErr.column}`;
    const summary = `数据库缺少 ${what}（定义于 ${staticMatches.join('、')}，但 d1_migrations 已记录为已应用，请核对目标库）`;
    return { missing: [], uninitialized: false, appliedKnown: true, staticMatches, summary };
  }
  return null;
}

function enrichSchemaError(err, opts) {
  const diag = diagnoseMissingMigrations({ ...opts, err });
  if (!diag) return err;
  const wrapped = new Error(`${diag.summary}\n${err.message}`);
  wrapped.stdout = err.stdout;
  wrapped.stderr = err.stderr;
  wrapped.status = err.status;
  wrapped.signal = err.signal;
  wrapped.missingMigrations = diag.missing;
  return wrapped;
}

/** 读：--command（远程 --file 走的是导入流程，不回查询行）。 */
export function d1(sql, where, meter, opts = {}) {
  let out;
  try {
    out = wrangler(['d1', 'execute', DATABASE, where, '--json', '--command', sql], opts);
  } catch (err) {
    throw enrichSchemaError(err, { sql, where, ...opts });
  }
  return parseWranglerJson(out, meter);
}

/** 写：--file，长 SQL（总结的十六进制）不受 Windows 命令行长度限制。 */
export function d1Write(sql, where, opts = {}) {
  const dir = mkdtempSync(join(tmpdir(), 'fushi-d1-'));
  try {
    const file = join(dir, 'q.sql');
    writeFileSync(file, sql, 'utf8');
    wrangler(['d1', 'execute', DATABASE, where, '--yes', '--file', file], opts);
  } catch (err) {
    throw enrichSchemaError(err, { sql, where, ...opts });
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}
