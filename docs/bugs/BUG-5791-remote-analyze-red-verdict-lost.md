## BUG-5791 · 远端跑的 analyze 有 issue 时，结论行「N issues found.」传不回来
- **报告**：2026-12-02（调度器 PR #4794 等价核对：拆分 analyze 的 `test` 一份在 self-mac 上跑完、退 1、带回了那条 issue，却没有「1 issue found.」，被判「no verdict」，整次只能写 Analyze incomplete）
- **真实性**：✅ 真 bug。
  - flutter analyze 有 issue 时，结论行「N issues found. (ran in …)」由 flutter_tools 的 tool exit 写到 **stderr**（没有 issue 时「No issues found!」在 stdout）。
  - `fushi/tool/dist_test/worker_analyze.sh`（修复前）只把分析器的 stdout 当作业输出，stderr 照原样留在 worker 的 stderr 上；发起端 `fushi/tool/sched/sched_remote_ssh.dart` `_run` 把 worker 的 stderr 当诊断，只写守护进程日志（`log(line)`）、不进作业输出（`onLine` 只收 stdout）。
  - 于是远端 analyze 一旦有 issue，发起端看到的输出就缺这一行；本机跑同一条命令两路都看得到。证据：`sched-eq/.codex-test/dist/20261202-145734-da9b/analyze.self-mac.log` 只有「Analyzing test...」和那条 issue。
  - 同一类的 build worker（`worker_build.sh`）早已把命令的两路都并进日志，不受影响。
- **[x] ① 已修复**（PR #4794）— `worker_analyze.sh` 让分析器的 stderr 按顺序并入它的 stdout（`2>&1`）：作业输出就是在终端上看到的样子。worker 自己的诊断行（内存、存活标记等，`worker_proc.sh`）仍走 stderr。
- **[x] ② 已加自动化测试** — `fushi/test/tools/dist_shim_test.dart`「worker_analyze.sh」：假分析器把结论写到 stderr，worker 的 stdout 最后一行就是它。
- **备注**：拆分 analyze 判「一份有结论」要求看到分析器自己的结论行（`heavy_analyze_split.dart` `heavyAnalyzePartConcluded`），所以这个缺口在拆分时必然暴露；不拆的远端 analyze 以前也只是少打一行，退出码照旧正确。
