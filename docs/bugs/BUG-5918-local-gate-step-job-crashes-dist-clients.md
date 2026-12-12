## BUG-5918 · local_gate 经 StepProcesses 起 dist_test 客户端：analyze 与 tests 客户端运行中崩溃
- **报告**：2026-12-07（修 BUG-5916 跑 PR #5003 的 local_gate 时查出）
- **真实性**：⚠️ 现象确定，根因未定位。PR #5003 的 7f5a13a351 为过 `step_processes_guard_test`，把 `fushi/tool/local_gate.dart` `_run` 从 `Process.start` 改成了 `inStepProcesses` / `steps.start`（Windows 上每条命令建一个 kill-on-close Job Object，进程在 Job 内创建）。改完后第一次完整运行（e8e0c249ae，`C:\Users\wrds\AppData\Local\Temp\fushi-local-gate\e8e0c249ae11`）里，两个 dist_test 客户端都在运行中死掉：
  - tests 项：`dart tool/dist_test.dart --files-from=…` 跑到 5 分 26 秒时退出码为 `-1073740791`（0xC0000409，Dart VM abort）。时间点正好是调度器把 t7 派到 self-mac 的那一秒（私有调度器 daemon.log `session s2 (dist_test) closed`），而且 tests.log 里缺了 run.log 已经写出的最后一行。
  - analyze 项：调度器已经记了 `s1/j1 done`，但客户端以 255 退出，local_gate 判为 `no analyzer verdict`。
  
  同一份代码（同为第 35 代私有调度器）在 Job 外直接跑 `dart tool/dist_test.dart` 跑了 25 分钟以上，没有崩。此前 9 次用 `Process.start` 的 local_gate 运行也从未出现这两种退出码。另外排除了一个可能：用 `inStepProcesses` 起一个输出 30 万行的子进程，完整读完，exit 0，所以管道本身没问题。剩下的嫌疑在于 dist_test 客户端（它会自己建 heavy Job，并经 WMI 起调度器 daemon）嵌在 step Job 里时的行为，还没复现定位。
- **[x] ① 已绕开（未根治）** — `_run` 退回 `Process.start`，并在 `step_processes_guard_test.dart` 的 `_allowed` 里登记这一处（新增 `_Why.defect`：已知缺陷的临时豁免，理由指向本 BUG）。local_gate 自己起的命令（pre_push_check / dist_test / bash / node）由命令自己管子进程，dist_test 客户端与 heavy 自带 Job（heavy_job.dart）。
- **[ ] ② 未加自动化测试** — 根治时要补：在 Windows 上用 `inStepProcesses` 起一个会 `joinHeavyJob` 并经 WMI 起 detached 进程的 Dart 客户端，跑到它打印大量输出之后，断言客户端不被杀、退出码为 0。
- **备注**：根治以后把 `_allowed` 里这一条删掉（那张表只该缩不该涨）。
