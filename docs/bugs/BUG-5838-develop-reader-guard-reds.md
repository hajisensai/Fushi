## BUG-5838 · develop-reader-guard-reds
- **报告**：2026-12-04（G6 拆阅读器 State 跑阅读器页语料全部消费方时发现；不是 G6 引入）
- **真实性**：✅ 真红，`origin/develop` 上即红（两处被切片的源码串在 `develop` 的 `fushi/lib` 里一处都没有，`git grep` 为空）：
  - `fushi/test/pages/reader_fushi_vertical_test.dart`「position save preserves the precise same-section anchor…」断言 `_persistPosition` 含 `final int? exact = saveArgs.charOffset;`，而 BUG-5655 把进度收进 `ReaderProgressStore` 后该方法体已换形（`fushi/lib/src/pages/implementations/reader_fushi/navigation.part.dart` 的 `_persistPosition`），守卫没跟上。
  - `fushi/test/media/audiobook/lyrics_sliding_window_test.dart:288` 用 `    final bool navigationReveal =` 作 `_onCueChanged` 切片的右界，`develop` 上 `_onCueChanged` 里已没有这一行（`fushi/lib/src/pages/implementations/reader_fushi/audiobook.part.dart`），切片右界找不到。
  - 两条在 local 与 self-linux 上都红（dist_test「red on both: real red」）。
- **[x] ① 已修复**（c820eb94ea）— 对照 BUG-5655 / BUG-4202 原意是守卫过期、不是行为回归：`_persistPosition` 的精确锚改由进度会话提交，守卫改锚到会话提交处；`_onCueChanged` 的右界改用方法体本身；顺带 `vn_shell_smoke_test` 的 VN 搜索切片只切 `scrollToSearchMatch` 本成员。
- **[x] ② 自动化测试** — 三条守卫本身即测试，改后在合并 PR #4877 的定向批里转绿。
- **备注**：发现于 PR #4877 的定向批（阅读器页合并语料全部消费方 149 个套件）。
