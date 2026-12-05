## BUG-5842 · video-page-stale-remote-episode-failure-test-hangs
- **报告**：2026-12-05（第 3 批收口全量测试中发现，非用户报告；develop 基线 0dde208e44 上同样红）
- **真实性**：✅ 真（develop 已有，非第 3 批引入）——但是**测试**的等待条件错，不是实现回归（见 ①）。`fushi/test/pages/video_page_load_failures_test.dart:200`「作废的远端换集失败不置失败态，最新一程失败仍报」：`pumpRealUntil` 20 秒内等不到条件成立，本机与 self-linux 都红。根因未定位：需查视频页远端换集的「作废一程」判定（`fushi/lib/src/pages/implementations/video_fushi_page.dart` 换集加载序号）是否还在把最新一程的失败态落出来。
- **[x] ① 已修复**（bfa4bffa6e，第 4 批收口清 develop 全量真红时）— 根因 `fushi/test/pages/video_page_load_failures_test.dart` 该用例：b906b2a46b 把「轮数封顶等待」改成只看状态后，它 `driveUntil(() => hooks.debugLoadFailed)` 等的是作废那一程的失败**置**失败态——正确实现恰恰不置，于是条件永不成立、20 秒超时。改成等「页面已接住这一程的失败」（错误日志里出现这一程新增的 `VideoFushi.remoteEpisode` 条目；页面接住失败时先记日志、再在同一同步段里判作废），之后断言 `debugLoadFailed` 仍为假。实现（`_openRemoteEpisode` 按这一程 `isCurrent` 判作废）无需改。第 6 批 h7-s4 在 integration/batch6 尖端 240474876a 复核：该文件 exit 0，3 个用例全绿。
- **[x] ② 已加自动化测试** — 现有用例即回归测试（已转绿）。
- **备注**：第 3 批收口分支 `b3-close` 与 develop 基线均红。
