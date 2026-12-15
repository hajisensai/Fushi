// 旧实现（2026-12 前）：installStats 每个指标一条 SQL 聚合，一次重算约扫 60–75 万行。只作测试里的参照，
// 用来证明新实现（每表只读一次、JS 里聚合）对任意数据的输出逐字节相同。勿在生产代码里引用。
import {
  INSTALL_LIMITS, INSTALL_STATS_SHAPE, PING_CHANNELS, PING_PLATFORMS, RETENTION_WINDOWS, VERSION_TRACKS,
  versionIncludes, versionsByTrack, versionTrack,
} from '../src/installs.js';
import { utcDateKey } from '../src/util.js';

const DAY_MS = 24 * 3600 * 1000;
const VERSION_PARTS_RE = /^(\d+)\.(\d+)\.(\d+)(?:-(beta|debug)\.(\d+))?$/;

function addDays(day, n) {
  return utcDateKey(Date.parse(`${day}T00:00:00Z`) + n * DAY_MS);
}

function countBy(rows, key) {
  return rows.map((r) => ({ key: r[key], n: r.n }));
}

export async function legacyInstallStats(env, now) {
  const today = utcDateKey(now);
  const since = (days) => utcDateKey(now - (days - 1) * DAY_MS);
  const distinct = async (days, verified) => (await env.DB.prepare(
    'SELECT COUNT(DISTINCT install_id) AS n FROM install_days WHERE day >= ?1 AND verified = ?2',
  ).bind(since(days), verified).first()).n;
  const platformCols = PING_PLATFORMS.map((p) => `SUM(platform = '${p}' AND verified = 1) AS ${p}`).join(', ');
  const daily = (await env.DB.prepare(
    `SELECT day, SUM(verified = 1) AS n, SUM(verified = 0) AS unverified, ${platformCols} FROM install_days
     WHERE day >= ?1 GROUP BY day ORDER BY day DESC`,
  ).bind(since(INSTALL_LIMITS.dailyRows)).all()).results;
  const fresh = (await env.DB.prepare(
    `SELECT strftime('%Y-%m-%d', first_seen / 1000, 'unixepoch') AS day, COUNT(*) AS n FROM installs
     WHERE first_seen >= ?1 AND verified = 1 GROUP BY day`,
  ).bind(Date.parse(`${since(INSTALL_LIMITS.dailyRows)}T00:00:00Z`)).all()).results;
  const newByDay = Object.fromEntries(fresh.map((r) => [r.day, r.n]));
  const activeSince = now - 30 * DAY_MS;
  const dist = async (col, limit) => countBy((await env.DB.prepare(
    `SELECT ${col}, COUNT(*) AS n FROM installs WHERE last_seen >= ?1 AND verified = 1
     GROUP BY ${col} ORDER BY n DESC, ${col} LIMIT ${limit}`,
  ).bind(activeSince).all()).results, col);
  const distByPlatform = async (col) => (await env.DB.prepare(
    `SELECT platform, ${col} AS value, COUNT(*) AS n FROM installs WHERE last_seen >= ?1 AND verified = 1
     GROUP BY platform, ${col} ORDER BY n DESC, platform, ${col} LIMIT ${INSTALL_LIMITS.topDimension}`,
  ).bind(activeSince).all()).results.map((r) => ({ platform: r.platform, value: r.value, n: r.n }));
  const totalOf = async (verified) => (await env.DB.prepare(
    'SELECT COUNT(*) AS n FROM installs WHERE verified = ?1',
  ).bind(verified).first()).n;
  const todayRow = daily.find((r) => r.day === today);
  return {
    shape: INSTALL_STATS_SHAPE,
    today,
    dau: todayRow?.n ?? 0,
    wau: await distinct(7, 1),
    mau: await distinct(30, 1),
    total: await totalOf(1),
    unverified: {
      dau: todayRow?.unverified ?? 0,
      wau: await distinct(7, 0),
      mau: await distinct(30, 0),
      total: await totalOf(0),
    },
    daily: daily.map((r) => ({
      day: r.day,
      n: r.n ?? 0,
      unverified: r.unverified ?? 0,
      fresh: newByDay[r.day] ?? 0,
      platforms: Object.fromEntries(PING_PLATFORMS.map((p) => [p, r[p] ?? 0])),
    })),
    platforms: await dist('platform', PING_PLATFORMS.length),
    channels: await dist('channel', PING_CHANNELS.length),
    versions: versionsByTrack((await env.DB.prepare(
      `SELECT version, COUNT(*) AS n FROM installs WHERE last_seen >= ?1 AND verified = 1
       GROUP BY version ORDER BY n DESC, version`,
    ).bind(activeSince).all()).results),
    countries: await dist('country', INSTALL_LIMITS.topCountries),
    locales: await dist('locale', INSTALL_LIMITS.topLocales),
    archs: await distByPlatform('arch'),
    osVersions: await distByPlatform('os_version'),
    sources: await distByPlatform('source'),
    retention: await legacyRetention(env, now),
    adoption: await legacyAdoption(env, now),
    countryTrend: await legacyCountryTrend(env, now),
  };
}

async function legacyRetention(env, now) {
  const today = utcDateKey(now);
  const since = Date.parse(`${addDays(today, -(INSTALL_LIMITS.retentionCohorts - 1))}T00:00:00Z`);
  const exists = (w) => `SUM(EXISTS (SELECT 1 FROM install_days d WHERE d.install_id = c.install_id
      AND d.verified = 1 AND d.day BETWEEN date(c.day, '+${w.from} day') AND date(c.day, '+${w.to} day'))) AS ${w.key}`;
  const rows = (await env.DB.prepare(
    `SELECT c.day, COUNT(*) AS n, ${RETENTION_WINDOWS.map(exists).join(', ')}
     FROM (SELECT install_id, strftime('%Y-%m-%d', first_seen / 1000, 'unixepoch') AS day
           FROM installs WHERE verified = 1 AND first_seen >= ?1) c
     GROUP BY c.day ORDER BY c.day DESC`,
  ).bind(since).all()).results;
  const first = (await env.DB.prepare('SELECT MIN(day) AS day FROM install_days WHERE verified = 1').first())?.day;
  return rows.map((r) => ({
    day: r.day,
    n: r.n,
    seeded: r.day === first,
    ...Object.fromEntries(RETENTION_WINDOWS.map((w) => [w.key, addDays(r.day, w.to) < today ? r[w.key] : null])),
  }));
}

function compareVersions(a, b) {
  const strip = (v) => String(v || '').trim().replace(/\+.*$/, '');
  const pa = VERSION_PARTS_RE.exec(strip(a));
  const pb = VERSION_PARTS_RE.exec(strip(b));
  if (!pa || !pb) return strip(a) < strip(b) ? -1 : strip(a) > strip(b) ? 1 : 0;
  for (const i of [1, 2, 3, 5]) {
    const d = Number(pa[i] ?? -1) - Number(pb[i] ?? -1);
    if (d) return d;
  }
  return 0;
}

async function legacyAdoption(env, now) {
  const versions = (await env.DB.prepare(
    `SELECT version, MIN(day) AS first_day FROM install_days WHERE verified = 1
     GROUP BY version HAVING MAX(day) >= ?1`,
  ).bind(utcDateKey(now - 29 * DAY_MS)).all()).results;
  const active = (await env.DB.prepare(
    'SELECT version FROM installs WHERE verified = 1 AND last_seen >= ?1',
  ).bind(now - 7 * DAY_MS).all()).results;
  const strip = (v) => String(v || '').trim().replace(/\+.*$/, '');
  return VERSION_TRACKS.filter((t) => t !== null).map((track) => {
    const peers = active.filter((a) => versionTrack(a.version) === track);
    const rows = versions
      .filter((v) => versionTrack(v.version) === track)
      .sort((a, b) => compareVersions(b.version, a.version))
      .slice(0, INSTALL_LIMITS.adoptionVersionsPerTrack)
      .map((v) => ({
        version: v.version,
        firstDay: v.first_day,
        reached: peers.filter((a) => versionIncludes(a.version, v.version) === true).length,
        exact: peers.filter((a) => strip(a.version) === strip(v.version)).length,
      }));
    return { track, peers: peers.length, rows };
  }).filter((g) => g.rows.length > 0);
}

async function legacyCountryTrend(env, now) {
  const since = utcDateKey(now - (INSTALL_LIMITS.dailyRows - 1) * DAY_MS);
  const top = (await env.DB.prepare(
    `SELECT country, COUNT(*) AS n FROM install_days WHERE verified = 1 AND day >= ?1
     GROUP BY country ORDER BY n DESC, country LIMIT ?2`,
  ).bind(since, INSTALL_LIMITS.trendCountries).all()).results.map((r) => r.country);
  const cells = (await env.DB.prepare(
    `SELECT day, country, COUNT(*) AS n FROM install_days WHERE verified = 1 AND day >= ?1
     GROUP BY day, country`,
  ).bind(since).all()).results;
  const days = new Map();
  for (const c of cells) {
    if (!days.has(c.day)) days.set(c.day, { day: c.day, counts: top.map(() => 0), other: 0 });
    const row = days.get(c.day);
    const i = top.indexOf(c.country);
    if (i >= 0) row.counts[i] += c.n;
    else row.other += c.n;
  }
  return { countries: top, days: [...days.values()].sort((a, b) => (a.day < b.day ? 1 : -1)) };
}
