## BUG-6303 · macOS 音乐共享输出 coreaudio 打不开时没有第二个输出可退
- **报告**：2026-12-22（外部 PR #5467，作者 jiongzzzz214-spec）
- **真实性**：✅ 真 bug（读代码与随包 mpv 源码确认，没有 Mac 实测）。`musicMpvProperties` 在 macOS 把 `ao` 钉死为 `coreaudio`，macOS 27 下它会因通道映射校验返回 `-50` 打不开（同 BUG-3735）；随包 libmpv 已编入 `avfoundation` 却用不上。
- **[x] ① 已修复** — 在 PR #5467 上改成由恢复状态机显式退一级（`musicOutputRecoveryOf`）：共享模式 `coreaudio` 打不开时，默认设备或仍在线的指定设备换 `ao=avfoundation`、设备名改成 `avfoundation/<同一 UID>`；指定设备已经不在才提示并退默认设备。`ao` 恒只写一个：PR 原来写的列表 `coreaudio,avfoundation` 会让 mpv 自己换输出，它只把 UID 交给与 `audio-device` 前缀同名的 AO，用户选的设备会静默变成系统默认设备。`ao` / `audio-exclusive` / `audio-device` 要改两项以上时先放开音轨、写完再选回（`_applyOutputRoute`），`avfoundation` 播放中开独占不会先经过打不开的 `coreaudio` 共享而误报独占不可用。
- **[x] ② 已加自动化测试** — `fushi/test/media/music/music_macos_ao_recovery_bug6303_test.dart`（替身 NativePlayer：设备在线 / 已拔掉 / 默认设备、播放中开独占的下发顺序、预载与断点续播重开）。
- **备注**：同一处顺带修正：恢复时恒 `play: true` 重开，暂停中或交叉淡入预载的曲目会提前出声；没出过声就失败时起点按 mpv 位置取，断点续播会丢；换到下一首时设备重开失败会把上一首从头重放。需要在 macOS 27 真机上确认 `avfoundation/<UID>` 能打开指定设备。
