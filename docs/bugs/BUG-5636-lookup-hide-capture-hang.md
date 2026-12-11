## BUG-5636 · 游戏制卡抓帧无上限且查词卡隐藏阻塞平台线程
- **报告**：2026-12-02（外部 PR #4683，creeperboo）
- **真实性**：✅ 真 bug。原安装的 `mineEntry` 于 18:53:40 收到后无回执；18:53:47 点卡外进入
  `GlobalLookupWindow::Hide()` 的同步 `ShowWindow(SW_HIDE)`，主线程 3 秒未恢复，随后全系统鼠标点击
  阻塞（单份 dump 推断，未复现）。采样循环对失败帧无限 `continue`，句音时长未定时可跑到 64 帧
  （`fushi/lib/src/mining/galgame_window_gif.dart` `sampleWindowAnimationFrames`），违反注释声明的
  8 秒墙钟上限（隔离诊断版实测：旧算法在时长未定且候选帧更多时约 23.5 秒）。
- **[x] ① 已修部分**（PR #4683 集成时只收根因明确的部分）——
  - 动图采样每开一帧前核对 `kGalAnimatedMaxDuration` 墙钟上限，到点收口并释放 lease / 临时目录；
    不给在途抓帧加 Dart 侧超时。
  - `_handleMineBridge` 的回执收尾移进 `finally`：`MineFailureNotice.settle` 或 `resolveBridge` 自身抛异常也
    照样回执，按钮不会停在忙碌态。
  - JS 诊断只记录 handler、词条和载荷字符数，不再把几十万字符的词典 HTML 拼进日志。
- **[ ] ① 余项（根因未查清，未修）**——
  - `ShowWindow(SW_HIDE)` 卡在谁身上：哪个跨进程 / 跨线程窗口（WebView2 浏览器进程？DWM？）没有处理
    同步消息。PR 原方案「保持可见、停到虚拟桌面外」未并入：查词窗与 WebView2 隐藏后一直 visible，
    改了 `IsShowing` / `ReparkOffscreenIfParked` / DPI 改位的语义，且 `SetWindowPos` 同样要向子窗同步
    发消息，能否避开原卡点没有证据；还要评估隐藏后 WebView2 常驻可见的合成 / GPU 开销。
  - 原生 `captureWindow` 丢回复的原因：PR 原方案在 Dart 侧给 `WindowCaptureChannel.captureWindow` 加
    2.5 秒 `.timeout`、给 `mineEntry` 加 12 秒 `runOverlayMineWithDeadline`，原生仍在抓 / 写卡时就回报失败，
    会把成功报成失败、用户重试重复制卡，未并入。根本解是原生端保证每次调用必回（或做成真正的取消：
    取消写卡、释放采集租约）。
  - 动手前按 `docs/agent/galgame-hooking.md` 「0. 硬规则」；需要 Windows 真机 + 游戏复现与卡死时的 dump。
- **[x] ② 已加自动化测试** ——
  `fushi/test/mining/gal_window_gif_duration_wiring_test.dart`（失败帧不断时仍受墙钟上限、释放租约与临时
  目录）、`fushi/test/lookup/global_lookup_mine_bridge_guard_test.dart`（回执在 `finally`、无 Dart 侧期限）、
  `fushi/test/lookup/global_lookup_log_payload_guard_test.dart`。
