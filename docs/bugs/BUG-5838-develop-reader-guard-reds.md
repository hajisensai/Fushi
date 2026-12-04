## BUG-5838 · develop-reader-guard-reds
- **报告**：2026-12-04（G6 拆阅读器 State 跑阅读器页语料全部消费方时发现；不是 G6 引入）
- **真实性**：✅ 真红，`origin/develop` 上即红（两处被切片的源码串在 `develop` 的 `fushi/lib` 里一处都没有，`git grep` 为空）：
  - `fushi/test/pages/reader_fushi_vertical_test.dart`「position save preserves the precise same-section anchor…」断言 `_persistPosition` 含 `final int? exact = saveArgs.charOffset;`，而 BUG-5655 把进度收进 `ReaderProgressStore` 后该方法体已换形（`fushi/lib/src/pages/implementations/reader_fushi/navigation.part.dart` 的 `_persistPosition`），守卫没跟上。
  - `fushi/test/media/audiobook/lyrics_sliding_window_test.dart:288` 用 `    final bool navigationReveal =` 作 `_onCueChanged` 切片的右界，`develop` 上 `_onCueChanged` 里已没有这一行（`fushi/lib/src/pages/implementations/reader_fushi/audiobook.part.dart`），切片右界找不到。
  - 两条在 local 与 self-linux 上都红（dist_test「red on both: real red」）。
- **[ ] ① 未修复** — 需要对照 BUG-5655 / BUG-4202 的原意判断：守卫过期就按现状改锚点与断言；若是行为回归就修代码。不在 G6 范围（G6 未触碰这两处代码）。
- **[ ] ② 未加自动化测试** — 两条守卫本身就是测试，改好即可。
- **备注**：发现于 PR #4877 的定向批（阅读器页合并语料全部消费方 149 个套件）。
