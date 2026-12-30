## BUG-6877 · Windows 卡顿监视写 dump 时把整个进程冻死
- **报告**：2026-12-25（录更新视频时两次撞上：软件启动后主线程忙了几秒，随后整个进程不再动，只能结束）
- **真实性**：✅ 真 bug。`fushi/windows/runner/crash_dump.cpp` 的 `WriteProcessMinidump` 在自己进程里对活进程调 `MiniDumpWriteDump`。它先挂起其余全部线程，再从进程堆分配内存；被挂起的线程里有一个正握着堆锁，监视线程就永远等不到，进程从此冻死。现场证据：105 个线程里 103 个 Suspended，`hang-<pid>-*.dmp` 0 字节，`hang_watchdog.log` 没有对应的一行（写日志排在写 dump 之后）。用户侧的表现是「卡几秒本来能自己恢复」变成永久无响应；崩溃 filter 走同一个函数，同样可能卡住不退出。
- **[x] ① 已修复** — 先用 `PssCaptureSnapshot` 拍进程快照（写时复制的内存副本 + 各线程上下文），再对快照写 dump，全程不挂起自己的线程。快照拍不出来就记「没写成」，不退回对活进程写的老路。hang dump 与崩溃 dump 共用这一条。
- **[x] ② 已加自动化测试** — `fushi/windows/runner/tests/crash_dump_live_threads_test.cpp`（构建期门禁）：6 个线程不停抢堆锁，同时连写 12 份 dump，核对线程表 / 模块表 / 主线程栈，且别的线程一直在往前走；再真触发一次异常，核对崩溃 dump 带着异常信息。旧实现第一份就冻死（45 s 超时判红），新实现全程不到 1 s。源码守卫在 `fushi/test/widgets/wgc_capture_logging_guard_test.dart`。
- **备注**：Linux 的 `hang_watchdog.cc` 不经 dbghelp，不受影响。
