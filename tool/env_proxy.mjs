// Node 命令行脚本的统一入口：让脚本默认就走环境里的代理（HTTPS_PROXY / HTTP_PROXY / ALL_PROXY / NO_PROXY）。
//
// Node 自带 fetch 默认不读这些变量，要进程启动时带 `--use-env-proxy`（或 NODE_USE_ENV_PROXY=1）才读。
// 所以入口用 runCli：环境里有代理、而本进程启动时没开，就用同样的参数带上该开关重启一次自己。
// 代理本身（CONNECT 隧道、鉴权、NO_PROXY 匹配、重定向）全由 Node 实现，这里只做 Node 与 wrangler
// 都不做的那一步——把变量规整成两边都认的样子：
//   - 小写优先于大写，空白当没设；
//   - ALL_PROXY 补全没设的那一种（只认 http / https；常见的 HTTPS_PROXY=http://… + ALL_PROXY=socks5://…
//     里 socks 那条忽略）；
//   - 省略协议的 host:port 补 http://；
//   - 地址写错或用了 socks 直接报错（文案抹掉 user:pass），不悄悄改成直连。
// 没设代理时什么都不做，行为与直接跑 main 相同。
//
// tool/install_claude_usage_upload.ps1 会把它和上传脚本一起复制到 ~/.fushi：不要 import 别的仓库文件。

import { spawn } from 'node:child_process';
import { realpathSync } from 'node:fs';
import { constants } from 'node:os';
import { fileURLToPath } from 'node:url';

const NODE_SWITCH = '--use-env-proxy';
const PROXY_NAMES = ['http_proxy', 'https_proxy', 'no_proxy'];

/** @param {...(string | undefined)} values @returns {string} 第一个非空白值；都没有为空串。 */
function firstNonBlank(...values) {
  return values.map((v) => (v ?? '').trim()).find((v) => v !== '') ?? '';
}

/**
 * @param {string} raw
 * @returns {URL | null} 空 → null
 */
function parseProxy(raw) {
  if (!raw) return null;
  // 报错不带原始异常：Node 的 Invalid URL 会把含密码的原文放进 error.input。
  const shown = raw.replace(/^([a-z][a-z0-9+.-]*:\/\/)?.*@/i, '$1***@');
  const text = /^[a-z][a-z0-9+.-]*:\/\//i.test(raw) ? raw : `http://${raw}`;
  if (!URL.canParse(text)) throw new Error(`无效的代理地址：${shown}`);
  return new URL(text);
}

/** @param {URL} url */
const isHttpProxy = (url) => url.protocol === 'http:' || url.protocol === 'https:';

/** @param {string} raw @returns {string} */
function httpProxyUrl(raw) {
  const url = parseProxy(raw);
  if (!url) return '';
  if (!isHttpProxy(url)) {
    throw new Error(`不支持 ${url.protocol.slice(0, -1)} 代理：请把 HTTPS_PROXY / HTTP_PROXY 设成 http:// 代理，要直连就清掉它们`);
  }
  return url.href;
}

/**
 * 环境里生效的代理；没设返回 null。
 * @param {Record<string, string | undefined>} env
 * @returns {{http_proxy: string, https_proxy: string, no_proxy: string} | null}
 */
export function resolveProxy(env) {
  const all = parseProxy(firstNonBlank(env.all_proxy, env.ALL_PROXY));
  const fallback = all && isHttpProxy(all) ? all.href : '';
  const http = httpProxyUrl(firstNonBlank(env.http_proxy, env.HTTP_PROXY)) || fallback;
  const https = httpProxyUrl(firstNonBlank(env.https_proxy, env.HTTPS_PROXY)) || fallback;
  if (!http && !https) return null;
  return { http_proxy: http, https_proxy: https, no_proxy: firstNonBlank(env.no_proxy, env.NO_PROXY) };
}

/**
 * 代理变量规整后的环境，给子进程用（Node 与 wrangler 都认）；没设代理时原样返回 env。
 * 大小写两种写法都写同一个值：wrangler 先读小写，别的工具只读其中一种。
 * @param {Record<string, string | undefined>} env
 * @returns {Record<string, string | undefined>}
 */
export function proxiedEnv(env) {
  const proxy = resolveProxy(env);
  if (!proxy) return env;
  // 环境变量名在 Windows 上不分大小写：`{...process.env}` 里可能是任意大小写，先全部去掉再写。
  const next = Object.fromEntries(Object.entries(env).filter(([name]) => !PROXY_NAMES.includes(name.toLowerCase())));
  for (const name of PROXY_NAMES) {
    if (!proxy[name]) continue;
    next[name] = proxy[name];
    next[name.toUpperCase()] = proxy[name];
  }
  return next;
}

/**
 * 要走代理、而本进程还没按规整后的变量开代理时，返回重启自己要用的环境；不用重启返回 null。
 * @param {Record<string, string | undefined>} env
 * @param {string[]} execArgv
 * @returns {Record<string, string | undefined> | null}
 */
export function relaunchEnv(env, execArgv) {
  if (!resolveProxy(env)) return null;
  const next = proxiedEnv(env);
  const same = PROXY_NAMES.flatMap((n) => [n, n.toUpperCase()]).every((n) => (env[n] ?? '') === (next[n] ?? ''));
  return execArgv.includes(NODE_SWITCH) && same ? null : next;
}

/**
 * 带代理开关重启当前脚本，等它结束，返回它的退出码。
 * @param {Record<string, string | undefined>} env
 * @returns {Promise<number>}
 */
function relaunch(env) {
  if (!process.allowedNodeEnvironmentFlags.has(NODE_SWITCH)) {
    throw new Error(`环境里设了代理，但 Node ${process.version} 的 fetch 不支持代理：请升级到 Node 22.21+ 或 24.5+`);
  }
  const execArgv = process.execArgv.filter((a) => a !== NODE_SWITCH);
  const child = spawn(process.execPath, [NODE_SWITCH, ...execArgv, ...process.argv.slice(1)], {
    env, stdio: 'inherit', windowsHide: true,
  });
  // 只发给父进程的终止信号转给真正在干活的子进程，父进程等它退出。
  for (const signal of ['SIGINT', 'SIGTERM', 'SIGHUP']) process.on(signal, () => child.kill(signal));
  return new Promise((resolve, reject) => {
    child.on('error', reject);
    child.on('close', (code, signal) => resolve(code ?? 128 + constants.signals[signal]));
  });
}

/**
 * 脚本入口：moduleUrl 是被直接执行的那个文件时才跑（被 import 时什么都不做）。
 * main 返回数字就当退出码；抛错交给 onError 打印，退出码 1。
 * @param {string} moduleUrl 调用方的 import.meta.url
 * @param {() => unknown} main
 * @param {(error: any) => void} [onError]
 * @returns {Promise<void>}
 */
export async function runCli(moduleUrl, main, onError = (e) => console.error(e?.message ?? e)) {
  if (!process.argv[1] || realpathSync(process.argv[1]) !== realpathSync(fileURLToPath(moduleUrl))) return;
  try {
    const env = relaunchEnv(process.env, process.execArgv);
    const code = env ? await relaunch(env) : await main();
    if (typeof code === 'number') process.exitCode = code;
  } catch (e) {
    onError(e);
    process.exitCode = 1;
  }
}
