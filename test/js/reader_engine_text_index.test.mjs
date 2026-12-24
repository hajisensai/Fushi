// 章内文本索引（core.js R.documentText）的两条约定：
//   1. 开章各步（映射表对账、节点偏移表、进度恢复、分页度量）共用同一份索引，整章正文只走
//      一趟；不含文字的 DOM 变动（插图包 wrapper、空占位块）不触发重走。
//   2. 正文真的变了（改写文字、加注音、包高亮、图片换成文字、标成界面元素……）之后，字数、
//      节点起点与「第几个字在哪」都跟着变，取用时同步生效，不等观察器回调。
// 断言走查次数而不是耗时。
import test from "node:test";
import assert from "node:assert/strict";
import { installEngine } from "./reader_engine_harness.mjs";

const PARAGRAPHS = 60;
const BODY =
  '<p><img src="a.jpg"/></p>' +
  Array.from({ length: PARAGRAPHS }, (_, i) =>
    `<p id="p${i}">第${i}段。<ruby>吾輩<rt>わがはい</rt></ruby>は猫である。</p>\n`).join("") +
  "<style>.x{color:red}</style>";

const settled = (window) => new Promise((resolve) => window.setTimeout(resolve, 80));

/** 数 TreeWalker.nextNode 的调用次数。 */
function countWalkSteps(window) {
  const proto = window.TreeWalker.prototype;
  const original = proto.nextNode;
  const counter = { steps: 0 };
  proto.nextNode = function () {
    counter.steps++;
    return original.call(this);
  };
  return counter;
}

/** 不经索引、现走一遍正文得到的参照值。 */
function reference(window) {
  const reader = window.fushiReader;
  const walker = window.fushiSelection.bodyTextWalker(window.document.body);
  const nodes = [];
  let total = 0;
  for (let node = walker.nextNode(); node; node = walker.nextNode()) {
    const units = reader.countChars(node.textContent);
    nodes.push({ node, start: total, units });
    total += units;
  }
  return { nodes, total };
}

function assertMatchesDocument(window, label) {
  const reader = window.fushiReader;
  const expected = reference(window);
  assert.equal(reader._textIndex().total, expected.total, `${label}: total`);
  assert.equal(reader.charOffsetInRange(expected.total - 1), true, `${label}: last unit`);
  assert.equal(reader.charOffsetInRange(expected.total), false, `${label}: past the end`);
  reader.buildNodeOffsets();
  for (const { node, start, units } of expected.nodes) {
    assert.equal(reader.nodeStartOffsets.get(node), start, `${label}: ${node.textContent}`);
    if (units <= 0) continue;
    const located = reader.textNodeAtCharOffset(start);
    assert.ok(located.node === node, `${label}: unit ${start} is in ${node.textContent}`);
    assert.equal(located.remaining, 0, label);
  }
}

// 视觉小说按屏走查克隆片段，jsdom 没有布局、整章落在一屏里，走查次数说明不了问题，不在此列。
for (const mode of ["paginated", "continuous"]) {
  test(`${mode}: opening a chapter walks its text once`, async () => {
    let counter;
    const session = await installEngine(mode, {
      body: BODY,
      config: { initialProgress: 0.5, textMap: { studyUnits: 1, matchableLength: 1 } },
      beforeInstall: (window) => { counter = countWalkSteps(window); },
    });
    try {
      assert.deepEqual(session.errors, []);
      await settled(session.window);
      assert.ok(
        session.calls.some((call) => call[0] === "onRestoreComplete"),
        "the initial restore must have run",
      );
      const steps = counter.steps;
      // 每段 3 个正文节点（段首、注音基字、段尾）+ 段间换行。
      const chapterNodes = PARAGRAPHS * 4;
      assert.ok(steps >= chapterNodes, `the walk is counted (${steps})`);
      assert.ok(steps < chapterNodes * 1.5, `${steps} steps for ${chapterNodes} text nodes`);
    } finally {
      session.dispose();
    }
  });
}

for (const mode of ["paginated", "continuous"]) {
  test(`${mode}: the text index follows every change to the body text`, async () => {
    const session = await installEngine(mode, { body: BODY });
    const { window } = session;
    const { document } = window;
    const reader = window.fushiReader;
    try {
      await settled(window);
      assertMatchesDocument(window, "opened");
      const changes = {
        "rewritten text": () => {
          document.getElementById("p1").firstChild.data = "伏せ字を長めに置き換えた。";
        },
        "text split by a highlight wrapper": () => {
          const text = document.getElementById("p2").lastChild;
          const tail = text.splitText(2);
          const span = document.createElement("span");
          tail.replaceWith(span);
          span.appendChild(tail);
        },
        "added annotation": () => {
          const ruby = document.createElement("ruby");
          ruby.innerHTML = "猫<rt>ねこ</rt>";
          document.getElementById("p3").appendChild(ruby);
        },
        "body text turned into an annotation": () => {
          const p = document.getElementById("p4");
          const rt = document.createElement("rt");
          rt.appendChild(p.lastChild);
          p.querySelector("ruby").appendChild(rt);
        },
        "image replaced by text": () => {
          const span = document.createElement("span");
          span.textContent = "画像の代わり";
          document.querySelector("img").replaceWith(span);
        },
        "paragraph removed": () => document.getElementById("p5").remove(),
        "text added into an element inserted empty": () => {
          const p = document.createElement("p");
          document.body.prepend(p);
          p.textContent = "後から入った文";
        },
        "subtree marked as app chrome": () => {
          document.getElementById("p6").setAttribute("data-fushi-chrome", "");
        },
      };
      for (const [label, change] of Object.entries(changes)) {
        change();
        assertMatchesDocument(window, `${label} (same task)`);
        await settled(window);
        assertMatchesDocument(window, label);
      }
      // 变动的记录先被观察器回调收走、之后才取用，同样要失效。
      document.getElementById("p7").firstChild.data = "回调先收走记录。";
      await settled(window);
      assertMatchesDocument(window, "records delivered before the read");

      // 不含文字的变动不重走章。
      const counter = countWalkSteps(window);
      const wrapper = document.createElement("div");
      wrapper.appendChild(document.createElement("img"));
      document.body.appendChild(wrapper);
      reader.buildNodeOffsets();
      reader.findNodeAtProgress(0.5);
      reader._textIndex();
      assert.equal(counter.steps, 0);
    } finally {
      session.dispose();
    }
  });
}
