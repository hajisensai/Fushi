// 互联「网络检测」的出口 IP 回显（App：fushi/lib/src/sync/interconnect_network_probe.dart 的 probeInterconnectPublicIp）。
//
// 只做一件事：把 Cloudflare 给的来源地址（CF-Connecting-IP）原样回给请求方，让 App 知道自己的公网出口
// IPv4 / IPv6 是什么、是否与本机网卡上的地址一致（判断「在不在 NAT / 运营商大内网后面」）。
// 本服务不落库、不自己写日志、不进边缘缓存（结果随请求方变）：处理函数里没有任何 D1 / R2 / console 调用，
// 限流走 READ_LIMITER binding（按 IP 计数，不占 D1）。但 wrangler.toml 开着 Workers Logs（[observability]），
// 托管平台会像记录任何请求一样记下调用方 IP 与请求元数据，所以对外不能说「不收集」。
//
// 客户端分别「只解析 A」「只解析 AAAA」后直连同一个主机名（TLS SNI 仍是 rank.fushi.moe），所以不需要
// 额外的 v4-only / v6-only 主机名；Cloudflare 代理的自定义域名默认同时有 A 与 AAAA。

import { HttpError, json } from './util.js';

const NO_STORE = Object.freeze({ 'Cache-Control': 'no-store' });

/**
 * 来源地址 → `{ ip, family }`；拿不到（不经 Cloudflare 的本地调试）时 503。
 * @param {Request} request
 * @returns {Response}
 */
export function echoClientIp(request) {
  const ip = (request.headers.get('CF-Connecting-IP') || '').trim();
  if (!ip) throw new HttpError(503, 'ip_unavailable');
  return json({ ip, family: ip.includes(':') ? 6 : 4 }, 200, NO_STORE);
}
