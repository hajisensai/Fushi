## BUG-7048 · 宽查词页里点开词频 / 音调来源后显示不全，音调药丸收起后整枚消失
- **报告**：2027-01-01（应用内反馈 oIKsXUAJpR / GitHub #6244、ptSFFmefkE / GitHub #6242：Windows，3.5.0-beta.42083，查词页）
- **真实性**：✅ 真 bug，真 Chrome 里复现（1100 宽、12 本词频词典、5 本音调词典）。
  - 词频：弹窗够宽时词条头第二行整行并进第一行（不折行）。点「avg」换成逐本列出后，这一行要的宽变了，但 `tools/popup/src/80-entry-head.js` `__fushiObserveEntryHead` 只观察词条头和词头的尺寸，不知道第二行的内容变了，不重新排布：各本词频伸出右缘，词头被挤没，制卡 / 关闭按钮被推出画面。音调来源名单展开是同一处。
  - 音调：`tools/popup/src/00-core.js` `createPitchGroup` 把「音调 · N」开关自己也放进来源名单数组，收起时「藏掉全部来源」把开关一起藏了。
- **[x] ① 已修复** — 第二行的各个分区也进同一个 ResizeObserver，内容变宽变窄都重算它放不放得进第一行（放不下换到第二行折行，收起来再并回去）；第二行不在第一行里时也认得出它属于哪个词条头。开关与来源名单分开存，收起只藏来源。
- **[x] ② 已有自动化测试** — `fushi/test/dictionary/popup_entry_head_harness.mjs`（经 `popup_entry_head_test.dart` 跑）`meta-toggle-{freq,pitch}-{1100,420}`：展开后没有一项伸出画面或压到按钮，关闭键仍在画面内，收起后与原来一致。
- **备注**：没有在 Windows 真机上复测。
