## BUG-6177 · Windows 系统语音工作进程 stderr 按 UTF-8 严格解码，中文系统上成未处理异步错误
- **报告**：2026-12-15（PR #5244 合并前真 app 复测发现）
- **真实性**：✅ 真 bug。中文 Windows 上 runner 日志出现 `FormatException: Missing extension byte (at offset 246)`，栈指向
  `WindowsSpeechWorker._start` 里的 `Stream.join`。根因 `fushi/lib/src/utils/misc/windows_speech_worker.dart:356`（修复前）：
  `process.stderr.transform(utf8.decoder).join()` 用严格 UTF-8 解 PowerShell 的 stderr，而 PowerShell 按控制台代码页（936）
  写；这个 Future 在进程一起来就建好、只有异常退出才有人 await，所以正常运行中解码一失败就是未处理异步错误（debug 下
  进 FlutterError、集成测试直接判红）。
- **[x] ① 已修复** — 新增 `decodeWindowsSpeechStderr`：收齐字节后按 `systemEncoding` 解码，任何失败都折成一行说明文字，
  这个 Future 永不失败；异常退出时照旧把 stderr 记进错误日志。
- **[x] ② 已加自动化测试** — `fushi/test/utils/windows_speech_worker_concurrency_test.dart`「stderr in the console code page」
  （GBK 字节跨块到达，不抛、不留未处理错误）。
- **备注**：与 BUG-6176 同一轮复测发现。修复后真 app 复测（Windows 离屏 runner，`en_lookup_tts_fallback_verify_itest.dart`）退出码 0、`+1: All tests passed!`；证据 `D:\fushi-wt\verify-evidence\pr5244-en-audio-20261215\`（`tts-fallback.json`、`screenshots/`、合成出的 `tts_term_audio.wav`）。
