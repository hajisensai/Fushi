// 缩写句点行为守卫：取词前向扫描必须把缩写里的 `.` 扫进查询串（Ph.D. / U.S. / e.g. / Mr.）。
//
// 症状：正文里点 "Ph.D." 的 P，喂给引擎的查询串是 "Ph"——`.` 在 scanDelimiters 里，前向
// 扫描一撞上就 break；词典词头是 `Ph.D.` / `U.S.` / `e.g.`，整类缩写点不到。
//
// 判据（只看上下文，同 Yomitan 不破坏原文）：紧跟在空格分词类字母后的 `.` 扫进查询串；
// 右边还是这类字母（Ph.D 的 D、e.g 的 g）就接着扫，否则扫进这一个点后停下（不粘下一句）；
// 点在文本节点末尾时右边看续扫会接上的下一节点（Ph.<b>D.</b>）。
// 引擎由长到短试候选：`Calif.` 命中词头 Calif.，`dog.` 落到 dog。数字后（3.14）、日文后
// 的 `.` 仍是终点。
//
// 在 node:vm 里用 selection_fake_dom.js 真执行两份取词实现的 selectFromPosition：
//   ① assets/popup/selection.js（浮窗 / 浏览器扩展；三份镜像逐字节相同另有测试守）
//   ② 阅读器注入脚本 ReaderSelectionScripts.source()，由 .dart wrapper 落到
//      .dart_tool/fushi_test_scripts/abbreviation_reader_selection.js
//
// 运行：flutter test test/lookup/abbreviation_period_scan_test.dart

const assert = require('node:assert');
const fs = require('node:fs');
const path = require('node:path');
const { el, text, loadSelectionScript } = require('./selection_fake_dom.js');

function scan(src, segments, nodeIndex, offset) {
  const nodes = segments.map((s) => text(s));
  const paragraph = el('p', nodes.map((n) => el('span', [n])));
  const sel = loadSelectionScript(src, paragraph);
  sel.fireTextSelected = function () {
    return this.selection ? this.selection.text : null;
  };
  sel.selection = null;
  sel.selectFromPosition(nodes[nodeIndex], offset, 24);
  return sel.selection ? sel.selection.text : null;
}

function runSuite(label, src) {
  const cases = [
    // [说明, 文本段, 节点, 偏移, 期望查询串]
    ['Ph.D. 句中', ['He has a Ph.D. in physics.'], 0, 9, 'Ph.D.'],
    ['Ph.D. 句末', ['She earned her Ph.D.'], 0, 15, 'Ph.D.'],
    ['U.S. 后接名词', ['the U.S. Army'], 0, 4, 'U.S.'],
    ['e.g. 后接逗号', ['fruit, e.g., apples'], 0, 7, 'e.g.'],
    ['a.m. 句末', ['at 9 a.m.'], 0, 5, 'a.m.'],
    ['Mr. 后接人名', ['Mr. Smith'], 0, 0, 'Mr.'],
    ['只有一段的缩写 Calif.', ['in Calif. today'], 0, 3, 'Calif.'],
    // 点落在文本节点末尾：右侧看续扫会接上的下一节点（Ph.<b>D.</b>）。
    ['跨内联节点的缩写：点在节点末尾、右侧字母在下一节点', ['Ph.', 'D.', ' in'], 0, 0, 'Ph.D.'],
    ['跨内联节点的缩写：从后一段起扫', ['U.', 'S.', ' Army'], 0, 0, 'U.S.'],
    ['节点末尾的收尾点：下一节点以空白开头，停在点上', ['Ph.D.', ' in'], 0, 0, 'Ph.D.'],
    ['节点末尾的收尾点：没有下一节点', ['in Calif.'], 0, 3, 'Calif.'],
    ['普通句末：带上这一个点、停在点上，不粘下一句', ['the dog. The cat'], 0, 4, 'dog.'],
    ['连续的点只带一个', ['etc... and'], 0, 0, 'etc.'],
    ['点式缩写后接句末标点', ['(e.g.)'], 0, 1, 'e.g.'],
    // 不是缩写点的场景维持原样。
    ['数字后的点仍是终点', ['pi is 3.14'], 0, 6, '3'],
    ['日文后的 . 仍是终点', ['食べた.次'], 0, 0, '食べた'],
    ['日文句号不受影响', ['食べた。次'], 0, 0, '食べた'],
    ['逗号仍是终点', ['dog, cat'], 0, 0, 'dog'],
  ];
  for (const [why, segments, nodeIndex, offset, want] of cases) {
    assert.strictEqual(
      scan(src, segments, nodeIndex, offset),
      want,
      `[${label}] ${why}: ${JSON.stringify(segments)} @${nodeIndex}:${offset}`,
    );
  }
}

const popupSrc = fs.readFileSync(path.join(__dirname, '../../assets/popup/selection.js'), 'utf8');
runSuite('popup', popupSrc);

const readerPath = path.join(
  __dirname,
  '../../.dart_tool/fushi_test_scripts/abbreviation_reader_selection.js',
);
if (!fs.existsSync(readerPath)) {
  console.log('reader selection script not generated; run abbreviation_period_scan_test.dart');
  process.exit(1);
}
runSuite('reader', fs.readFileSync(readerPath, 'utf8'));

console.log('all assertions passed');
