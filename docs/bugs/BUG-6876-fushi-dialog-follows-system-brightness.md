## BUG-6876 · 系统浅色、应用深色时，确认框正文是深字压深底
- **报告**：2026-12-25（用户：引导页截图两张，「修一下」「弹框颜色也不对」）
- **真实性**：✅ 真 bug。`fushi/lib/src/utils/components/glass/fushi_glass_scope.dart` 的 Fushi 分支没给 `GlassThemeData.brightness`（Apple 分支给了）。玻璃库只认 Flutter 自带的 CupertinoTheme，看不见本 app 的 cupertino_ui 主题，于是退回系统明暗取字色。
- **[x] ① 已修复** — 两个分支都把应用主题的明暗交给库。
- **[x] ② 已加自动化测试** — `fushi/test/widgets/fushi_m3e_overlays_test.dart`：两套设计 × 明暗，系统明暗取反，正文字色跟应用走。
- **备注**：弹框的面与主按钮颜色是另一个问题（BUG-6501，PR #5837）。
