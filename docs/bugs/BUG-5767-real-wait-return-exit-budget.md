## BUG-5767 · 测试里以 `return` 跳出（或墙钟出口写在循环体里）的预算封顶真实时钟等待，存量 36 个文件 39 处
- **报告**：2026-12-02（来源：#4785 第四轮复审「墙钟等待守卫把循环体里的采样语句当驱动」，分支 fix/devreds-nits-reader-media）
- **真实性**：✅ 测试侧缺陷，与 `real_async_wait_ratchet_guard_test` 已清零的那一类相同：等待按「N 轮 / N 秒内做完」封顶，
  整机满载时后台慢一点就判红（或静默返回后由后面的断言判红）。守卫原先只认以 `break` 跳出、墙钟写在循环条件里的形态；
  这轮按结构收紧（出口里有一项读墙钟且不止这一项即算；`return` 与 `break` 同样是出口；记录观测值的 `add` 不再算驱动）后
  新认出 39 处，例：`fushi/test/media/manga/manga_series_page_download_first_test.dart` 的 `_pumpUntil`（60×50ms 静默返回）、
  `fushi/test/media/video/download/video_download_pipeline_service_test.dart` 的 3 秒墙钟等待、
  `fushi/test/srs/srs_device_trust_test.dart` 的 `_pumpUntil`（200 轮）。
- **[ ] ① 未修复** — 方案：本地等待 helper 的体改成调 `test/helpers/real_until.dart` 的 `untilReal` / `untilRealAsync`，
  testWidgets 里改调 `pump_real_until.dart` 的 `pumpRealUntil`（只看状态，墙钟只是挂死兜底、到点报 what），调用点不动；
  改完一个文件就把 `real_async_wait_ratchet_guard_test.dart` 的 `_ledger` 登记数改成现状（清零删行）。
- **[x] ② 已加自动化测试** — `real_async_wait_ratchet_guard_test.dart` 的账本对账（新增或变多即红）与自检用例
  （采样 `add` 的墙钟轮询、体内墙钟出口、`return` 跳出都判中；往外部对象推一步仍算驱动）。
- **备注**：不改产品代码。复审点名的 3 处（`music_mpv_backend_real_test` 两处、`music_crossfade_real_test` 一处）已在本分支改完。
