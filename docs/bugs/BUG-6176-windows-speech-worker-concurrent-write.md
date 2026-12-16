## BUG-6176 · Windows 系统语音工作进程并发请求时 write 撞上 flush 的 bound 状态，两个请求一起失败
- **报告**：2026-12-15（PR #5244 合并前真 app 复测发现：英语查词点 ♪ 时 TTS 兜底合成失败，弹窗报「暂无发音」）
- **真实性**：✅ 真 bug。Windows 离屏 runner 里英语查词（自动发音 + 手点 ♪）同时发出两条系统语音请求，日志
  `WindowsSpeechWorkerUnavailable(socket write failed: Bad state: StreamSink is bound to a stream)`，两个请求一起落空，
  另外一条被判失败的应答 Completer 没人在听，成了未处理异步错误。根因 `fushi/lib/src/utils/misc/windows_speech_worker.dart:281`
  （修复前）：每个请求 `socket.write` 后 `await socket.flush()`，IOSink 的 flush 完成前 sink 处于 bound 状态，第二个请求此时
  `write` 抛 StateError → `_kill` 把在途的第一个请求也判失败；第一个请求还停在 `await flush()`、没开始等应答，它的
  Completer 被 `_failPending` completeError 时无人监听。PR #5244 让英语查词默认走系统语音兜底后，普通用户点一次 ♪ 就会撞上。
- **[x] ① 已修复** — `request()` 只 `write` 不 `flush`（发送失败由连接的 onError / onDone → `_kill` 报给在途请求）；登记应答
  与开始等待之间不再有 await，失败不会落到无人监听的 Completer 上。
- **[x] ② 已加自动化测试** — `fushi/test/utils/windows_speech_worker_concurrency_test.dart`（真 loopback socket 扮工作进程，
  三个并发请求全部成功、只起一个进程）；真 app 证据见 `fushi/integration_test/en_lookup_tts_fallback_verify_itest.dart`。
- **备注**：与 BUG-6177（stderr 解码）同一轮复测发现。修复后真 app 复测（Windows 离屏 runner，`en_lookup_tts_fallback_verify_itest.dart`）退出码 0、`+1: All tests passed!`；证据 `D:\fushi-wt\verify-evidence\pr5244-en-audio-20261215\`（`tts-fallback.json`、`screenshots/`、合成出的 `tts_term_audio.wav`）。
