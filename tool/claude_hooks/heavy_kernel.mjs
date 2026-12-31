// Optional local compilation for a trusted installation. Evaluate only
// the installer's sources, never a build artifact from the guest. Building
// is explicit and separate from PreToolUse, which has a short deadline.
import { spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { existsSync, mkdirSync, readFileSync, renameSync, rmSync, writeFileSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('../../', import.meta.url));
const app = path.join(root, 'fushi');
const built = path.join(app, '.dart_tool');
// heavy.dart itself is compiled further (heavy_client.mjs): it waits for minutes, this one answers and ends.
const allowed = new Set(['heavy_projects']);

// Like schedSourceFiles, follow imports relative to tool/, plus the
// installation's resolved package graph and Dart SDK. A missing dependency,
// a source edit or a corrupted/partial build always selects the source.
export function sourceKey(script, dart) {
  const hash = createHash('sha256');
  const add = (f) => {
    const bytes = readFileSync(f);
    hash.update(JSON.stringify([f, bytes.length])).update(bytes);
    return bytes;
  };
  add(path.join(path.dirname(script), '../../.dart_tool/package_config.json'));
  add(path.join(path.dirname(dart), '../version'));
  const work = [script];
  const seen = new Set();
  while (work.length) {
    const file = work.pop();
    if (seen.has(file)) continue;
    seen.add(file);
    const src = add(file).toString('utf8');
    for (const [, uri] of src.matchAll(/^\s*(?:import|export|part)\s+['"]([^'"]+)['"]/gm)) {
      if (!uri.includes(':')) work.push(path.resolve(path.dirname(file), uri));
    }
  }
  return hash.digest('hex');
}

const checksum = (file) => createHash('sha256').update(readFileSync(file)).digest('hex');

function paths(name) {
  if (!allowed.has(name)) throw new Error('unknown heavy entry');
  const source = path.join(app, 'tool', name + '.dart');
  const kernel = path.join(built, 'agent-' + name + '.dill');
  return { source, kernel, stamp: kernel + '.json' };
}

export function installedEntry(name, dart) {
  const { source, kernel, stamp } = paths(name);
  try {
    if (existsSync(stamp)) {
      const saved = JSON.parse(readFileSync(stamp, 'utf8'));
      if (saved.sources === sourceKey(source, dart) && saved.kernel === checksum(kernel)) return kernel;
    }
  } catch { /* missing, stale or concurrently replaced */ }
  return source;
}

export function prepareEntries(dart) {
  mkdirSync(built, { recursive: true });
  for (const name of allowed) {
    const { source, kernel, stamp } = paths(name);
    if (installedEntry(name, dart) === kernel) continue;
    const sources = sourceKey(source, dart);
    const temp = kernel + '.' + process.pid + '.tmp';
    const meta = temp + '.json';
    try {
      const result = spawnSync(dart, ['compile', 'kernel', '--no-embed-sources', '-o', temp, source],
        { cwd: app, stdio: 'inherit', shell: false, windowsHide: true });
      if (result.status !== 0 || sources !== sourceKey(source, dart)) {
        throw new Error('could not build a current ' + name + ' kernel');
      }
      writeFileSync(meta, JSON.stringify({ sources, kernel: checksum(temp) }), { flag: 'wx' });
      renameSync(temp, kernel);
      renameSync(meta, stamp);
    } finally {
      rmSync(temp, { force: true });
      rmSync(meta, { force: true });
    }
  }
}
