## BUG-6226 · popup-find-lemma-front-result-only
- **报告**：2026-12-16（PR #5330 自查：查词弹窗内容内搜索的变形匹配）
- **真实性**：✅ 真缺口。弹窗内搜索的变形匹配走宿主的 `lemmaTokensFor`（`packages/fushi_dictionary/lib/src/lookup/lemma_tokens.dart:63`）→ 原生 `fushidicts_corpus_terms`（`native/fushidicts/fushidicts_ffi.cpp:1614`）→ `tokenize_corpus`（`native/fushidicts/fushidicts_include/fushidicts/tokenize.hpp:95`）。每个词形只返回排在最前的一个原形（`CorpusToken.lemma`），所以歧义词形只能匹配到其中一个原形。例如 saw 只还原成名词 saw，搜 see 匹配不到正文里的 saw。另有两处缺口：多词查询（take place）不逐词还原，只做子串匹配（`fushi/assets/popup/popup.js` 的 `__fushiLemmaQuerySet` 只认整串单词）；连到没有 `/api/lookup/lemmas` 的旧版 app / fushi_server 时只能做子串匹配。
- **[ ] ① 未修复** — 根本方案：给 fushidicts 新增一个 C ABI 导出（不改现有 `fushidicts_corpus_terms` 的契约），对每个词形返回全部候选原形；`lemmaTokensFor` 和线格式改为一个 span 带多个原形；弹窗把查询词按词序逐词还原，做短语级的原形序列匹配。app、覆盖窗、扩展后端（FushiApiServer / fushi_server）要一起升级。
- **[ ] ② 未加自动化测试** — `packages/fushi_dictionary/test/corpus_terms_native_test.dart` 补断言：saw 的候选原形同时包含 see 和 saw。`fushi/test/dictionary/popup_toc_search_test.js` 补断言：搜 take place 能命中 took place。
- **备注**：当前行为可以接受，搜索不会误报，只是歧义词形会漏掉一部分命中。
