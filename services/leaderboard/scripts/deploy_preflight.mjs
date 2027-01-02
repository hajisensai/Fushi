#!/usr/bin/env node
// 部署前置门：挡住「把线上静默退回旧版」和「迁移文件改名后重跑」（BUG-6430）。
//
// 为什么需要它：2026-12-22 为了一行 CORS 从旧的部署分支发版，把 12-15 / 12-16 已上线的安装统计读量优化、
// 捐赠内容接口一并退掉，测试、迁移、健康检查全绿，直到 D1 日读额度告警才发现。
//
// 两项都过才放行：
//   ① 迁移：线上 d1_migrations 里的每个文件名都要在要部署的目录里。缺 = 这个版本比线上旧，或已上线的迁移被改了名
//      （D1 按文件名记账，改名后会当新迁移重跑，ADD COLUMN 直接失败）。
//   ② 提交：线上部署消息里的提交必须是要部署的提交的祖先（或同一个），否则线上有这个版本没有的改动。
// 有意回滚时设 ALLOW_REGRESS=true：照样列出问题，但不拦。读不到线上状态一律当不通过。
//
// 用法：node scripts/deploy_preflight.mjs <要部署的提交完整 SHA>（配置与迁移固定取本脚本所在的服务目录）
// 环境：wrangler 的凭据、GITHUB_REPOSITORY、GITHUB_TOKEN（只读 compare API）、ALLOW_REGRESS（可选）。
// 退出码：0 = 放行；1 = 拒绝。

import { spawnSync } from 'node:child_process';
import { readdirSync } from 'node:fs';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { enableEnvProxy, envFetch, wranglerProxyEnv } from './env_proxy.mjs';

const DATABASE = 'fushi-leaderboard';
const CONFIG = fileURLToPath(new URL('../wrangler.toml', import.meta.url));
const MIGRATIONS = new URL('../migrations/', import.meta.url);
const WRANGLER = fileURLToPath(new URL('../node_modules/wrangler/bin/wrangler.js', import.meta.url));

/**
 * 线上已应用、但要部署的目录里没有的迁移。
 * @param {string[]} applied
 * @param {string[]} files
 * @returns {string[]}
 */
export function missingMigrations(applied, files) {
  const have = new Set(files);
  return applied.filter((name) => !have.has(name));
}

/**
 * 部署消息（`deploy <sha> …`）里的提交；认不出 → null。
 * @param {unknown} message
 * @returns {string|null}
 */
export function deployedCommit(message) {
  return /^deploy ([0-9a-f]{10,40})\b/.exec(typeof message === 'string' ? message : '')?.[1] ?? null;
}

/**
 * 汇总拒绝原因（空 = 放行）。
 * @param {{applied: string[], files: string[], message: unknown, compareStatus: string|null}} state
 *   compareStatus：GitHub compare `线上提交...目标提交` 的 status；null = 查不到
 * @returns {string[]}
 */
export function regressions({ applied, files, message, compareStatus }) {
  const problems = [];
  if (applied.length === 0) problems.push('读到的线上迁移记录为空，无法核对');
  const missing = missingMigrations(applied, files);
  if (missing.length > 0) {
    problems.push(`线上已应用的迁移不在要部署的版本里（版本比线上旧，或迁移文件被改名）：${missing.join(', ')}`);
  }
  const live = deployedCommit(message);
  if (!live) {
    problems.push(`认不出线上部署的提交（部署消息：${JSON.stringify(message ?? null)}）`);
  } else if (compareStatus !== 'ahead' && compareStatus !== 'identical') {
    problems.push(`要部署的版本不含线上提交 ${live}（compare：${compareStatus ?? '查不到'}），部署会退掉线上已有的改动`);
  }
  return problems;
}

/**
 * 跑本目录锁定的 wrangler，取 stdout 里的 JSON（前面可能有提示行）。
 * @param {string[]} args
 * @returns {any}
 */
function wranglerJson(args) {
  const res = spawnSync(process.execPath, [WRANGLER, ...args], {
    env: wranglerProxyEnv(process.env),
    encoding: 'utf8',
    maxBuffer: 16 * 1024 * 1024,
  });
  if (res.error) throw res.error;
  if (res.status !== 0) throw new Error(`wrangler ${args.slice(0, 2).join(' ')} 失败：${res.stderr.slice(-500)}`);
  const at = res.stdout.search(/^[[{]/m);
  if (at < 0) throw new Error(`wrangler ${args.slice(0, 2).join(' ')} 没有返回 JSON`);
  return JSON.parse(res.stdout.slice(at));
}

/**
 * @param {string} base
 * @param {string} head
 * @returns {Promise<string|null>}
 */
async function compareCommits(base, head) {
  const { GITHUB_REPOSITORY: repo, GITHUB_TOKEN: token } = process.env;
  if (!repo) throw new Error('缺 GITHUB_REPOSITORY');
  const res = await envFetch()(`https://api.github.com/repos/${repo}/compare/${base}...${head}?per_page=1`, {
    headers: { Accept: 'application/vnd.github+json', ...(token ? { Authorization: `Bearer ${token}` } : {}) },
  });
  return res.ok ? (await res.json()).status : null;
}

/** @param {string[]} argv @returns {Promise<number>} */
async function main(argv) {
  const target = argv[2];
  if (!/^[0-9a-f]{40}$/.test(target ?? '')) {
    console.error('usage: node deploy_preflight.mjs <40 位提交 SHA>');
    return 1;
  }
  const [{ results }] = wranglerJson(['d1', 'execute', DATABASE, '--remote', '--json', '--config', CONFIG,
    '--command', 'SELECT name FROM d1_migrations ORDER BY id']);
  const message = wranglerJson(['deployments', 'status', '--json', '--config', CONFIG]).annotations?.['workers/message'];
  const live = deployedCommit(message);
  const problems = regressions({
    applied: results.map((/** @type {{name: string}} */ r) => r.name),
    files: readdirSync(MIGRATIONS),
    message,
    compareStatus: live ? await compareCommits(live, target) : null,
  });
  if (problems.length === 0) {
    console.log(`preflight ok：${target.slice(0, 12)} 包含线上提交 ${live} 与全部已应用迁移`);
    return 0;
  }
  const allow = process.env.ALLOW_REGRESS === 'true';
  for (const p of problems) console.log(`::${allow ? 'warning' : 'error'}::${p}`);
  if (!allow) console.log('先把线上的改动合进要部署的版本；确实要回滚就勾 allow_regress 重跑。');
  return allow ? 0 : 1;
}

if (import.meta.url === pathToFileURL(process.argv[1] ?? '').href) {
  try {
    enableEnvProxy();
    process.exitCode = await main(process.argv);
  } catch (e) {
    console.log(`::error::部署前置核对失败：${e instanceof Error ? e.message : String(e)}`);
    process.exitCode = 1;
  }
}
