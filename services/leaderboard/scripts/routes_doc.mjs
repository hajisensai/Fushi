#!/usr/bin/env node
// 打印 Worker 的接口一览（由 src/routes.js 的路由表生成，一条一行：方法、路径、限流 / 缓存 / 凭据 / 角色、说明）。
// 用法：node services/leaderboard/scripts/routes_doc.mjs
//
// 路由表经 email.js 间接 import 了 Workers 内建模块 `cloudflare:sockets`，裸 node 里没有：先注册一个解析钩子，
// 把它指到测试用的替身（只打印文档，不会真的连 SMTP）。

import { register } from 'node:module';

const stub = new URL('../test/stubs/cloudflare-sockets.js', import.meta.url).href;
const hooks = `export async function resolve(specifier, context, next) {
  if (specifier === 'cloudflare:sockets') return { url: ${JSON.stringify(stub)}, shortCircuit: true };
  return next(specifier, context);
}`;
register(`data:text/javascript,${encodeURIComponent(hooks)}`);

const { describeRoutes } = await import('../src/router.js');
const { ROUTES } = await import('../src/routes.js');
console.log(describeRoutes(ROUTES));
