## BUG-7091 · 查词弹窗在某些宽度下一直抖：词条头第二行在第一行里外来回翻
- **报告**：2027-01-02（用户：「查词弹窗一直在抖动」，两张截图里「失」的读音 / 词频一张在第二行、一张并进第一行）
- **真实性**：✅ 真 bug，真 Chrome 里复现（宽度固定不动，588～610 px 之间多档每帧翻转）。
  - 弹窗够宽时第二行（读音、词频）并进词条头第一行，放不放得下由 `tools/popup/src/80-entry-head.js` `__fushiMeasureEntryHead` 按内容宽判。但 `fushi/assets/popup/popup.css` 的 `.entry-header > .entry-header-meta .tag-row / .pitch-list` 让同样的内容并进去之后变成 14px（在第二行是 13px），量出来更宽。弹窗宽度落在两个宽之间时：13px 判放得下 → 并进去 → 14px 判放不下 → 放回去，由观察各分区尺寸的 ResizeObserver 一直驱动下去。
- **[x] ① 已修复** — 里外同一个字号，同样的内容只有一个宽，判定不再依赖它此刻在哪；样式处写明这里不许改影响宽度的属性。
- **[x] ② 已有自动化测试** — `fushi/test/dictionary/popup_entry_head_harness.mjs`（经 `popup_entry_head_test.dart` 跑）`meta-inline-stable`：520～700 px 逐档扫过临界宽度，宽度不变时第二行换位次数必须为 0。修复前红。
- **备注**：同一 PR 里按用户要求，每个词条头都露出整排按钮（收藏、制卡、⋯ 等），不再只有正在看的那个词条有；关闭管整个弹窗，仍只画一颗。没有在真机 app 里复测。
