## BUG-5845 · home-dashboard-continue-logo-tile-test-timeout
- **报告**：2026-12-05（第 3 批收口全量测试中发现，非用户报告；develop 基线 0dde208e44 上同样 10 分钟超时）
- **真实性**：✅ 真（develop 已有）。`fushi/test/pages/home_dashboard_page_test.dart`「色块『继续』：合集刮削到 logo 时色块画 logo（反馈 #11）」10 分钟超时。根因未定位。
- **[ ] ① 未修复** — 先查是否同 b3-close 上修掉的「widget 测试正文里关测试库挂死」同类（develop 侧另有等待未在假时钟里推进）。
- **[ ] ② 未加自动化测试** — 现有用例即回归测试。
- **备注**：develop 已有。
