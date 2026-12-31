## BUG-6950 · 改一行就把没受影响的测试全部重跑
- **报告**：2026-12-31（用户：怎么干活这么慢，根本性优化）
- **真实性**：✅ 真 bug。两处根因：
  1. 绿结果只有一个 key：`fushi/tool/heavy.dart` `_resultCacheKey` 用整棵工作树的 tree 对象加整条命令，树里任何一个字节变了，整批测试都不命中。本机 171 轮分发测试共 12712 份次，不同文件只有 2401 份。
  2. `fushi/test/flutter_test_config.dart:8` 起直接 import 应用本体（经 `install_restricted_features.dart` 到约 4000 个应用源文件），`test/` 下 7264 份测试的编译闭包全都含整个 `fushi/lib`；其中 2161 份自己根本没引用应用。
- **[x] ① 已修复** — 逐份测试记绿结果：编译闭包开跑前算，运行时看过什么由系统调用实录（`suite_reads.c`），查询时拿当前的树重新回答；跟不住的一律不记。`test/tools/` 换成不带应用的空配置。做法见 `docs/agent/heavy-lease.md` 第 6 节。
- **[x] ② 已加自动化测试** — `suite_inputs_test.dart`（每类输入各改一次）、`suite_results_test.dart`（什么记、什么不记）、`suite_reads_test.dart`（真起进程验证记录）、`dart_directives_test.dart`、`sched_dist_job_test.dart`「suites with a green that holds」。
- **复核补的洞**（都会把该红的当绿的，每个都有用例）：原生库漏了 Cargo path 依赖（`fushi_ffi_core` 改了四个库照样命中）；登记的资产被删；`<链接>/..` 与「经链接问不存在」漏记；libc 的加固变体（`__realpath_chk` 等）没接管；整目录搬走后里面的内容不算输入；`git grep --cached`、`ls-files -sz` 被当成只列文件名；索引与工作树不同时按索引列文件；注解参数里的 `<` / `>` 吃掉后面的 import；自建路径丢了「当时不存在」；hook import 的文件不算输入。
- **备注**：其余约 1700 份不引用应用、散在各业务目录的测试仍受根因 2 影响，要把应用的套件级默认从共享配置里拆出来才行，需要一次全量验证。
