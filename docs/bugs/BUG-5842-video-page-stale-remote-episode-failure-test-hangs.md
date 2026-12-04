## BUG-5842 · video-page-stale-remote-episode-failure-test-hangs
- **报告**：2026-12-05（第 3 批收口全量测试中发现，非用户报告；develop 基线 0dde208e44 上同样红）
- **真实性**：✅ 真（develop 已有，非第 3 批引入）。`fushi/test/pages/video_page_load_failures_test.dart:200`「作废的远端换集失败不置失败态，最新一程失败仍报」：`pumpRealUntil` 20 秒内等不到条件成立，本机与 self-linux 都红。根因未定位：需查视频页远端换集的「作废一程」判定（`fushi/lib/src/pages/implementations/video_fushi_page.dart` 换集加载序号）是否还在把最新一程的失败态落出来。
- **[ ] ① 未修复** — 先在 develop 尖端复现，沿换集加载序号定位根因。
- **[ ] ② 未加自动化测试** — 现有用例即回归测试，修好后转绿即可。
- **备注**：第 3 批收口分支 `b3-close` 与 develop 基线均红。
