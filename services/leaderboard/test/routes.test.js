// 路由表（src/routes.js）的结构不变量：每条路由都声明了限流档、缓存策略、凭据类型与说明；凭据类型都在
// credentials.js 登记了执行方与失败语义；分发器执行的凭据都有实现；角色都是已知角色。新增接口漏了任一项就红。
import { describe, expect, it } from 'vitest';
import { ANY, describeRoutes, findRoute } from '../src/router.js';
import { AUTH_RESOLVERS, ROUTES } from '../src/routes.js';
import { CREDENTIALS } from '../src/credentials.js';
import { ACCOUNT_ROLES } from '../src/roles.js';

const LIMITERS = ['read', 'auth', 'account', 'none'];
const CACHES = ['edge', 'self', 'none'];
const METHODS = ['GET', 'POST', 'PUT', 'PATCH', 'DELETE'];

describe('路由表', () => {
  it('每条路由都声明 limiter / cache / auth / doc / handler，取值都在登记表里', () => {
    expect(ROUTES.length).toBeGreaterThan(50);
    for (const r of ROUTES) {
      const where = `${[r.method].flat().join('|')} ${String(r.path.prefix ?? r.path)}`;
      expect([where, LIMITERS.includes(r.limiter)]).toEqual([where, true]);
      expect([where, CACHES.includes(r.cache)]).toEqual([where, true]);
      expect([where, Object.hasOwn(CREDENTIALS, r.auth)]).toEqual([where, true]);
      expect([where, typeof r.doc === 'string' && r.doc.length > 0]).toEqual([where, true]);
      expect([where, typeof r.handler]).toEqual([where, 'function']);
      const methods = r.method === ANY ? [] : [r.method].flat();
      for (const m of methods) expect([where, METHODS.includes(m)]).toEqual([where, true]);
      for (const role of r.roles ?? []) expect([where, ACCOUNT_ROLES.includes(role)]).toEqual([where, true]);
      // 边缘缓存只给 GET；带角色的路由必须有能给出账户的凭据。
      if (r.cache === 'edge') expect([where, r.method]).toEqual([where, 'GET']);
      if (r.roles) expect([where, CREDENTIALS[r.auth].enforcedBy]).toEqual([where, 'dispatcher']);
    }
  });

  it('凭据登记表：每种都写了失败语义；分发器执行的都有实现，处理函数执行的都没有', () => {
    for (const [kind, cred] of Object.entries(CREDENTIALS)) {
      expect([kind, ['none', 'dispatcher', 'handler'].includes(cred.enforcedBy)]).toEqual([kind, true]);
      if (cred.enforcedBy !== 'none') expect([kind, cred.failures.length > 0]).toEqual([kind, true]);
      for (const [status, code] of cred.failures) {
        expect([kind, status >= 400 && status < 600, /^[a-z_]+$/.test(code)]).toEqual([kind, true, true]);
      }
      expect([kind, Object.hasOwn(AUTH_RESOLVERS, kind)]).toEqual([kind, cred.enforcedBy === 'dispatcher']);
    }
    for (const kind of Object.keys(AUTH_RESOLVERS)) expect([kind, Object.hasOwn(CREDENTIALS, kind)]).toEqual([kind, true]);
  });

  it('兜底：任意方法、任意路径都能命中一条路由（没有表外的隐式 404）', () => {
    for (const m of [...METHODS, 'HEAD', 'OPTIONS']) {
      for (const p of ['/', '/nope', '/v1/feedback/x/y/z', '/dev/zzz', '/v1/ci/feedback/zzz', '/admin/api/x']) {
        expect([m, p, findRoute(ROUTES, m, p) !== null]).toEqual([m, p, true]);
      }
    }
  });

  it('接口文档由路由表生成（一条一行）', () => {
    const doc = describeRoutes(ROUTES).split('\n');
    expect(doc.length).toBe(ROUTES.length);
    expect(doc.some((l) => l.includes('/v1/feedback') && l.includes('auth=signatureIfPresent'))).toBe(true);
  });
});
