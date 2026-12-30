## BUG-6901 · 只跳过 Windows 的测试被钉在 Mac 上：Linux 机器闲着不接
- **报告**：2026-12-30（用户：自己的机器跑了快一小时，一片都没帮上；与 BUG-6900 同一轮）
- **真实性**：✅ 真 bug。`skip: Platform.isWindows` 的测试在 Mac 和 Linux 上都能跑，`fushi/tool/test_flow/dist_plan.dart` 的 `scanSuiteRequirement` 却只保留 Windows / macOS，把 Linux 丢掉，整个文件就只剩 Mac 能接。self-mac 内存不够、wight-mac 暂停时，`desktop_tts_linux_test`、`heavy_project_cmake_test`、`dist_worker_watch_test` 等满 10 分钟没人跑，PR #5998 的第 13、14、15 片因此作废，而 self-linux 和云端都能跑它们，GitHub 也正是在 Linux 上跑。
- **[x] ① 已修复** — 只因「Windows 跳过」才需要 Mac 的文件，改成 Mac 或 Linux 任一台跑一次（`SuiteRequirement.linuxForMac`、`DistUnit.linuxToo`，标签 `posix`）。代码里点名 macOS 的、`@TestOn('mac-os')` 的、手工钉选的仍只上 Mac。调度器第 85 代。
- **[x] ② 已加自动化测试** — `fushi/test/tools/dist_plan_test.dart`「only Windows skips it: one run on Linux or macOS」。
