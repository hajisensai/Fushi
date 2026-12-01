// 阅读器引擎三种 view mode 的宿主契约（G2）：在真 DOM（jsdom）里按生产同构的装配
// 各装一次，断言 core 的契约表齐全、boot 走完、初次恢复回执到达 Dart。
//
// 以前三种 shell 之间只有「隐式接口」，缺方法由调用方 typeof 兜底成静默 no-op
// （BUG-2261 / 2576 / 1688 / 1743 / 2468 都是「某个 shell 没跟上」），守卫是对 Dart
// 字符串做 contains。现在 core 在 boot 前对 R.INTERFACE + R.MODE_INTERFACE[mode] 逐项
// 核对，这里对三种 mode 各执行一次。
import { test } from "node:test";
import assert from "node:assert/strict";
import { readdirSync } from "node:fs";
import {
  ENGINE_DIR,
  MODES,
  TEST_CONSTANTS,
  installEngine,
  readEngineFile,
  readManifest,
  referencedEngineConstants,
} from "./reader_engine_harness.mjs";

for (const mode of MODES) {
  test(`${mode}: installs, satisfies the host contract and reports the initial restore`, async () => {
    const { window, calls, errors } = await installEngine(mode);
    assert.deepEqual(errors, []);
    const R = window.__fushiReaderCore;
    assert.ok(R, "core installed");
    assert.deepEqual([...R.missingInterface(window.fushiReader, mode)], []);
    // 契约表本身：共同部分非空，三种 mode 都有声明（可以为空数组，但键必须在）。
    assert.ok(R.INTERFACE.length > 20);
    assert.deepEqual(Object.keys(R.MODE_INTERFACE).sort(), [...MODES].sort());
    const restore = calls.find((c) => c[0] === "onRestoreComplete" || c[0] === "onRestoreFailed");
    assert.ok(restore, `no restore receipt: ${JSON.stringify(calls)}`);
    assert.equal(restore[0], "onRestoreComplete", JSON.stringify(restore));
  });
}

test("a mode that misses a contract method fails loudly before boot", async () => {
  // 一个只给出部分方法的 mode：core 必须抛错并经 onRestoreFailed 回报，而不是静默 boot。
  const broken = `
    window.__fushiShells.paginated = function(C) {
      var R = window.__fushiReaderCore;
      window.fushiReader = {
        initialize: function() {},
        notifyRestoreFailed: function() {},
      };
      R.bootInitializeOnLoad(C);
    };`;
  const { window, calls, errors } = await installEngine("paginated", { modeFiles: [broken] });
  assert.equal(errors.length, 1);
  assert.match(String(errors[0]), /mode "paginated" is missing: .*updatePageSize/);
  const failed = calls.find((c) => c[0] === "onRestoreFailed");
  assert.ok(failed, JSON.stringify(calls));
  assert.match(failed[1], /is missing/);
  assert.equal(window.fushiReader.didInitialize, undefined);
});

test("every K.<name> the engine references has a constant", () => {
  const missing = [...referencedEngineConstants()].filter((k) => !(k in TEST_CONSTANTS));
  assert.deepEqual(missing, []);
});

test("manifest lists every engine file exactly once and nothing else", () => {
  const manifest = readManifest();
  const listed = [
    ...manifest.modules,
    ...Object.values(manifest.modes).flat(),
    manifest.entry,
  ];
  assert.equal(new Set(listed).size, listed.length, "duplicate entry");
  const onDisk = readdirSync(ENGINE_DIR).filter((f) => f.endsWith(".js")).map((f) => f.slice(0, -3));
  assert.deepEqual([...onDisk].sort(), [...listed].sort());
  assert.deepEqual(Object.keys(manifest.modes).sort(), [...MODES].sort());
  for (const name of listed) assert.ok(readEngineFile(name).length > 0, name);
});

test("work queued with whenInitialRestoreSettled runs once, after the restore receipt", async () => {
  // 装章那一次注入里的光标重锚经它排到初次恢复之后（以前靠两次 evaluate 之间碰巧隔开）。
  const { window, calls } = await installEngine("paginated");
  const R = window.__fushiReaderCore;
  const protocol = R.restoreProtocol({ navigationGeneration: 9 });
  const order = [];
  protocol.whenInitialRestoreSettled(() => order.push("queued"));
  assert.deepEqual(order, []);
  const before = calls.length;
  protocol.notifyRestoreComplete();
  assert.deepEqual(order, ["queued"]);
  assert.equal(calls[before][0], "onRestoreComplete");
  protocol.notifyRestoreComplete();
  assert.deepEqual(order, ["queued"], "waiters run once");
  protocol.whenInitialRestoreSettled(() => order.push("late"));
  assert.deepEqual(order, ["queued", "late"], "after the receipt it runs immediately");
});
