## BUG-6089 · 网页关掉菜单目标时「关闭其他」误关所有标签
- **报告**：2026-12-12（反馈 6WiEjjl5mr，HBK-AUDIT-236）
- **真实性**：✅ 真 bug。`fushi/lib/src/pages/implementations/fushi_web_browser_page.dart:2069-2073` 的菜单可能持有已自行关闭的弹窗，原 `fushi/lib/src/web_browser/tabs/web_browser_tabs_controller.dart:212-216` 先关掉所有与其不同的标签，再尝试激活失效目标。
- **[x] ① 已修复** — 控制器在批量关闭前校验保留对象是否仍属当前会话。失效请求不变更标签、最近关闭栈或持久会话。
- **[x] ② 已加自动化测试** — `fushi/test/web_browser/web_browser_tabs_controller_test.dart` 模拟目标自行关闭后调用关闭其他，核对剩余页、前台页、最近关闭和落盘内容。
