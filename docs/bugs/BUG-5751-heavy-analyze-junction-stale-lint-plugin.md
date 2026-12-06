## BUG-5751 · 本机 analyze 用的 lint 插件 AOT 不随 `packages/fushi_lints` 源码内容重编（经槽位 junction 时还会用到别的 checkout 编的）
- **报告**：2026-12-02（架构重构 prefs-core 跟进 PR #4738 第三次返工：同一份工作树几次 analyze 的 lint 结论对不上）
- **真实性**：✅ 真问题（工具链）。
  - 机制：`fushi/analysis_options.yaml` 与各包的 `analysis_options.yaml` 都用 `path:` 引 `fushi_lints` 插件。analysis
    server 把插件编成 AOT，放在 `%LOCALAPPDATA%/.dartServer/.plugin_manager/<hash>/bin/plugin.aot`；`<hash>` 对应的
    `pubspec.yaml` 里写的是插件路径。
  - 现象一：只改 lint 源码内容、不改 import 集合时，**不重编**，继续用旧 AOT。
    - 04:59 为本 worktree 编了一份 AOT；05:07 改了 `not_loaded_throws.dart` 的支配性判据（只改内容）。
    - 05:12 开跑的 app 全量 analyze 没有出现新的插件目录，用的还是 05:00 那份。
    - 05:4x 删了几个 `import` 之后，下一次 `dart analyze` 才编出新目录。
    - 包内 analyze 两次的对照：旧 AOT 下 `source_library_scanner.dart` 的 2 处来源不报；新 AOT 下报出（存量账本因此漏登）。
  - 现象二：`fushi/tool/test_flow/heavy_analyze_path.dart` 让本机 analyze 经 `<state dir>/analyze-<slot>` 这个 junction
    跑，插件路径就成了 `…/fushi-heavy/analyze-100/packages/fushi_lints`。这个路径任何 worktree 都会轮流指过去，所以
    用到的 AOT 可能是别的 checkout 编的。
    - 实测：同一个 HEAD c24d02ea76、同一批 69 个文件，经 junction 跑出 68 条 `fushi_preferences_via_prefs_core`
      ready-check、0 条边界规则诊断；
    - `FUSHI_HEAVY_ANALYZE_VIA=off` 从真实路径跑（插件按本 worktree 当时的源码首次编译）是 0 条 ready-check、
      40 条边界规则 `_stale_allowance`。
  - 后果：改 lint 的分支在本机拿到的 lint 结论可能来自旧规则，甚至别人的规则，伪红、伪绿都有可能。heavy 的绿结果
    缓存按工作树内容记账，也会把这样跑出来的绿记下来。
- **[ ] ① 未修复** — 方案：让插件 AOT 的身份跟着插件源码内容走。
  - heavy 在跑 analyze 前算 `packages/fushi_lints`（含它的 path 依赖）的内容哈希。
  - 本次要用的插件路径（真实路径或 junction 路径）上次编译时记下的哈希与当前不同时，删掉 `.plugin_manager` 里
    `pubspec.yaml` 指向这个路径的目录，让 server 重编。
  - 同时 junction 名带上这个哈希前缀，例如 `analyze-<slot>-<lints 哈希前缀>`：lint 源码相同的 checkout 才共用温缓存。
- **[ ] ② 未加自动化测试** — 在 `fushi/test/tools/heavy_analyze_path_test.dart` 补两条：
  - 两个 `packages/fushi_lints` 内容不同的 checkout，拿到的 junction 路径不同；
  - lint 源码内容变了，指向同一插件路径的 `.plugin_manager` 条目会被清掉。
- **备注**：这条修好之前，改了 `packages/fushi_lints` 的分支，本机 analyze 要做两件事：
  - 加 `FUSHI_HEAVY_ANALYZE_VIA=off`；
  - 跑之前删掉 `.plugin_manager` 里指向本 worktree `packages/fushi_lints` 的目录。
