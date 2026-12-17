## BUG-6232 · 桌面端滚轮在所有页面失效（拖滚动条正常）
- **报告**：2026-12-16（用户：hajisensai，Windows 本机 `D:\APP\Hibiki\fushi.exe`，2026-12-16 03:xx 的构建，进程 14:06 启动，约 21:45 报告）
- **真实性**：✅ 已复现（同一进程内），根因**未定位**——进程随后被自动更新到 `3.4.2-debug.37772` 重启，重启后滚轮恢复，现场丢失。
  - 复现：设置 →「通用」页，真实滚轮下滚 5 格，页面不动；首页 / 侧栏同样不动（用户称所有页面）。
  - 拖滚动条拇指能正常滚动 → `Scrollable` / position 本身没坏，只有滚轮路径失效。
  - 原生层已排除：主窗口上没有覆盖的 Fushi 透明窗（`WindowFromPoint` 落在 `FLUTTERVIEW`）；绕过全部 `WH_MOUSE_LL` 钩子，直接 `SendMessage(FLUTTERVIEW, WM_MOUSEWHEEL, -120, 屏幕坐标)` 3 次，页面依旧不动 → 事件进了引擎，丢在 Dart 侧。`fushi/windows/runner/low_level_mouse_hook.cpp` 的滚轮吞并只在光标压在查词卡 `g_target` 上时生效，与本症状无关。
  - 头号嫌疑：根部补间层 `fushi/lib/src/utils/misc/smooth_wheel_scroll.dart` 的 `_SmoothWheelScrollScopeState._ease`——裁决后先 `p.jumpTo(step.from)` 拉回起点，再由 `DrivenScrollActivity` 补间到目标；若补间不推进（ticker 静音 / activity 被立刻替换 / `_resolving`、`_eases` 状态卡住），表现恰是「滚轮不动、拖拽正常」。同进程里 PageDown（同样走动画）也没反应，与此吻合但不是确证。该文件最后改动在 2026-12-06，重启前后代码无相关差异，倾向是运行若干小时后进入的**状态**而非新回归。
- **[ ] ① 未修复** — 根因未定位，不做猜测性修改。
- **[ ] ② 未加自动化测试** — 待根因确定后补。
- **备注**：再次出现时**不要重启进程**，按以下顺序取证：① 真实滚轮 vs 拖拇指 vs 直投 `WM_MOUSEWHEEL`（脚本思路同上）；② 打开「减弱动态效果」（`fushiMotionEnabled` 为 false 时根部补间整段跳过）看滚轮是否恢复——恢复即坐实在 `SmoothWheelScrollScope`；③ 卡顿黑匣子 / interaction trail 导出滚轮事件序列。
