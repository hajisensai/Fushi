## BUG-5706 · image-chapter-pause-test-wallclock-flake
- **报告**：2026-12-01（用户：架构重构 I3 第 2 轮返修定向验证时发现，arch/audiobook-coordinator）
- **真实性**：✅ 测试缺陷（产品代码无故障）。`fushi/test/media/audiobook/image_chapter_pause_cancel_test.dart:143-161`「取消点 awaitImageChapterPause 自身重入」用真实挂钟等待：第二轮停留在 t≈200 ms 排 1 s 计时器（到点 t≈1200 ms），断言在 t≈1600 ms（`beforeCancel` 200 + `settleAfterCancel` 400 + `pauseWindow` 1000，见 :36-38）读 `secondDone`，只留 400 ms 余量。本机 heavy 负载高时（13 个用例跑了 121 s）计时器回调晚于 400 ms 就红；dist 在 self-linux 重跑同一文件为绿（dist 判「only red on local」）。根因是用真实 `Timer` + `Future.delayed` 断言时序，而不是被测逻辑。
- **[ ] ① 未修复** — 根本方案：这组用例改用 `fake_async`（或给 `AudiobookPlayerController` 注入计时器工厂）驱动停留计时器，按虚拟时间推进断言，不再依赖挂钟余量；同文件其余按挂钟等待的用例一并迁移。
- **[ ] ② 未加自动化测试** — 修复本身就是改这份测试；改完需在高负载下重复跑验证不再抖动。
- **备注**：与 I3 第 2 轮改动无关（片段试听阶段不触及整章停留无片段时的路径，`_resumeMainPlayer` 在 `NoClipPreview` 下与原写法等价）。
