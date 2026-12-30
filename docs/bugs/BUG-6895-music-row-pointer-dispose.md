## BUG-6895 · 曲目行被移除后抬手触发已销毁状态更新
- **报告**：2026-12-30（排查互联音乐切歌时从设备日志发现）
- **真实性**：✅ 真 bug。fushi/lib/src/pages/implementations/music/music_track_row_surface.dart:509 按下后的事件仍会沿原命中路径送达，:432 在行销毁后继续 setState，真机两次出现空值异常。
- **[x] ① 已修复** — 在行交互状态的公共刷新入口检查生命周期。
- **[x] ② 自动化测试** — fushi/test/widgets/fushi_scroll_motion_hover_test.dart 覆盖保持按压移除行后抬手和取消。
- **备注**：待 Android 真机复测。该异常与原生崩溃分开追踪。
