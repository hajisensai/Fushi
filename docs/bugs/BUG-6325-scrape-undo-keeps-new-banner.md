## BUG-6325 · 撤销刮削写回后，原来的横幅没有还原
- **报告**：2026-12-22（#5376 审查报告第 6266 条；修复取自 #5421）
- **真实性**：✅ 真 bug。`fushi/lib/src/media/metadata/book_metadata_scrape_facade.dart` 的撤销只在执行前没有横幅时清掉新图；原来有横幅就直接跳过，留下新刮的那张。游戏刮削（`packages/fushi_engine/lib/mining/metadata/galgame_scrape_snapshot.dart`）根本不记横版背景，撤销后同样留着。
- **[x] ① 已修复** — 换图前先备份现在那张，备份不下来这次就不换。撤销时确认当前图仍是当时写入的那张，再还原备份或清掉；用户之后换过的保留。备份已过期时在动手前就报失败，不留下改了一半的条目。
- **[x] ② 已加自动化测试** — `fushi/test/ops/op_undo_book_metadata_test.dart`、`fushi/test/ops/op_undo_games_dictionary_test.dart`、`packages/fushi_engine/test/mining/metadata/galgame_scrape_snapshot_test.dart`。
- **备注**：备份保留 30 天，与封面撤销备份相同。升级前的旧撤销记录没有横幅备份，行为不变。游戏条目在刮削后又换过横幅时整次撤销都会拒绝，与封面被换过时的规则一致；书则只保留横幅、其余照常撤销。
