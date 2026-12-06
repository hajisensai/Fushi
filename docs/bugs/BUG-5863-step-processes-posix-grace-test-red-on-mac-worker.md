## BUG-5863 · step-processes-posix-grace-test-red-on-mac-worker
- **报告**：2026-12-05（第 5 批 local-analyze-crash 流的定向测试顺带撞到：`dart tool/heavy.dart -- flutter test … test/tools/step_processes_test.dart --no-pub`，该 suite 被调度到远端 wight-mac 跑红，本机重跑判「only red on wight-mac」；日志 `.codex-test/dist/20261205-101853-816d/batch-2.wight-mac.*`）
- **真实性**：待查（这条流没改 `step_processes.dart`，红与本次改动无关）。现象：`fushi/test/tools/step_processes_test.dart:153`「one process POSIX: a running group is ended by SIGTERM, a member that ignores it by SIGKILL after the grace」断言 `steps.end(p)` 至少用满 `kStepTermGrace`（5 s），在 macOS worker 上只用了 0.10 s——`fushi/tool/test_flow/step_processes.dart` POSIX 单元的 `endOnce`（约 :477）第一次 `SIGCONT` 探测就判组里已经没人了，即那个忽略 TERM 的成员不在 perl `setpgrp` 建的组里，或者在 SIGTERM 时已经退出。要在 mac worker 上复现后定根因：是测试脚本（mac 的 `/bin/sh` 是 bash 的 POSIX 模式，后台 `&` 子进程所在的组）还是 `_kPerlGroup` 起组的问题；后者会让 mac 节点上的步骤收尾漏杀进程。
- **[ ] ① 未修复** —
- **[ ] ② 未加自动化测试** — 现有用例就是复现用例。
- **备注**：本机（Windows）该用例按 `testOn: 'mac-os || linux'` 跳过，只有 POSIX 节点会跑到。
