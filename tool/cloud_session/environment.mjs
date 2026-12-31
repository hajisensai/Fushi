// SessionStart cannot change the environment of an unrelated later shell.
// heavy_exec.mjs in the installed seed restores only these scheduler settings.
// In particular, never snapshot process.env, source a profile, or change CI.
import { existsSync, readFileSync } from 'node:fs';
import os from 'node:os';
import path from 'node:path';

export const sessionDir = (home) => path.join(home, '.config', 'fushi-cloud');
export const sessionFile = (home) => path.join(sessionDir(home), 'session-env.json');
export const sessionWorkers = (home) => path.join(sessionDir(home), 'workers.local.json');

/** Strip even malformed numbered settings. Only session.mjs --configure consumes them. */
export function clearCloudTokens(env) {
  for (const key of Object.keys(env)) {
    if (/^FUSHI_CLOUD_TOKEN(?:_|$)/i.test(key)) delete env[key];
  }
}

export function bypassSession(env, home) {
  if (env.CI === 'true' || env.DIST_CHECKOUT || env.FUSHI_HEAVY_LEASE) return 'CI, a worker or an existing lease';
  if (env.FUSHI_HEAVY?.toLowerCase() === 'off') return 'FUSHI_HEAVY=off';
  if (env.FUSHI_DIST_CONFIG && env.FUSHI_DIST_CONFIG !== sessionWorkers(home)) return 'a custom FUSHI_DIST_CONFIG';
  return null;
}

const runnerIn = (base) => path.join(base, 'seed', 'tool', 'claude_hooks', 'heavy_exec.mjs');

export function sessionPaths(runner, env) {
  const base = env.FUSHI_CLOUD_BASE;
  const flutter = env.FUSHI_CLOUD_FLUTTER;
  if (!base || !flutter || !path.isAbsolute(base) || !path.isAbsolute(flutter) || runnerIn(base) !== runner) {
    throw new Error('the session hook must be installed from the environment seed');
  }
  return { base, flutter };
}

/** Apply the seed's settings to a fresh shell, leaving unrelated installations alone. */
export function applySessionEnvironment(runner, env = process.env, home = os.homedir()) {
  if (!path.isAbsolute(runner) || runnerIn(path.resolve(runner, '../../../..')) !== runner) return false;
  // A seed may run a command directly even when the scheduler is disabled.
  clearCloudTokens(env);
  if (bypassSession(env, home) || !existsSync(sessionFile(home))) return false;
  let saved;
  try {
    saved = JSON.parse(readFileSync(sessionFile(home), 'utf8'));
  } catch {
    console.error('heavy_exec: cannot read the session environment; run SessionStart again');
    return false;
  }
  const { base, flutter } = saved ?? {};
  if (typeof base !== 'string' || !path.isAbsolute(base) || runnerIn(base) !== runner ||
      typeof flutter !== 'string' || !path.isAbsolute(flutter) || !existsSync(sessionWorkers(home))) return false;
  env.FUSHI_DIST_CONFIG = sessionWorkers(home);
  // Not FUSHI_SCHED_SCOPE: which scheduler a checkout uses follows from its
  // code (fushi/tool/sched/sched_launch.dart schedScope). Set to shared here,
  // it let every branch replace the machine's (BUG-6968).
  env.FUSHI_HEAVY_BUDGET_MB ||= '12288';
  env.FUSHI_CLOUD_BASE = base;
  env.FUSHI_CLOUD_FLUTTER = flutter;
  env.FUSHI_CLOUD_PACKAGES = path.join(base, 'seed', '.dart_tool', 'package_config.json');
  const bin = path.join(base, 'bin');
  const chrome = path.join(bin, 'google-chrome');
  if (existsSync(chrome)) env.CHROME_PATH ||= chrome;
  const cargo = path.join(env.CARGO_HOME || path.join(home, '.cargo'), 'bin');
  env.PATH = [...new Set([path.join(flutter, 'bin'), bin, cargo, ...(env.PATH || '').split(path.delimiter)])]
    .filter(Boolean).join(path.delimiter);
  return true;
}
