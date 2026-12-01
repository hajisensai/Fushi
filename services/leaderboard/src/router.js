// 声明式路由的形状与匹配（与具体路由无关）。路由表本身在 routes.js，分发器在 worker.js。
//
// 一条路由 = 匹配条件 + 它的全部属性：限流档、边缘缓存、凭据类型（credentials.js 的键）、允许的角色
// （roles.js）、读体上限、处理函数。分发器按「匹配 → 限流 → Origin 校验 → 读体 → 鉴权 → 角色 → 缓存 →
// 处理函数」统一执行；处理函数里不再自选限流器、不再自己解析凭据（凭据绑在资源上的几种除外，见
// credentials.js 的 enforcedBy: 'handler'）。

/**
 * @typedef {'read' | 'auth' | 'account' | 'none'} LimiterKind
 *   read 读接口按 IP；auth 未鉴权写入口按 IP；account 签名写接口按设备钥匙 id；none 不过 binding 限流。
 * @typedef {'edge' | 'self' | 'none'} CacheKind
 *   edge 匿名请求进边缘缓存一分钟（键是规范化 URL）；self 处理函数自己管缓存（R2 出图）；none 不缓存。
 * @typedef {string | RegExp | {prefix: string}} PathSpec
 * @typedef {{
 *   request: Request, env: any, url: URL, now: number, ctx: any, ip: string,
 *   params: string[], bytes: Uint8Array | null, account: any,
 *   auth: (bytes: Uint8Array, opts?: object) => Promise<any>,
 * }} RouteContext
 * @typedef {{
 *   method: string | readonly string[],
 *   path: PathSpec,
 *   limiter: LimiterKind,
 *   cache: CacheKind,
 *   auth: string,
 *   roles?: readonly string[],
 *   body?: number,
 *   origin?: boolean,
 *   doc: string,
 *   handler: (c: RouteContext) => Promise<Response> | Response,
 * }} Route
 */

/** 任意方法。 */
export const ANY = '*';

/**
 * @param {Route} route
 * @param {string} method
 * @returns {boolean}
 */
function methodMatches(route, method) {
  const m = route.method;
  if (m === ANY) return true;
  return Array.isArray(m) ? m.includes(method) : m === method;
}

/**
 * 路径匹配；命中返回捕获组（不含整体匹配），不中为 null。
 * @param {PathSpec} spec
 * @param {string} path
 * @returns {string[] | null}
 */
export function matchPath(spec, path) {
  if (typeof spec === 'string') return spec === path ? [] : null;
  if (spec instanceof RegExp) {
    const m = spec.exec(path);
    return m ? m.slice(1) : null;
  }
  return path.startsWith(spec.prefix) ? [path.slice(spec.prefix.length)] : null;
}

/**
 * 表里第一条方法与路径都匹配的路由。
 * @param {readonly Route[]} routes
 * @param {string} method
 * @param {string} path
 * @returns {{route: Route, params: string[]} | null}
 */
export function findRoute(routes, method, path) {
  for (const route of routes) {
    if (!methodMatches(route, method)) continue;
    const params = matchPath(route.path, path);
    if (params) return { route, params };
  }
  return null;
}

/**
 * 某角色的会话 / 签名能不能走这条请求（只看角色，不看凭据本身）。
 * @param {readonly Route[]} routes
 * @param {string} role
 * @param {string} method
 * @param {string} path
 * @returns {boolean}
 */
export function routeAllowedFor(routes, role, method, path) {
  const hit = findRoute(routes, method, path);
  if (!hit) return false;
  return !hit.route.roles || hit.route.roles.includes(role);
}

/**
 * @param {PathSpec} spec
 * @returns {string}
 */
function describePath(spec) {
  if (typeof spec === 'string') return spec;
  if (spec instanceof RegExp) return spec.source.replace(/^\^/, '').replace(/\$$/, '').replace(/\\\//g, '/');
  return `${spec.prefix}**`;
}

/**
 * 路由表的文本文档（一行一条）：方法、路径、限流、缓存、凭据、角色、说明。
 * @param {readonly Route[]} routes
 * @returns {string}
 */
export function describeRoutes(routes) {
  return routes.map((r) => {
    const method = r.method === ANY ? 'ANY' : [r.method].flat().join('|');
    const roles = r.roles ? ` roles=${r.roles.join('|')}` : '';
    return `${method.padEnd(7)} ${describePath(r.path)}  [limiter=${r.limiter} cache=${r.cache} auth=${r.auth}${roles}]  ${r.doc}`;
  }).join('\n');
}
