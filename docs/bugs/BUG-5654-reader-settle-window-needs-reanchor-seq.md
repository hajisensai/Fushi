## BUG-5654 · 阅读器 settle 时间窗仍是 250ms 时钟判据，待 G3 信封带 reanchorSeq 后改为序号判据
- **报告**：2026-12-01（架构重构 G1 ReadingPositionMachine 遗留项，审计域 reader）
- **真实性**：✅ 真遗留。程序化滚动（三条重锚 commit、跟读 reveal、歌词退出 reveal、跨页句翻页）之后，滚动回传丢弃窗仍按墙钟 250ms 判（`packages/fushi_engine/lib/epub/reading_position_machine.dart:74` `settleWindow`、`:218` `ProgrammaticScrollIssued` 记 `settleUntil`）。时间窗只是近似：WebView 慢（低端机 / 后台节流）时重排尾沿晚于 250ms 照样会被当成用户滚动采样；窗内用户真实的翻页又会被推迟到窗关后补采（BUG-2227 的补采兜住了丢失，但仍有延迟）。根因是 JS 回传的滚动事件不带「这是哪一次程序化滚动的尾沿」的身份，Dart 只能靠时间猜。
- **[ ] ① 未修复** — 根本解：G3 统一 WebView↔Dart 信封给每次程序化滚动发一个 `reanchorSeq`，JS 的 `onReaderScroll` 回传带上它；位置机把 `ProgrammaticScrollIssued` / `ScrollReported` 改为按序号判（尾沿属于已提交的那次程序化滚动就丢，否则采），删除 `settleWindow` 与 `settleUntil`。依赖 G3 信封（`arch/reader-engine-bridge` 本轮做），不在 G1 内做；信封落地后在 G3 之后的那一批里按本条改 reducer。
- **[ ] ② 未加自动化测试** — 届时在 `packages/fushi_engine/test/epub/reading_position_machine_test.dart`「滚动采样」组把时间窗用例改成序号用例。
- **备注**：G1 已把散落在页面里的 `_reanchorClearedAt` 时间戳与 `readerScrollWithinReanchorSettle` 收进位置机，判据只剩一处，换成序号时只改 reducer。
