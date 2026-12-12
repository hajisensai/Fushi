import { describe, expect, it } from 'vitest';
import { call, makeEnv } from './harness.js';

const NOW = Date.UTC(2026, 11, 10, 12);

describe('GET /v1/ip', () => {
  it('回显 IPv4 来源地址，不缓存', async () => {
    const r = await call(makeEnv(), 'GET', '/v1/ip', { now: NOW, headers: { 'CF-Connecting-IP': '203.0.113.7' } });
    expect(r.status).toBe(200);
    expect(r.data).toEqual({ ip: '203.0.113.7', family: 4 });
    expect(r.res.headers.get('Cache-Control')).toBe('no-store');
  });

  it('IPv6 原样回显完整地址（不按 /64 聚合）', async () => {
    const r = await call(makeEnv(), 'GET', '/v1/ip', { now: NOW, headers: { 'CF-Connecting-IP': '2001:db8:1:2::abcd' } });
    expect(r.status).toBe(200);
    expect(r.data).toEqual({ ip: '2001:db8:1:2::abcd', family: 6 });
  });

  it('不经 Cloudflare（没有来源头）时 503', async () => {
    const r = await call(makeEnv(), 'GET', '/v1/ip', { now: NOW });
    expect(r.status).toBe(503);
    expect(r.data.error).toBe('ip_unavailable');
  });

  it('不碰 D1 / R2（不落库）', async () => {
    const env = makeEnv();
    let touched = 0;
    const db = env.DB;
    const media = env.MEDIA;
    env.DB = new Proxy(db, { get: (o, k) => { touched++; return Reflect.get(o, k); } });
    env.MEDIA = new Proxy(media, { get: (o, k) => { touched++; return Reflect.get(o, k); } });
    const r = await call(env, 'GET', '/v1/ip', { now: NOW, headers: { 'CF-Connecting-IP': '198.51.100.1' } });
    expect(r.status).toBe(200);
    expect(touched).toBe(0);
  });
});
