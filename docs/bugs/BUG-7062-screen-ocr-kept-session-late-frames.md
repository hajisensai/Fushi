## BUG-7062 · screen-ocr-kept-session-late-frames
- **报告**：2027-01-01（应用内反馈 5n65fSsF8p：Android 14，开着「保持截屏会话」，在 PPSSPP 里第一次识别正常，之后每次都提示截屏失败；关掉该选项就正常）
- **真实性**：✅ 真 bug（沿代码路径定位，没有安卓真机复现）。`ScreenOcrService.java` `newImageReader` 的取帧回调在定格后（`captureDone`）直接返回，不取走也不归还到达的帧。游戏画面一直在动，从定格到主线程摘掉 surface 之间还会来几帧，占满 ImageReader 仅有的 3 个槽。会话保持时下一次截屏复用同一个 ImageReader，系统没有空槽就不再出帧，等到超时只能报失败。画面静止时没有多余的帧，所以平时不出现；每次重新授权会新建 ImageReader，也不出现。
- **[x] ① 已修复** — 「还收不收帧」收进 `ScreenOcrFrameSlot`：定格之后到达的帧照样取走并立即归还，下一次截屏从空槽开始。
- **[x] ② 已有自动化测试** — `fushi/android/app/src/test/kotlin/app/fushi/reader/ScreenOcrFrameSlotTest.kt`「framesArrivingAfterTheFreeze…」；`fushi/test/floating_ball/screen_ocr_launch_latch_guard_test.dart` 守住回调交给槽处理。
- **备注**：需要安卓真机开着保持会话、对着一直在动的画面连续识别两次确认。
