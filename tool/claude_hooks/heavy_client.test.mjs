import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import {
  chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, statSync, writeFileSync,
} from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { test } from 'node:test';
import { pathToFileURL } from 'node:url';

import { clientCommand, clientKey, clientOf, place } from './heavy_client.mjs';

/** A checkout with a client of three files, one of them in a package of its own, and an SDK whose `dart` writes [says]
 * to the `-o` it is given, or fails. [edits]: a source somebody changes meanwhile. */
function checkout(t, { fails = false, edits = null } = {}) {
  const dir = mkdtempSync(path.join(os.tmpdir(), 'heavy-client-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const put = (file, body, mode) => {
    const name = path.join(dir, file);
    mkdirSync(path.dirname(name), { recursive: true });
    writeFileSync(name, body, { mode });
    return name;
  };
  put('fushi/tool/heavy.dart', "import 'test_flow/light_client.dart';\nimport 'package:own/own.dart';\n"
    + "import 'test_flow/web.dart'\n    if (dart.library.io) 'test_flow/io.dart';\nimport 'package:far/far.dart';");
  put('fushi/tool/test_flow/web.dart', '');
  put('fushi/tool/test_flow/io.dart', '');
  put('far/lib/far.dart', '');
  put('fushi/tool/test_flow/light_client.dart', '');
  put('packages/own/lib/own.dart', '');
  put('.dart_tool/package_config.json', JSON.stringify({ packages: [
    { name: 'own', rootUri: '../packages/own', packageUri: 'lib/' },
    { name: 'far', rootUri: pathToFileURL(path.join(dir, 'far')).href, packageUri: 'lib/' },
  ] }));
  put('sdk/version', '1');
  const dart = put('sdk/bin/dart', fails ? '#!/bin/sh\necho no >&2; exit 254\n'
    : `#!/bin/sh\necho run >> "${dir}/runs"\nwhile [ "$1" != -o ]; do shift; done\necho built > "$2"\n${edits ? `echo "// edited" >> "${dir}/${edits}"\n` : ''}`, 0o755);
  return { dir, put, dart, env: { FUSHI_HEAVY_CLIENTS: path.join(dir, 'store') } };
}

test('the client is named by all it is made of, and by nothing of where it is', (t) => {
  const a = checkout(t);
  const b = checkout(t);
  const key = (c) => clientKey(c.dir, path.join(c.dir, 'fushi/tool/heavy.dart'), a.dart);
  const before = key(a);
  assert.equal(key(b), before);
  a.put('packages/own/lib/own.dart', '// other');
  assert.notEqual(key(a), before);
  a.put('packages/own/lib/own.dart', '');
  assert.equal(key(a), before);
  // A package outside keeps its version and its directory while it is patched; an unused one is no part of it.
  a.put('far/lib/far.dart', '// patched');
  assert.notEqual(key(a), before);
  a.put('far/lib/far.dart', '');
  a.put('far/lib/unused.dart', '');
  assert.equal(key(a), before);
  // The branch of a conditional import.
  a.put('fushi/tool/test_flow/io.dart', '// other');
  assert.notEqual(key(a), before);
  a.put('fushi/tool/test_flow/io.dart', '');
  a.put('sdk/version', '2');
  assert.notEqual(key(a), before);
});

test('built once, for every checkout with the same sources', { skip: process.platform === 'win32' }, (t) => {
  const a = checkout(t);
  const b = checkout(t);
  const said = [];
  const one = clientOf('heavy', a.dir, a.dart, a.env, (l) => said.push(l));
  assert.equal(path.dirname(one), path.join(a.dir, 'fushi', '.dart_tool'));
  assert.equal(clientOf('heavy', a.dir, a.dart, a.env), one);
  const two = clientOf('heavy', b.dir, a.dart, a.env, (l) => said.push(l));
  assert.equal(said.length, 1);
  assert.notEqual(statSync(two).ino, statSync(one).ino);
  assert.equal(statSync(one).mode & 0o777, 0o555);
  assert.equal(statSync(a.env.FUSHI_HEAVY_CLIENTS).mode & 0o777, 0o700);
  assert.deepEqual(readdirSync(a.env.FUSHI_HEAVY_CLIENTS).length, 2);
  assert.deepEqual(clientCommand('heavy', a.dir, a.dart, ['--', 'x'], a.env), [one, '--', 'x']);
});

test('one that is not what was built is not run', { skip: process.platform === 'win32' }, (t) => {
  const c = checkout(t);
  const said = [];
  const get = () => clientOf('heavy', c.dir, c.dart, c.env, (l) => said.push(l));
  const write = (file) => {
    chmodSync(file, 0o755);
    writeFileSync(file, 'something else');
  };
  const one = get();
  write(one);
  assert.equal(get(), one);
  assert.equal(readFileSync(one, 'utf8'), 'built\n');
  assert.equal(said.length, 1, 'copied again, not built again');
  const kept = readdirSync(c.env.FUSHI_HEAVY_CLIENTS).find((n) => !n.endsWith('.sha256'));
  write(path.join(c.env.FUSHI_HEAVY_CLIENTS, kept));
  rmSync(one, { force: true });
  assert.equal(readFileSync(get(), 'utf8'), 'built\n');
  assert.equal(said.length, 2, 'the kept one was wrong: built again');
});

test('built from sources that changed meanwhile: thrown away', { skip: process.platform === 'win32' }, (t) => {
  const c = checkout(t, { edits: 'fushi/tool/test_flow/io.dart' });
  const said = [];
  assert.equal(clientOf('heavy', c.dir, c.dart, c.env, (l) => said.push(l)), null);
  assert.match(said.at(-1), /changed while it was built/);
  assert.deepEqual(readdirSync(c.env.FUSHI_HEAVY_CLIENTS), []);
});

test('what cannot be built, or is from before this, runs from source and does not come back here', (t) => {
  const bad = checkout(t, { fails: true });
  const said = [];
  assert.equal(clientOf('heavy', bad.dir, bad.dart, bad.env, (l) => said.push(l)), null);
  if (process.platform !== 'win32') assert.match(said.at(-1), /not built: no/);
  assert.ok(!existsSync(path.join(bad.dir, 'fushi', '.dart_tool')));
  const old = checkout(t);
  rmSync(path.join(old.dir, 'fushi/tool/test_flow/light_client.dart'));
  assert.deepEqual(clientCommand('heavy', old.dir, old.dart, ['--', 'x'], old.env),
    [old.dart, '-DFUSHI_CLIENT_FROM_SOURCE=true', path.join(old.dir, 'fushi', 'tool', 'heavy.dart'), '--', 'x']);
  assert.throws(() => clientOf('../bad', old.dir, old.dart, old.env));
});

test('a good client somebody runs is not replaced by the same one, a broken one is', (t) => {
  const dir = mkdtempSync(path.join(os.tmpdir(), 'heavy-client-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const at = (name, body) => {
    writeFileSync(path.join(dir, name), body);
    return path.join(dir, name);
  };
  const sum = at('sum', createHash('sha256').update('built').digest('hex'));
  const to = path.join(dir, 'client');
  place(at('first', 'built'), to, sum);
  const { ino } = statSync(to);
  place(at('second', 'built'), to, sum);
  assert.equal(statSync(to).ino, ino);
  writeFileSync(to, 'cut short');
  place(at('third', 'built'), to, sum);
  assert.equal(readFileSync(to, 'utf8'), 'built');
});
