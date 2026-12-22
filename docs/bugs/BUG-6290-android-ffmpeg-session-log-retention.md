## BUG-6290 · Android FFmpeg 处理会话逐行保留诊断并在收尾整串复制
- **报告**：2026-12-22（Android 内存不足报告排查）
- **真实性**：✅ 已确认无界内存路径。third_party/ffmpeg_kit_next_flutter/android/src/main/java/com/arthenica/ffmpegkit/flutter/FFmpegKitFlutterPlugin.java:1055 原先直接转发每行，AAR 的 FFmpegKitConfig.log 会先 AbstractSession.addLog，再调用会话回调。插件 :998 又会调用 getAllLogsAsString，复制整段日志。仅在 Dart 截断已太晚。fushi/lib/src/media/music/music_loudness_scanner.dart:123 只读 Summary 却曾每 100 毫秒产生一行。无法从混淆栈确认具体源文件或是哪个任务触发。
- **[x] ① 已修复** — 在每个 FFmpeg 处理会话回调中，持原生会话自己的日志锁，按字符和条数双预算保留日志头尾。输入探测、命令查询、FFprobe 不走压缩；统计与完成回调不变。Android 默认关闭 Fushi 未消费的逐行事件。响度扫描让逐帧输出走 verbose，保留 Summary。
- **[x] ② 已加自动化测试** — FushiSessionLogWindowTest 覆盖长流、空记录、多个生产者先写后回调、探测与查询输出完整性。music_loudness_scanner_test.dart 核对测量命令。真实 FFmpeg 120 秒合成音频验证响度与真峰值一致。
- **备注**：已验证的是日志无界路径和修复后的容量约束，未在报告设备复现崩溃。
