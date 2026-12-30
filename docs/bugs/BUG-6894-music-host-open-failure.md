## BUG-6894 · 互联音乐切歌或预排取流失败抛出未处理异常
- **报告**：2026-12-30（排查互联音频切歌闪退时从设备日志发现）
- **真实性**：✅ 真 bug。原 fushi/lib/src/media/music/mpv_music_output_backend.dart:181 直接等待 host 签票，异常类型与 :871、:973、:1421 捕获的 MusicPluginStreamUnavailable 不一致。设备日志显示 openPair 收到 session_closed、replaceNext 收到 unreachable，均进入 UncaughtZone。
- **[x] ① 已修复** — 在互联取流边界转换异常，保留栈，使用通用错误文案保护私密路径。当前曲走既有失败处理，过时请求作废，预排失败不打断当前曲。
- **[x] ② 自动化测试** — fushi/test/media/music/music_mpv_plugin_stream_real_test.dart 使用真实 libmpv 和回环音频服务，模拟上述失败及连切。
- **备注**：待 Android 真机复测。原生崩溃另案跟进。
