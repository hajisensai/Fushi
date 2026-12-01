// 装章那一次注入（Dart ReaderInjectionBatch，外壳取自夹具）的失败域：每段是独立执行单元，
// 一段抛错不连带后面的段，失败经 onInjectionSegmentFailed 回报 Dart，evaluate 的返回值
// 带回各段成败——Dart 只在有声书桥那段成功后才提交 cue。
import { test } from "node:test";
import assert from "node:assert/strict";
import { DART_FIXTURE, installEngine } from "./reader_engine_harness.mjs";

const BROKEN_PAGINATED = `
  window.__fushiShells.paginated = function(C) {
    var R = window.__fushiReaderCore;
    window.fushiReader = { initialize: function() {}, notifyRestoreFailed: function() {} };
    R.bootInitializeOnLoad(C);
  };`;

test("engine install throwing still installs the bridges and reports the failure", async () => {
  const { window, calls, errors, result } = await installEngine("paginated", {
    modeFiles: [BROKEN_PAGINATED],
    segments: {
      audiobookBridge: "window.__testAudiobookBridge = true;",
      highlightBridge: DART_FIXTURE.highlightBridgeInstall,
      chapterHighlights: "window.__testChapterHighlights = true;",
    },
  });
  assert.deepEqual(errors, []);
  assert.deepEqual(result, {
    bridge: true,
    engine: true,
    boot: false,
    audiobookBridge: true,
    highlightBridge: true,
    chapterHighlights: true,
  });
  assert.equal(window.__testAudiobookBridge, true);
  assert.equal(window.__fushiHighlightsInstalled, true, "highlight bridge installed");
  assert.equal(window.__testChapterHighlights, true);
  const failures = calls.filter((c) => c[0] === "onInjectionSegmentFailed");
  assert.equal(failures.length, 1, JSON.stringify(calls));
  assert.equal(failures[0][1], "boot");
  assert.match(failures[0][2], /is missing/);
});

test("a failing bridge segment is reported and marked failed; later segments still run", async () => {
  const { window, calls, result } = await installEngine("continuous", {
    segments: {
      audiobookBridge: "throw new Error('bridge exploded');",
      highlightBridge: DART_FIXTURE.highlightBridgeInstall,
    },
  });
  assert.equal(result.engine, true);
  assert.equal(result.boot, true);
  assert.equal(result.audiobookBridge, false, "Dart must not commit the cues");
  assert.equal(result.highlightBridge, true);
  assert.equal(window.__fushiHighlightsInstalled, true);
  const failure = calls.find((c) => c[0] === "onInjectionSegmentFailed");
  assert.deepEqual(failure.slice(0, 2), ["onInjectionSegmentFailed", "audiobookBridge"]);
  assert.match(failure[2], /bridge exploded/);
  // 引擎照常 boot、初次恢复回执到达。
  assert.ok(calls.some((c) => c[0] === "onRestoreComplete"), JSON.stringify(calls));
});

test("all segments succeed: every segment reports true and nothing is reported failed", async () => {
  for (const mode of ["paginated", "continuous", "vn"]) {
    const { calls, result } = await installEngine(mode, {
      segments: { highlightBridge: DART_FIXTURE.highlightBridgeInstall },
    });
    assert.deepEqual(result, { bridge: true, engine: true, boot: true, highlightBridge: true }, mode);
    assert.equal(calls.filter((c) => c[0] === "onInjectionSegmentFailed").length, 0, mode);
  }
});

test("work a segment defers past the batch reports its failure under that segment", async () => {
  // 光标重锚段只同步登记到 whenInitialRestoreSettled；真跑在初次恢复落定后，抛错照样以
  // 本段名经 onInjectionSegmentFailed 回报（成败表只覆盖同步登记）。
  for (const mode of ["paginated", "continuous", "vn"]) {
    const { calls, result } = await installEngine(mode, {
      segments: {
        caretReanchor:
          "window.fushiReader.whenInitialRestoreSettled(deferred(function() { throw new Error('late boom'); }));",
      },
    });
    assert.equal(result.caretReanchor, true, mode);
    const failures = calls.filter((c) => c[0] === "onInjectionSegmentFailed");
    assert.equal(failures.length, 1, `${mode}: ${JSON.stringify(calls)}`);
    assert.equal(failures[0][1], "caretReanchor");
    assert.match(failures[0][2], /late boom/);
  }
});
