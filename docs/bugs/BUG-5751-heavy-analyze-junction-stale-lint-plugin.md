## BUG-5751 · heavy 的 analyze 走槽位 junction 时，lint 插件可能是别的 checkout 编出来的
- **报告**：2026-12-02（架构重构 prefs-core 跟进 PR #4738 第三次返工：同一份工作树两次 analyze 的 lint 结论对不上）
- **真实性**：✅ 真问题（工具链）。`fushi/tool/test_flow/heavy_analyze_path.dart` 让本机的 `flutter analyze` / `dart analyze`
  经 `<state dir>/analyze-<slot>` 这个 junction 跑，目的是让 analysis driver 的按路径缓存保持温热。
  - 问题：`fushi/analysis_options.yaml` 的插件 `fushi_lints` 是 `path: ../packages/fushi_lints`。analysis server 把
    插件编成 AOT，放在 `%LOCALAPPDATA%/.dartServer/.plugin_manager/<hash>/bin/plugin.aot`，`pubspec.yaml` 里写的是
    junction 路径（`…/fushi-heavy/analyze-100/packages/fushi_lints`），同一个路径会被任何 worktree 轮流指过去。
  - 实测（2026-12-02，同一个 HEAD c24d02ea76，同一批 69 个文件）：
    - 经 junction（槽 100）跑出 68 条 `fushi_preferences_via_prefs_core` ready-check，0 条边界规则诊断；
    - `FUSHI_HEAVY_ANALYZE_VIA=off` 从真实路径跑（插件按本 worktree 源码现编）是 0 条 ready-check、40 条边界规则
      `_stale_allowance`。
  - 另一次经 junction 的运行开跑时（03:55），这个槽位最新的插件 AOT 是 03:13 编的，早于本 worktree 03:30 的 lint 改动，
    大小也和本 worktree 的源码编出来的不同。所以那次的 lint 结论来自别的代码。
  - 结论：经 junction 的 analyze 用的插件不保证是本 checkout 的 `packages/fushi_lints`。改 lint 的分支拿到的 lint 结论可能
    是别人的规则，伪红、伪绿都有可能；绿结果缓存也会把它记成绿。
- **[ ] ① 未修复** — 方案：插件的身份要跟着内容走，不能跟着 junction 路径走。可选做法：
  - junction 名带上 `packages/fushi_lints`（及其 path 依赖）的内容哈希，例如 `analyze-<slot>-<lints 树哈希前缀>`，
    lint 源码相同的 checkout 才共用温缓存；
  - 或在 checkout 的 `packages/fushi_lints` 与槽位上次的不同时，改走真实路径（`FUSHI_HEAVY_ANALYZE_VIA=off` 的
    行为）。
  另外要核对 analysis server 是否按 depfile 的 mtime 判断插件过期：junction 换了目标后，mtime 更旧的源码不会触发重编。
- **[ ] ② 未加自动化测试** — 在 `fushi/test/tools/heavy_analyze_path_test.dart` 补一条：两个 `packages/fushi_lints` 内容
  不同的 checkout，拿到的 junction 路径不同（或后一个退回真实路径）。
- **备注**：在这条修好之前，改了 `packages/fushi_lints` 的分支，本机 analyze 一律加 `FUSHI_HEAVY_ANALYZE_VIA=off`。
