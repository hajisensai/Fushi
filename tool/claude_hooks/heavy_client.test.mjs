import assert from 'node:assert/strict';
import { existsSync, mkdirSync, mkdtempSync, readdirSync, rmSync, statSync, writeFileSync } from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { test } from 'node:test';

import { clientCommand, clientKey, clientOf } from './heavy_client.mjs';

/** A checkout with a client of three files, one of them in a package of its own, and an SDK whose `dart` writes [says]
 * to the `-o` it is given, or fails. */
function checkout(t, { fails = false } = {}) {
  const dir = mkdtempSync(path.join(os.tmpdir(), 'heavy-client-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const put = (file, body, mode) => {
    const name = path.join(dir, file);
    mkdirSync(path.dirname(name), { recursive: true });
    writeFileSync(name, body, { mode });
    return name;
  };
  put('fushi/tool/heavy.dart', "import 'test_flow/light_client.dart';\nimport 'package:own/own.dart';");
  put('fushi/tool/test_flow/light_client.dart', '');
  put('packages/own/lib/own.dart', '');
  put('.dart_tool/package_config.json', JSON.stringify({ packages: [
    { name: 'own', rootUri: '../packages/own', packageUri: 'lib/' },
    { name: 'far', rootUri: 'file:///cache/far-1.0.0', packageUri: 'lib/' },
  ] }));
  put('sdk/version', '1');
  const dart = put('sdk/bin/dart', fails ? '#!/bin/sh\necho no >&2; exit 254\n'
    : `#!/bin/sh\necho run >> "${dir}/runs"\nwhile [ "$1" != -o ]; do shift; done\necho built > "$2"\n`, 0o755);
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
  assert.equal(statSync(two).ino, statSync(one).ino);
  assert.equal(said.length, 1);
  assert.deepEqual(readdirSync(a.env.FUSHI_HEAVY_CLIENTS).length, 1);
  assert.deepEqual(clientCommand('heavy', a.dir, a.dart, ['--', 'x'], a.env), [one, '--', 'x']);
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
