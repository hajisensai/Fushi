## BUG-6409 · 本机屏幕识别：连续识别时，截图还在解码，会话就可能被空闲计时器关掉、又重新加载模型
- **报告**：2026-12-24（托管 CI 上 `fushi/test/ocr/local_screen_ocr_test.dart`「idle timer never closes the session under a running recognition」红；尚无用户报告）
- **真实性**：✅ 真 bug。`fushi/lib/src/ocr/local_screen_ocr.dart` 的 `recognize` 先在后台解码截图，解完进 `recognizeRgba` 才取消空闲计时、记为使用中。解码比计时剩下的时间久时，会话在马上要用之前被关掉。识别中的会话不会被关，后果是这一次要重新加载模型。
- **[x] ① 已修复** — 解码也算使用中：`recognize` 与 `recognizeRgba` 都经 `_whileInUse`。
- **[x] ② 已加自动化测试** — 上面那条用例；修复前解码慢于 40 毫秒就红，修复后与解码快慢无关。
- **备注**：
