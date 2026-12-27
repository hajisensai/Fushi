import assert from 'node:assert/strict';
import { test } from 'node:test';

import {
  isMissingObject,
  manifestNames,
  officialAssetUrl,
  publishOfficialManifest,
} from './publish_official_manifest.mjs';

const MAX = 1000;

function manifest(sequence, { version = `3.0.${sequence}`, sizes = [10, 20] } = {}) {
  return JSON.stringify({
    tag: `v${version}`,
    releaseSequence: sequence,
    assets: sizes.map((size, i) => ({
      name: `fushi-${version}-${i}.bin`,
      size,
      browser_download_url: `https://github.com/hajisensai/Fushi/releases/download/v${version}/fushi-${version}-${i}.bin`,
    })),
  });
}

const sign = (plain, signedAt) =>
  JSON.stringify({ payload: Buffer.from(plain).toString('base64'), signedAt, signature: 's' });

/** 假的 R2 + 官网。mirrored(url, size) 决定官网上那个包的字节数。 */
function site(channel, { plain = null, signed = null, mirrored = () => null, failPut } = {}) {
  const names = manifestNames(channel);
  const objects = new Map();
  const keyOf = (name) => `releases/update-manifest/${name}`;
  if (plain !== null) objects.set(keyOf(names.plain), plain);
  if (signed !== null) objects.set(keyOf(names.signed), signed);
  const log = [];
  return {
    log,
    plain: () => objects.get(keyOf(names.plain)) ?? null,
    signed: () => objects.get(keyOf(names.signed)) ?? null,
    io: {
      get: (key) => objects.get(key) ?? null,
      put(key, text) {
        if (failPut) throw new Error('R2 down');
        log.push(`put ${key}`);
        objects.set(key, text);
      },
      async officialSize(url) {
        log.push(`head ${url}`);
        return mirrored(url);
      },
    },
  };
}

const run = (s, channel, plain, extra = {}) =>
  publishOfficialManifest({ channel, plain, signed: null, maxAssetBytes: MAX, ...extra }, s.io);

const sizeByIndex = (url) => (url.includes('-0.bin') ? 10 : 20);

test('正式版：包都能从官网取到之后才换清单', async () => {
  const old = manifest(1);
  const next = manifest(2);
  const s = site('stable', { plain: old, mirrored: sizeByIndex });
  assert.equal((await run(s, 'stable', next)).state, 'published');
  assert.equal(s.plain(), next);
  assert.deepEqual(
    s.log.map((line) => line.split(' ')[0]),
    ['head', 'head', 'put'],
  );
});

test('正式版：缺一个包、或官网上的大小对不上，保留旧清单', async () => {
  const old = manifest(1);
  for (const mirrored of [
    (url) => (url.includes('-0.bin') ? 10 : null),
    (url) => (url.includes('-0.bin') ? 10 : 19),
  ]) {
    const s = site('stable', { plain: old, mirrored });
    assert.equal((await run(s, 'stable', manifest(2))).state, 'waiting');
    assert.equal(s.plain(), old);
  }
});

test('正式版：超过镜像上限的包不等', async () => {
  const s = site('stable', { mirrored: (url) => (url.includes('-0.bin') ? 10 : null) });
  assert.equal((await run(s, 'stable', manifest(2, { sizes: [10, MAX + 1] }))).state, 'published');
});

test('测试版 / 调试版的包不在官网，不查包、直接换清单', async () => {
  for (const channel of ['beta', 'debug']) {
    const s = site(channel, { plain: manifest(1) });
    const next = manifest(2);
    assert.equal((await run(s, channel, next)).state, 'published');
    assert.equal(s.plain(), next);
    assert.deepEqual(s.log, [`put releases/update-manifest/latest-${channel}-fushi.json`]);
  }
});

test('旧清单不能盖掉新清单；维护者撤回时可以', async () => {
  const live = manifest(5);
  const s = site('debug', { plain: live });
  assert.equal((await run(s, 'debug', manifest(4))).state, 'kept');
  assert.equal(s.plain(), live);
  assert.equal((await run(s, 'debug', manifest(4), { allowRollback: true })).state, 'published');
});

test('签名版与清单一起换，签名时刻从不倒退，撤回也不例外', async () => {
  const live = manifest(5);
  const s = site('debug', { plain: live, signed: sign(live, 2000) });

  const old = manifest(4);
  const replay = await run(s, 'debug', old, { signed: sign(old, 1000), allowRollback: true });
  assert.equal(replay.state, 'kept');
  assert.equal(s.plain(), live);

  const withdrawn = sign(old, 3000);
  const done = await run(s, 'debug', old, { signed: withdrawn, allowRollback: true });
  assert.equal(done.state, 'published');
  assert.equal(s.signed(), withdrawn);
  assert.equal(s.plain(), old);
});

test('签名版签的不是这份清单、或签名版丢了，都失败且不动旧清单', async () => {
  const live = manifest(5);
  const next = manifest(6);
  const s = site('debug', { plain: live, signed: sign(live, 1000) });
  await assert.rejects(run(s, 'debug', next, { signed: sign(live, 2000) }), /sign it again/);
  await assert.rejects(run(s, 'debug', next), /missing here/);
  assert.equal(s.plain(), live);
  assert.deepEqual(s.log, []);
});

test('写 R2 失败要报错，旧清单还在；内容没变不重写', async () => {
  const live = manifest(5);
  const s = site('debug', { plain: live, failPut: true });
  await assert.rejects(run(s, 'debug', manifest(6)), /R2 down/);
  assert.equal(s.plain(), live);
  assert.equal((await run(s, 'debug', live)).state, 'unchanged');
});

test('只有「对象不存在」算没有旧清单，其它读取失败不能当成空', () => {
  assert.equal(isMissingObject({ status: 0, output: '' }), false);
  assert.equal(
    isMissingObject({ status: 1, output: 'X [ERROR] The specified key does not exist.' }),
    true,
  );
  assert.throws(() => isMissingObject({ status: 1, output: 'Authentication error [code: 10000]' }));
});

test('官网上的包地址取自 GitHub 直链，外站地址直接拒绝', () => {
  const [asset] = JSON.parse(manifest(2)).assets;
  assert.equal(
    officialAssetUrl(asset),
    'https://fushi.moe/releases/v/v3.0.2/fushi-3.0.2-0.bin?src=r2',
  );
  assert.throws(() => officialAssetUrl({ browser_download_url: 'https://evil.example/a' }));
});
