## BUG-6915 · dist-mac-flutter-test-disk-writes
- **报告**：2026-12-30（用户：Mac 一直被读写几百 MB/s，查词特别慢）
- **真实性**：✅ 真 bug。wight-mac 上 40 秒采样：整盘写 8437 MB，其中 `flutter test` 的 dartvm 与 frontend_server 约 8290 MB。两处根因：① `fushi/tool/sched/sched_policy.dart` `_unitNeedsBar` 只看平台与能力，机主自己在用的机器除了 `pause` 全停，没有办法只留下别处跑不了的活；② Flutter 3.50.3 `packages/flutter_tools/lib/src/test/test_compiler.dart:310` 把每个测试文件约 418 MB 的 `output.dill` 再 `copy` 成 `listener.dart.dill`，同一份内容写两遍。
- **[x] ① 已修复** — 节点 `limits` 的 `OWN_PLATFORM_ONLY=1` → `hello` → `SchedNode.ownPlatformOnly`，只接本平台专属单元（调度器第 86 代）；SDK 补丁 `0005-test-compiler-move-kernel.patch` 把复制改成改名。安装版的工具快照是用没打补丁的源码编的，`flutter_sdk_store.dart` `rebuildEntryTool` 在补丁改到 `packages/flutter_tools` 时重编条目自己的快照，否则补丁不生效。
- **[x] ② 已加自动化测试** — `sched_policy_test.dart`、`sched_remote_ssh_test.dart`、`dist_shim_test.dart`、`flutter_sdk_store_test.dart`
- **备注**：
