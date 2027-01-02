## BUG-7130 · 查词弹窗词典名吸顶后，变色的底没铺满整行
- **报告**：2027-01-02（群友：「词典名左右变色没全宽」，附录屏；录屏没有取到，按描述与代码复现）
- **真实性**：✅ 真 bug，真 Chrome 里量到左右各差 16px，Fushi / Apple / 墨水屏、单列 / 三列都一样。
  - 词典名吸住时 `.fushi-stuck` 给 `.dict-label` 上底色（`fushi/assets/popup/popup.css`），而它的盒子只有词典那一栏宽：`.glossary-section` 左右各缩 `--fushi-inset`。上面的词条头是全宽的，于是两侧各露出一条没变色的。
- **[x] ① 已修复** — 词典名的盒子伸到弹窗边（负外边距 + 等量内边距），文字位置不变；分栏时伸进栏间空白。
- **[x] ② 已有自动化测试** — `fushi/test/dictionary/popup_entry_head_harness.mjs`（经 `popup_entry_head_test.dart` 跑）`stuck-label-width-*` 六个场景：底色与词条头同宽、文字不挪位、不撑出横向滚动。修复前六个全红。
- **备注**：没有在 WebKit 与真机 app 里复测。
