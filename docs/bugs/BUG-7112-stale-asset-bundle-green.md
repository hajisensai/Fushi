## BUG-7112 · 删了资产后测试仍对着旧资产包跑绿，还记进共用缓存
- **报告**：2027-01-02（issue #6301，外部 PR #6389 审查）
- **真实性**：✅ 真 bug。flutter_tools 3.50.3 `commands/test.dart` 的 `_needsRebuild` 只认「新清单里的文件不在或更新」「主包 pubspec 更新」；登记目录里只少了文件、依赖的 pubspec 变了、锁文件换了依赖版本时都不重打包，测试就读着旧的 `build/unit_test_assets`。绿结果按「树 + 命令」记（`fushi/tool/heavy.dart` `_Heavy.settle`），别的工作树直接拿去用。节点同样中招：`worker_prepare.sh` 的 `git clean` 保留被忽略的 `build/`。
- **[x] ① 已修复** — PR #6389 加清单核对（两处缓存键升 v4），之上的修复：
  - 开跑前就让它重打：本机 `suite_inputs.dart` `renewStaleBundle`（查逐份缓存时与落盘前），节点与本机备用检出 `worker_cache.sh bundles`（prepare 时）。
  - 外派的绿不看本机磁盘，只认记录带回的清单；没带回就不记，不用本机磁盘代替（`SuiteInputs.observe`、`greenBundleProblem`）。有批次在本机、有批次外派的作业仍核对本机磁盘。
  - 检出根一律用 `_repoRoot`；`dart test` 没有资产包，不核对。
- **[x] ② 已加自动化测试** — `suite_inputs_test.dart`、`suite_results_test.dart`、`suite_bundle_test.dart`、`suite_reads_collect_test.dart`、`dist_cache_test.dart`、`heavy_result_cache_test.dart`
- **备注**：Windows 真实检出（反斜杠根，826 项资产）验过：清单一致时不拦；移走一个资产后报出它，并让下一次 `flutter test` 重打。
