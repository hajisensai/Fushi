## BUG-5845 · home-dashboard-continue-logo-tile-test-timeout
- **报告**：2026-12-05（第 3 批收口全量测试中发现，非用户报告；develop 基线 0dde208e44 上同样 10 分钟超时）
- **真实性**：✅ 真（develop 已有）。`fushi/test/pages/home_dashboard_page_test.dart`「色块『继续』：合集刮削到 logo 时色块画 logo（反馈 #11）」10 分钟超时。根因未定位。
- **[x] ① 已修复（ef7919a0e1，第 6 批 `arch/b6-bugs-misc` 核对后结案）** — 根因：用例在 `testWidgets` 的假时钟 zone 里调 `untilRealAsync` 等首页封面收尾，真实异步永远推进不到，10 分钟超时。ef7919a0e1 新增 `pumpRealUntilAsync`（`fushi/test/helpers/pump_real_until.dart`）替掉它；同类（testWidgets 里调 untilReal*）由 BUG-5855 盘点、等待棘轮守卫 `real_async_wait_ratchet_guard_test` 钉住。
- **[x] ② 已加自动化测试** — 原用例即回归测试：integration/batch6 尖端 0588ed2bc5 上 `home_dashboard_page_test.dart` 全绿（与 BUG-5844 同批跑）。
- **备注**：develop 已有。
