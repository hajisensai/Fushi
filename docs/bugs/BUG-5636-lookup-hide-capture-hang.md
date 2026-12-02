## BUG-5636 · 游戏制卡抓帧无上限且查词卡隐藏阻塞平台线程
- **报告**：2026-12-02（用户：）
- **真实性**：✅ 真 bug。原安装的 `mineEntry` 于 18:53:40 收到后无回执；18:53:47 点卡外进入
  `GlobalLookupWindow::Hide()` 的同步 `ShowWindow(SW_HIDE)`，主线程 3 秒未恢复，随后全系统鼠标点击
  阻塞。抓帧通道没有 Dart 最终期限（`window_capture_channel.dart:66`），采样循环对失败帧无限
  `continue`，句音时长未定时可跑到 64 帧（`galgame_window_gif.dart:236`），可长期占住唯一 capture
  queue。隔离诊断版实测：正常任务队列与目标模式解析均 <1 ms，10 帧占约 3.2 秒；旧算法在时长未定
  且候选帧更多时约 23.5 秒，违反注释声明的 8 秒上限。
- **[x] ① 已修复** —
  - 抓帧 MethodChannel 增加 2.5 秒调用期限；动图采样改为真实 8 秒墙钟上限，连续 2 帧失败立即停止
    并释放 lease/临时目录。
  - `mineEntry` 桥增加 12 秒最终回执期限和 `finally` 回执收尾，超时返回可区分的“画面捕获超时”。
  - 查词锚窗和投影窗的关闭、截图暂停改为先清逻辑状态再移到虚拟桌面外，恢复时直接移回保存矩形；
    DPI / 分辨率变化时停放窗继续停在新虚拟桌面外。
  - JS 诊断只记录 handler、词条和载荷字符数，不再拼接几十万字符的词典 HTML。
- **[x] ② 已加自动化测试** —
  `window_capture_channel_test.dart`、`gal_window_gif_duration_wiring_test.dart`、
  `gal_hook_mining_coordinator_test.dart`、`overlay_mine_deadline_test.dart`、
  `global_lookup_offscreen_repark_guard_test.dart`、`global_lookup_mine_bridge_guard_test.dart`、
  `global_lookup_log_payload_guard_test.dart`。定向 67 项通过。
- **备注**：正式安装版配合隔离数据根，ZATO 连续 10 次游戏制卡均在 3.99～4.35 秒内返回 queued，
  Fushi 与游戏进程持续响应；真实点击查词卡外后 hide/show 路径正常完成，再次查词可恢复，期间
  `hang_watchdog.log` 无新增 3 秒主线程停顿。Windows Release 构建和正式替换均已完成。
