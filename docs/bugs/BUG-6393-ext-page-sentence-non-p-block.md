## BUG-6393 · 浏览器扩展：词不在 `<p>` 里（YouTube 标题等）时制卡没有句子
- **报告**：2026-12-23（用户：YouTube 视频标题「Self-Education: a system to outlearn anyone」里查 system 制卡，「句子没做进去」）
- **真实性**：✅ 真 bug。`fushi/assets/popup/selection.js` 的 `findParagraph` 只认 `p` / `.glossary-content`；
  YouTube 标题在 `<h1><yt-formatted-string>` 里，解析不到段落，`getSentence` 退到整个 `document.body`
  按文档序找句末标点。标题没有句末标点，于是把前后全页文字（导航、频道名、按钮、脚本文本）拼进来，
  长度超过 `tools/browser-extension/content.js` 的 `FUSHI_PAGE_SENTENCE_MAX`（200）→ 判成「没有可用的句子」→ 空串。
  同类：任何写在 `<h1>`～`<h6>` / `<div>` / `<li>` / 自定义元素里的正文；以及以标点收尾但超过 200 字符的
  正常英文长句，也被同一上限丢掉。
- **[x] ① 已修复** — 取句边界改为渲染上的块盒：`getSentence` 经新的 `sentenceStepper` 逐文本节点步进，词不在
  `<p>` 里时遇到块级盒边界（复用 BUG-1645 的 `crossesRenderBoundary`，只看盒、不看生成内容）即止；
  `display:none` 与 absolute / fixed 的文字跳过。`<p>` 内行为不变。释义（`.glossary-content`）里相邻义项
  也不再拼成一句。长度上限分两档：以句末标点收尾的放宽到 1000，无标点块仍是 200。
- **[x] ② 已加自动化测试** — `fushi/test/dictionary/popup_selection_context_sentence_test.js` ④～⑦（真执行
  selection.js）、`tools/browser-extension/page-sentence.test.js`「BUG-6393」。
- **备注**：阅读器引擎（`reader_engine/selection.js`）早有块级边界（TODO-956），不受影响。
