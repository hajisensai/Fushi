## BUG-5787 · 拆分 analyze 的一份带几十条路径：每条路径各编一遍 fushi_lints 插件、各开一个分析驱动，空等二十多分钟后撞 16 GB 上限
- **报告**：2026-12-02（调度器 PR #4794 在私有守护进程上做等价核对时发现：lib-rest 一份跑了 1711 s，在 16384 MB 上限处 OOM；test-rest 一份在本机空等 20 分钟才开始分析）
- **真实性**：✅ 真 bug。
  - 根因在 `fushi/tool/test_flow/heavy_analyze_split.dart`（修复前的 `heavyAnalyzeParts` / `kHeavyAnalyzeRestPart`）：lib/ 去掉 media、pages 之后的「其余」和 test/ 的「其余」，各自作为一份、把几十个子目录与顶层文件当成一串路径交给 `flutter analyze <paths>`（lib-rest 56 条，test-rest 67 条）。
  - analysis server（Dart 3.14）里，命令行给的每条路径都是一个独立的 context root：各有自己的分析驱动，各自把这些文件 import 到的库重新解析一遍；fushi_lints 插件也按 context root 各生成、各编译一份（`analysis_server` `plugin_watcher.dart` `_addPlugins` 以 `contextRoot.root.path` 命名插件包，`plugin_manager.dart` `_uniqueDirectoryName` 再按路径取 md5 作目录），每份约 40 s，一个接一个编，还各跑一个插件 isolate。
  - 实测（`%LOCALAPPDATA%/.dartServer/.plugin_manager` 各目录 `pubspec.yaml` 的时间与插件路径）：lib-rest 所在的 `analyze-2-<键>` 路径 13:03–13:37 编了 43 次插件，之后「Analyzing 51 items」，内存涨过 16 GB，`Could not start thread` / `Out of memory`；test-rest 所在的 `analyze-0-<键>` 路径 13:36–14:01 编了 29 次还没编完。只给一个目录的份（lib-media、lib-pages、test-media 等）各只编 1 次，几分钟跑完。
  - 不是全机共用的锁或串行：同一个 server 自己按 context root 逐个编。
- **[x] ① 已修复**（PR #4794）— 一份只是一个分析根：`heavyAnalyzeParts` 返回 `List<String>`，每份就是 fushi/ 的一个顶层目录（`hook`、`integration_test`、`lib`、`test`、`tool`……，从 checkout 读，被 `analysis_options.yaml` 整个排除的不算），类型上就表达不了「一份多条路径」。lib/、test/ 自己有顶层文件（`lib/main.dart`、`test/flutter_test_config.dart`），只有目录本身作一个根才盖得住，所以不再往下拆。fushi/ 顶层若有 Dart 文件则不拆、整次跑。heavy.dart 的 `_splitAnalyze` 每份只传一个目录。
- **[x] ② 已加自动化测试** — `fushi/test/tools/heavy_analyze_split_test.dart`：每个含 Dart 的顶层目录一份、不含子路径；顶层有 Dart 文件时不拆；本仓库拆出的每份都是单个目录。
- **备注**：每份的内存由它的 import 闭包决定（含 `lib/main.dart` 的 lib 一份接近整次），记账按该份实测（`heavy_history.dart` `heavyLocalBook`、`sched_model.dart` `schedBookMbOn`），没测过的用整次 analyze 的实测作先验。旧的 `analyze-<槽号>-<键>` 下多出来的插件目录留在 `.plugin_manager` 里，不影响正确性，可以随手清。
