## BUG-6871 · Mac 没装 JDK 却被当成能编译 Java，合并门在它上面必红
- **报告**：2026-12-25（PR #5859 的合并门第 5 组，`direct_anki_provider_contract_test` 在 `self-mac` 上红：Unable to locate a Java Runtime）
- **真实性**：✅ 真 bug。测试外移后，编译 Java 的测试按 `jdk` 能力派发，能力只看 PATH 上有没有 `javac`（`fushi/tool/dist_test/worker_slot.sh` `runnable`、`fushi/tool/sched/sched_exes.dart` `_runnable`）。macOS 自带一个 `/usr/bin/javac` 占位程序，没装 JDK 也查得到，一跑就报没有 Java。
- **[x] ① 已修复** — 两处探测都真跑一次 `javac -version`，跑得起来才算有；报「Unable to locate a Java Runtime」的批次算机器缺能力，自动换一台（`fushi/tool/test_flow/dist_plan.dart` `faults`）。
- **[x] ② 已加自动化测试** — `fushi/test/tools/sched_node_abilities_test.dart`：跑不起来的 `javac` 两处探测都不算有，跑得起来都算有；这句报错判为机器缺 `jdk`。
- **备注**：远端机器的探测脚本随 develop 自动更新，合入后才在各机器生效。
