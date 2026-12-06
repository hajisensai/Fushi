// 路由表（src/routes.js）的结构不变量：每条路由都声明了限流档、缓存策略、凭据类型与说明；凭据类型都在
// credentials.js 登记了执行方与失败语义；分发器执行的凭据都有实现；角色都是已知角色。新增接口漏了任一项就红。
import { readFileSync, readdirSync } from 'node:fs';
import { describe, expect, it } from 'vitest';
import { ANY, describeRoutes, findRoute } from '../src/router.js';
import { AUTH_RESOLVERS, ROUTES } from '../src/routes.js';
import { CREDENTIALS, checkRouteCredentials } from '../src/credentials.js';
import { ACCOUNT_ROLES } from '../src/roles.js';
import { BASE, call, makeEnv, nextIp, registerUser } from './harness.js';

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
      // 默认拒绝：要求角色的凭据 ⇔ 声明了非空 roles。
      const needs = CREDENTIALS[r.auth].requiresRoles === true;
      expect([where, needs, Array.isArray(r.roles) && r.roles.length > 0]).toEqual([where, needs, needs]);
      // 开发者接口一律走要求角色的凭据，不和普通签名混用（兜底 404 条目除外：auth none）。
      if (String(r.path.prefix ?? r.path).replace(/^\^/, '').replace(/\\\//g, '/').startsWith('/v1/dev/') && r.auth !== 'none') {
        expect([where, r.auth]).toEqual([where, 'developerSignature']);
      }
    }
  });

  it('加载时拒绝：要求角色的凭据漏写 roles / 不要求角色的凭据带 roles 都直接抛错', () => {
    const base = { method: 'GET', path: '/x', limiter: 'read', cache: 'none', doc: 'x', handler: () => null };
    expect(() => checkRouteCredentials([{ ...base, auth: 'devSession' }])).toThrow(/requires non-empty roles/);
    expect(() => checkRouteCredentials([{ ...base, auth: 'devSession', roles: [] }])).toThrow(/requires non-empty roles/);
    expect(() => checkRouteCredentials([{ ...base, auth: 'developerSignature' }])).toThrow(/requires non-empty roles/);
    expect(() => checkRouteCredentials([{ ...base, auth: 'signature', roles: ['dev'] }])).toThrow(/does not take roles/);
    expect(() => checkRouteCredentials([{ ...base, auth: 'nope' }])).toThrow(/unknown auth/);
    expect(checkRouteCredentials([{ ...base, auth: 'devSession', roles: ['dev'] }])).toHaveLength(1);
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

  it('每种分发器执行的凭据：失败请求回的 (状态码, 错误码) 都在登记的 failures 里', async () => {
    const env = makeEnv();
    const user = await registerUser(env, 'plain');
    const bearer = (t) => ({ Authorization: `Bearer ${t}` });
    const badSig = { 'X-Fushi-Account': 'nobody', 'X-Fushi-Time': 'x', 'X-Fushi-Sig': 'x' };
    const form = { 'Content-Type': 'application/x-www-form-urlencoded', Origin: BASE };
    /** 凭据 → 若干失败请求 [method, path, opts]（opts 可带 env 覆盖、签名者）。 */
    const SAMPLES = {
      signature: [['GET', '/v1/me', {}], ['GET', '/v1/me', { headers: badSig }]],
      developerSignature: [['GET', '/v1/dev/feedback', {}], ['GET', '/v1/dev/feedback', { as: user }]],
      signatureOptional: [['GET', '/v1/rank', { headers: badSig }]],
      signatureIfPresent: [['POST', '/v1/feedback', { headers: badSig, body: {} }]],
      ciToken: [['GET', '/v1/ci/feedback/pending', {}],
        ['GET', '/v1/ci/feedback/pending', { env: { FEEDBACK_CI_TOKEN: 't' }, headers: bearer('wrong') }]],
      usageToken: [['POST', '/v1/ci/usage', { body: {} }],
        ['POST', '/v1/ci/usage', { env: { USAGE_UPLOAD_TOKEN: 't' }, headers: bearer('wrong'), body: {} }]],
      decisionKey: [['GET', '/v1/decisions', {}], ['GET', '/v1/decisions', { headers: bearer('fdk_nope') }]],
      feedbackKey: [['GET', '/v1/agent/feedback', {}], ['GET', '/v1/agent/feedback', { headers: bearer('ffk_nope') }]],
      basicAdmin: [['GET', '/admin/api/x', {}], ['GET', '/admin/api/x', { env: { ADMIN_USER: '' } }]],
      devSession: [['GET', '/dev/feedback.json', {}], ['POST', '/dev/keys', { headers: form }],
        ['POST', '/dev/keys', { headers: { ...form, Origin: 'https://evil.example' } }]],
    };
    const dispatched = Object.keys(CREDENTIALS).filter((k) => CREDENTIALS[k].enforcedBy === 'dispatcher').sort();
    expect(Object.keys(SAMPLES).sort()).toEqual(dispatched);
    for (const [kind, samples] of Object.entries(SAMPLES)) {
      for (const [method, path, opts] of samples) {
        expect([kind, path, findRoute(ROUTES, method, path).route.auth]).toEqual([kind, path, kind]);
        const e = opts.env ? { ...env, ...opts.env } : env;
        const signer = opts.as ? { key: opts.as.key, account: opts.as.id } : {};
        const res = await call(e, method, path, {
          ...signer, body: opts.body, headers: { 'CF-Connecting-IP': nextIp(), ...(opts.headers || {}) },
        });
        const got = [res.status, res.data?.error];
        const ok = CREDENTIALS[kind].failures.some(([s, c]) => s === got[0] && c === got[1]);
        expect([kind, method, path, got, ok]).toEqual([kind, method, path, got, true]);
      }
    }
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

describe('角色判据只在 roles.js', () => {
  it('src/ 里 roles.js 以外的代码不手写角色字面量判断（用 isDeveloper / canViewFeedback / *_ROLES）', () => {
    const dir = new URL('../src/', import.meta.url);
    const bad = [];
    for (const f of readdirSync(dir).filter((n) => n.endsWith('.js') && n !== 'roles.js')) {
      const lines = readFileSync(new URL(f, dir), 'utf8').split('\n');
      lines.forEach((line, i) => {
        // 只管账户角色（role）；反馈消息作者 / 上传者的 'dev' 是另一个取值域。
        const code = line.replace(/\/\/.*$/, '');
        if (/^\s*\*/.test(code)) return;
        if (/\brole\s*[!=]==|\brole\s*=\s*'(dev|triage|user)'|'(dev|triage|user)'\s*[!=]==\s*\w*\.?role\b/.test(code)) bad.push(`${f}:${i + 1}`);
      });
    }
    expect(bad).toEqual([]);
  });
});
