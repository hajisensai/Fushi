#!/usr/bin/env node
// Signed results of the full suite's shards (release.yml `tests`, parts 0..8),
// for develop commits. The maintainer's machine has our own machines run a
// shard, reads the raw logs itself and signs what it read; release.yml leaves
// a shard out only when the signature holds against the public key in develop.
// A commit status anybody with write access can write, so the status is only
// the envelope: nothing but the signature counts. docs/agent/ci.md
// 「发包全量的签名分片」.
//
// Both sides take the signed bytes from messageOf(), here and nowhere else.
//
//   node tool/release_shard_sign.mjs keygen [--replace]
//       The maintainer, once, in a terminal of the machine that signs. Makes
//       the key, keeps it there (readable by that user only), prints the
//       public line. Nothing else ever makes, prints or copies a key.
//   ... public        the public line of the key that is there
//   ... ready --public-line=LINE
//       "ready" when LINE, the public key in develop, is that of this machine's
//       key: only then is any shard run for a signature.
//   ... sign --repo=O/N --commit=SHA --shard=I/N --table=ARTIFACT
//            --partition=JSON --timings=FILE --evidence=JSON --public-key=FILE
//       Prints {"context", "description"} of the status to write, or nothing
//       while signing is not turned on (no public key in develop, or not the
//       one of this machine). Refuses what the evidence does not show green.
//   ... claims        (release.yml) found=true when there is something to check
//   ... verify --total=N --tested=DIR --trusted=DIR
//       (release.yml) parts= the matrix without the proven shards, artifact=
//       the timing table they are cut by, units=none when no shard is left.
//       Writes nothing at all unless a shard is proven: the workflow then runs
//       everything. Never fails.
//
// Only node:*, so that it runs from a bare checkout.
import { execFileSync } from 'node:child_process';
import {
  createHash, createPrivateKey, createPublicKey, generateKeyPairSync, sign, verify,
} from 'node:crypto';
import {
  appendFileSync, chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, renameSync,
  rmSync, statSync, writeFileSync,
} from 'node:fs';
import { homedir, tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { pathToFileURL } from 'node:url';

export const VERSION = 'v1';
export const PUBLIC_KEY_FILE = 'tool/release_shard_key.pub';
// The parts of release.yml's tests matrix that are no unit shard, `checks` aside.
const PACKAGE_PARTS = ['packages-largest', 'packages-second', 'packages-rest'];
const CONTEXT = /^release-shards\/(\d{1,3})-of-(\d{1,3})$/;
const DESCRIPTION = /^v1 table=(\d{1,20}) sig=([A-Za-z0-9_-]{86})$/;
const SPKI = Buffer.from('302a300506032b6570032100', 'hex');

const sha256 = (data) => createHash('sha256').update(data).digest('hex');

// ---- what is signed ------------------------------------------------------

/** The signed bytes: ASCII, one `name=value` line each, in this order. */
export function messageOf({ repo, commit, index, total, suites, timings }) {
  const must = (ok, what) => {
    if (!ok) throw new Error(`cannot sign: ${what}`);
  };
  must(/^[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+$/.test(repo), `repository ${repo}`);
  must(/^[0-9a-f]{40}$/.test(commit), `commit ${commit}`);
  must(Number.isInteger(total) && total >= 1 && total <= 999, `total ${total}`);
  must(Number.isInteger(index) && index >= 0 && index < total, `shard ${index}`);
  must(/^[0-9a-f]{64}$/.test(suites), `suites ${suites}`);
  must(/^[0-9a-f]{64}$/.test(timings), `timings ${timings}`);
  return Buffer.from(
    `fushi-release-shard-${VERSION}\nrepo=${repo.toLowerCase()}\ncommit=${commit}\n`
      + `shard=${index}/${total}\nsuites=${suites}\ntimings=${timings}\n`,
    'ascii',
  );
}

/** The digest of the whole partition: every shard's list, so that what the
 * other shards take over is part of it too. */
export function suitesDigest(shards, total) {
  if (!Array.isArray(shards) || shards.length !== total) throw new Error('not that many shards');
  let text = `exclude-tags=golden\nshards=${total}\n`;
  shards.forEach((files, i) => {
    if (!Array.isArray(files) || files.length === 0) throw new Error(`shard ${i} is empty`);
    text += `[${i}]\n`;
    for (const f of files) {
      if (typeof f !== 'string' || !/^test\/[^\n\r\\]+_test\.dart$/.test(f)) {
        throw new Error(`not a suite: ${JSON.stringify(f)}`);
      }
      text += `${f}\n`;
    }
  });
  return sha256(Buffer.from(text, 'utf8'));
}

// ---- keys ----------------------------------------------------------------

export const publicLine = (key) => `ed25519 ${
  (key.type === 'public' ? key : createPublicKey(key)).export({ type: 'spki', format: 'der' }).subarray(SPKI.length).toString('base64')}`;

/** The key of a public key file's text; throws when it is none. */
export function parsePublicKey(text) {
  const m = /^ed25519 ([A-Za-z0-9+/]{43}=)$/.exec(text.trim());
  const raw = m && Buffer.from(m[1], 'base64');
  if (!raw || raw.length !== 32 || raw.toString('base64') !== m[1]) {
    throw new Error(`${PUBLIC_KEY_FILE} is not one "ed25519 <base64>" line`);
  }
  return createPublicKey({ key: Buffer.concat([SPKI, raw]), format: 'der', type: 'spki' });
}

export function keyFile(env = process.env, platform = process.platform) {
  if (env.FUSHI_RELEASE_SHARD_KEY_FILE) return resolve(env.FUSHI_RELEASE_SHARD_KEY_FILE);
  return platform === 'win32'
    ? join(env.LOCALAPPDATA || join(homedir(), 'AppData', 'Local'), 'fushi', 'release-shard-key.pem')
    : join(homedir(), '.config', 'fushi', 'release-shard-key.pem');
}

/** Leaves [path] to the current user alone, before anything secret is in it. */
function lockDown(path) {
  if (process.platform !== 'win32') return chmodSync(path, 0o600);
  const system = join(process.env.SystemRoot || 'C:\\Windows', 'System32');
  const me = execFileSync(join(system, 'whoami.exe'), ['/user', '/fo', 'csv', '/nh'], { encoding: 'utf8' });
  const sid = /"(S-1-[0-9-]+)"/.exec(me)?.[1];
  if (!sid) throw new Error('cannot tell which user this is');
  execFileSync(join(system, 'icacls.exe'), [path, '/inheritance:r', '/grant:r', `*${sid}:F`], { stdio: 'pipe' });
}

export function keygen({ replace = false, env = process.env } = {}) {
  // The key is the maintainer's: no session, no runner and no cloud machine
  // makes it, they could keep a copy.
  for (const name of ['CI', 'GITHUB_ACTIONS', 'CLAUDECODE', 'CLAUDE_CODE_REMOTE', 'CODEX_SANDBOX']) {
    if (env[name]) throw new Error(`run this yourself in a terminal of your own machine (${name} is set)`);
  }
  const path = keyFile(env);
  if (existsSync(path) && !replace) {
    throw new Error(`${path} is there already. "public" prints its public line; --replace makes a new key, and what the old one signed no longer counts.`);
  }
  const dir = dirname(path);
  mkdirSync(dir, { recursive: true, mode: 0o700 });
  for (let d = dir; ; d = dirname(d)) {
    if (existsSync(join(d, '.git'))) throw new Error(`${path} is inside a git checkout`);
    if (dirname(d) === d) break;
  }
  const { privateKey } = generateKeyPairSync('ed25519');
  const fresh = `${path}.new`;
  rmSync(fresh, { force: true });
  try {
    writeFileSync(fresh, '', { flag: 'wx', mode: 0o600 });
    lockDown(fresh);
    writeFileSync(fresh, privateKey.export({ type: 'pkcs8', format: 'pem' }));
    renameSync(fresh, path);
  } finally {
    rmSync(fresh, { force: true });
  }
  return publicLine(privateKey);
}

function readPrivateKey(path) {
  if (process.platform !== 'win32' && (statSync(path).mode & 0o077) !== 0) {
    throw new Error(`${path} can be read by others`);
  }
  const key = createPrivateKey(readFileSync(path));
  if (key.asymmetricKeyType !== 'ed25519') throw new Error(`${path} is no Ed25519 key`);
  return key;
}

// ---- signing -------------------------------------------------------------

/** Why [evidence] does not show the shard green; null when it does. It is what
 * the signer read from the raw logs: {commit: the snapshot that ran, exitCode,
 * ran: tests that ran, passed: the suites that ran whole and green}. */
export function notGreen(evidence, commit, files) {
  if (evidence?.commit !== commit) return `ran ${evidence?.commit}, not ${commit}`;
  if (evidence.exitCode !== 0) return `exit ${evidence.exitCode}`;
  if (!Number.isInteger(evidence.ran) || evidence.ran < files.length) return `${evidence.ran} tests ran`;
  const passed = new Set(Array.isArray(evidence.passed) ? evidence.passed : []);
  const missing = files.filter((f) => !passed.has(f));
  if (missing.length > 0) return `not shown green: ${missing.slice(0, 3).join(', ')}`;
  return passed.size === files.length ? null : 'suites of another shard';
}

/** The status of a green shard. */
export function signShard({ key, repo, commit, index, total, shards, timings, table, evidence }) {
  const suites = suitesDigest(shards, total);
  const message = messageOf({ repo, commit, index, total, suites, timings: sha256(timings) });
  const why = notGreen(evidence, commit, shards[index]);
  if (why) throw new Error(`not signed: ${why}`);
  const description = `${VERSION} table=${table} sig=${sign(null, message, key).toString('base64url')}`;
  if (!DESCRIPTION.test(description)) throw new Error(`cannot sign: table ${table}`);
  return { context: `release-shards/${index}-of-${total}`, description };
}

// ---- checking ------------------------------------------------------------

/** The well-formed claims among [statuses], none of them believed yet. */
export function claimsIn(statuses, total) {
  const out = [];
  for (const s of Array.isArray(statuses) ? statuses : []) {
    const c = CONTEXT.exec(s?.context ?? '');
    const d = DESCRIPTION.exec(s?.description ?? '');
    if (s?.state !== 'success' || !c || !d) continue;
    const index = Number(c[1]);
    if (s.context !== `release-shards/${index}-of-${c[2]}` || index >= Number(c[2])) continue;
    if (total !== undefined && Number(c[2]) !== total) continue;
    const sig = Buffer.from(d[2], 'base64url');
    if (sig.length !== 64 || sig.toString('base64url') !== d[2]) continue;
    out.push({ index, table: d[1], sig });
  }
  return out;
}

/** The shards of [claims] whose signature holds, for one table and partition. */
export function provenShards({ key, repo, commit, total, shards, timings, claims }) {
  const suites = suitesDigest(shards, total);
  const digest = sha256(timings);
  const proven = claims.filter(({ index, sig }) => verify(
    null, messageOf({ repo, commit, index, total, suites, timings: digest }), key, sig,
  ));
  return [...new Set(proven.map((c) => c.index))].sort((a, b) => a - b);
}

const gh = (path, ...more) => JSON.parse(execFileSync('gh', ['api', path, ...more], {
  encoding: 'utf8', maxBuffer: 1 << 28, timeout: 60000, stdio: ['ignore', 'pipe', 'inherit'],
}));

function readClaims(env, total) {
  const pages = gh(`repos/${env.GITHUB_REPOSITORY}/commits/${env.GITHUB_SHA}/statuses?per_page=100`, '--paginate', '--slurp');
  return claimsIn(pages.flat(), total);
}

/** The trusted checkout's key; null: signing is not turned on. */
function trustedKey(root) {
  const file = join(root, PUBLIC_KEY_FILE);
  return existsSync(file) ? parsePublicKey(readFileSync(file, 'utf8')) : null;
}

/** Whether [id] is a timing table a develop run of this repository uploaded:
 * what suite_timings_ci.sh pick asks for. */
function isTable(repo, id) {
  const a = gh(`repos/${repo}/actions/artifacts/${id}`);
  const run = a.workflow_run;
  return a.name === 'suite-timings' && a.expired === false && run?.head_branch === 'develop'
    && run.repository_id !== undefined && run.head_repository_id === run.repository_id;
}

/** How the shards are cut, as [code] (a checkout) cuts the suites of [tested]. */
function partition(code, tested, total, table) {
  const { PATH, HOME, TMPDIR, SystemRoot } = process.env;
  const out = execFileSync('dart', [
    resolve(code, 'fushi/tool/unit_status_ci.dart'), 'partition', `--total=${total}`, `--suite-timings=${table}`,
  ], {
    cwd: resolve(tested, 'fushi'), encoding: 'utf8', maxBuffer: 1 << 28, timeout: 120000,
    // The tested commit's own code runs here too: it gets no token and no
    // outputs of this step.
    env: { PATH, HOME, ...(TMPDIR && { TMPDIR }), ...(SystemRoot && { SystemRoot }) },
  });
  return JSON.parse(out.split('\n').filter((l) => l.startsWith('{')).at(-1)).shards;
}

/** {left, artifact} for the table that proves the most, or null. */
export function decide({ env, total, tested, trusted, scratch }) {
  const key = trustedKey(trusted);
  if (!key) return null;
  const repo = env.GITHUB_REPOSITORY;
  const claims = readClaims(env, total);
  let best = null;
  // Anybody can name a table: only the newest few are looked at.
  const tables = [...new Set(claims.map((c) => c.table))].sort((a, b) => Number(b) - Number(a)).slice(0, 3);
  for (const id of tables) {
    try {
      if (!isTable(repo, id)) continue;
      const file = resolve(scratch, `table-${id}.json`);
      execFileSync('bash', [
        resolve(trusted, 'fushi/tool/test_flow/suite_timings_ci.sh'), 'fetch', id, file,
      ], { cwd: resolve(tested, 'fushi'), timeout: 60000, stdio: ['ignore', 'inherit', 'inherit'] });
      const shards = partition(trusted, tested, total, file);
      // The shards left over are cut by the tested commit's own code: unless
      // that cuts them alike, a suite could end up in none.
      if (suitesDigest(partition(tested, tested, total, file), total) !== suitesDigest(shards, total)) {
        console.log(`table ${id}: develop cuts the shards differently by now`);
        continue;
      }
      const proven = provenShards({
        key, repo, commit: env.GITHUB_SHA, total, shards, timings: readFileSync(file),
        claims: claims.filter((c) => c.table === id),
      });
      console.log(`table ${id}: proven shards ${JSON.stringify(proven)}`);
      if (proven.length > (best?.proven.length ?? 0)) best = { proven, artifact: id };
    } catch (e) {
      console.log(`table ${id}: ${e.message}`);
    }
  }
  return best && {
    artifact: best.artifact,
    left: Array.from({ length: total }, (_, i) => i).filter((i) => !best.proven.includes(i)),
  };
}

// ---- the command ---------------------------------------------------------

function main([command, ...rest]) {
  const o = {};
  for (const a of rest) {
    const m = /^--([a-z-]+)(?:=(.*))?$/s.exec(a);
    if (!m) throw new Error(`unknown argument ${a}`);
    o[m[1]] = m[2] ?? true;
  }
  const output = (lines) => {
    const text = lines.map((l) => `${l}\n`).join('');
    if (process.env.GITHUB_OUTPUT) appendFileSync(process.env.GITHUB_OUTPUT, text);
    else process.stdout.write(text);
  };
  // release.yml: whatever goes wrong, GitHub runs the shards.
  const lenient = (body) => {
    try {
      body();
    } catch (e) {
      console.log(`::warning title=Signed shards::cannot tell, everything runs here: ${String(e.message).split('\n')[0]}`);
    }
  };
  switch (command) {
    case 'keygen':
      console.log(keygen({ replace: o.replace === true }));
      break;
    case 'public':
      console.log(publicLine(readPrivateKey(keyFile())));
      break;
    case 'ready': {
      const file = keyFile();
      const on = existsSync(file)
        && publicLine(readPrivateKey(file)) === publicLine(parsePublicKey(String(o['public-line'])));
      console.log(on ? 'ready' : 'not ready: this machine has no key of that public line');
      break;
    }
    case 'sign': {
      const file = keyFile();
      const wanted = existsSync(o['public-key']) ? parsePublicKey(readFileSync(o['public-key'], 'utf8')) : null;
      const key = wanted && existsSync(file) ? readPrivateKey(file) : null;
      if (!key || publicLine(key) !== publicLine(wanted)) {
        console.error('not signed: signing is not turned on for this machine');
        break;
      }
      const [index, total] = String(o.shard).split('/').map(Number);
      console.log(JSON.stringify(signShard({
        key, repo: o.repo, commit: o.commit, index, total, table: o.table,
        shards: JSON.parse(readFileSync(o.partition, 'utf8')).shards,
        timings: readFileSync(o.timings), evidence: JSON.parse(readFileSync(o.evidence, 'utf8')),
      })));
      break;
    }
    case 'claims':
      lenient(() => {
        const root = resolve(dirname(process.argv[1]), '..');
        if (!trustedKey(root)) return console.log('signed shards are not turned on');
        if (readClaims(process.env).length > 0) output(['found=true']);
      });
      break;
    case 'verify':
      lenient(() => {
        const scratch = mkdtempSync(join(tmpdir(), 'signed-shards-'));
        try {
          const total = Number(o.total);
          const d = decide({ env: process.env, total, tested: o.tested, trusted: o.trusted, scratch });
          if (!d) return console.log('no proven shard');
          console.log(`::notice title=Signed shards::${total - d.left.length} of ${total} shards proven by our own machines, table ${d.artifact}; left: ${d.left.join(',') || 'none'}`);
          output([
            `parts=${JSON.stringify(['checks', ...PACKAGE_PARTS, ...d.left.map(String)])}`,
            `artifact=${d.artifact}`,
            ...(d.left.length === 0 ? ['units=none'] : []),
          ]);
        } finally {
          rmSync(scratch, { recursive: true, force: true });
        }
      });
      break;
    default:
      throw new Error('usage: node tool/release_shard_sign.mjs keygen [--replace] | public | ready … | sign … | claims | verify …');
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) {
  try {
    main(process.argv.slice(2));
  } catch (e) {
    console.error(`release_shard_sign: ${e.message}`);
    process.exitCode = 1;
  }
}
