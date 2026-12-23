## BUG-6344 · Apple 外观选「跟随系统」却是黑白，纯黑系统色还会看不清
- **报告**：2026-12-22（用户「跟随系统色要真正跟随」）
- **真实性**：✅ 真 bug。根因 `fushi/lib/src/models/theme_notifier.dart:2966`（develop 旧行号）把 `system-theme` 直接译成 `monochromeAccent: true`，「跟随系统」在 Apple 外观下恒为黑白，与系统强调色无关；另外给强调色提对比度的循环条件遇到纯黑（tone 0）就不进入，纯黑系统色在深色下仍是黑的。
- **[x] ① 已修复** — `system-theme` 改为原样使用系统强调色（系统不提供时用系统蓝），只在对比度不足 3:1 时调明度；循环条件按明暗方向判断。自选颜色照旧保留。
- **[x] ② 已加自动化测试** — `fushi/test/models/apple_follows_system_accent_test.dart`
- **备注**：
