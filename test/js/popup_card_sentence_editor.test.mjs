// 卡内句子编辑框（popup.js 的 createCardSentenceEditor）向宿主借 / 还键盘的失败路径：
// 桥拒绝时框照样能用，失败记到控制台，不留下没人处理的 Promise 拒绝。
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import vm from "node:vm";
import { setImmediate as tick } from "node:timers/promises";

const src = readFileSync(
  new URL("../../fushi/assets/popup/popup.js", import.meta.url),
  "utf8",
);
const start = src.indexOf("function createCardSentenceEditor(onInput) {");
assert.ok(start >= 0, "切片锚失效：找不到 createCardSentenceEditor");
const slice = src.slice(start, src.indexOf("\n}\n", start) + 3);

function build(callHandler, onInput = () => {}) {
  const listeners = {};
  const field = {
    value: "",
    focused: 0,
    focus() { this.focused++; },
    blur() {},
    addEventListener(type, fn) { listeners[type] = fn; },
  };
  const errors = [];
  const ctx = vm.createContext({
    window: {},
    document: { hasFocus: () => false },
    el: () => field,
    console: { error: (...args) => errors.push(args) },
    __fushiPopupBridge: { callHandler },
  });
  vm.runInContext(slice, ctx);
  ctx.onInput = onInput;
  const editor = vm.runInContext("createCardSentenceEditor(onInput)", ctx);
  return { editor, field, listeners, errors };
}

async function unhandledDuring(body) {
  const seen = [];
  const record = (reason) => seen.push(reason);
  process.on("unhandledRejection", record);
  try {
    await body();
    await tick();
    await tick();
  } finally {
    process.off("unhandledRejection", record);
  }
  return seen;
}

test("借到键盘：填进宿主给的句子，焦点进框", async () => {
  const { editor, field, errors } = build(async () => ({ sentence: "猫が鳴く" }));
  editor.open();
  await tick();
  assert.equal(field.value, "猫が鳴く");
  assert.equal(field.focused, 1);
  assert.deepEqual(errors, []);
});

test("借键盘被拒：框仍拿到焦点、可以改，失败记一条", async () => {
  let inputs = 0;
  const t = build(async () => { throw new Error("no host"); }, () => { inputs++; });
  const unhandled = await unhandledDuring(async () => {
    t.editor.open();
    await tick();
    t.listeners.pointerdown();
  });
  assert.deepEqual(unhandled, []);
  assert.equal(t.field.focused, 2);
  assert.equal(inputs, 2);
  assert.equal(t.errors.length, 2);
});

test("还键盘被拒、填完句子后的回调抛错：都记下来，不成为未处理的拒绝", async () => {
  const t = build(
    async (_name, on) => { if (!on) throw new Error("gone"); return null; },
    () => { throw new Error("measure failed"); },
  );
  const unhandled = await unhandledDuring(async () => {
    t.editor.open();
    await tick();
    t.editor.close();
  });
  assert.deepEqual(unhandled, []);
  assert.deepEqual(t.errors.map((e) => e[1].message), ["measure failed", "gone"]);
});
