## BUG-5777 · 经 analyze junction 跑的 analyze 可能用别的提交编出的 fushi_lints 插件，lint 结论错
- **报告**：2026-12-02（调度器 PR #4794 等价性核对中发现：30c5e924ba 上整次 `flutter analyze` 一次报了 `fushi/lib/src/ops/ctl_data_routes.dart:578 fushi_preferences_via_prefs_core`，另一次没报）
- **真实性**：✅ 真 bug。
  - 30c5e924ba 自己的账本 `packages/fushi_lints/lib/src/ledger/preferences_via_prefs_core.dart:200` 豁免了 `ctl_data_routes.dart`；7a14cf21e2（不在 30c5e924ba 里）把这条豁免挪去了 `ctl_download_job_routes.dart`。用 7a14 之后的插件分析 30c5 的树，正好报这一条。
  - 根因在 `fushi/tool/test_flow/heavy_analyze_path.dart`（`heavyAnalyzeLinkPath`，修复前是 `<状态目录>/analyze-<槽号>`）：heavy 在本机跑 analyze 时经每个轻槽的固定 junction 进入 checkout，于是所有 worktree 的 `fushi/analysis_options.yaml` 里 `plugins: fushi_lints: path: ../packages/fushi_lints` 都解析成同一条路径（`...\fushi-heavy\analyze-101\packages\fushi_lints`）。
  - analysis server 按插件路径在 `%LOCALAPPDATA%/.dartServer/.plugin_manager/<键>/bin/plugin.aot` 编一份插件，再按 `bin/depfile.txt` 里插件源文件（同样是 junction 路径）的修改时间判断新旧。junction 改指向一棵文件修改时间早于上次构建的 worktree 时，会直接复用别的提交编出的插件：规则与账本都是那个提交的。本机缓存里同一条 junction 路径确有多份编译结果（如 `158ee1d0…`、`1417d1b7…`、`18c2ee67…`）。
  - 远端 worker 不受影响：换快照时 git 会重写改动过的文件，修改时间更新，插件随之重编。
- **[x] ① 已修复**（PR #4794）— junction 名带上 checkout 所声明分析器插件的内容哈希：`analyze-<槽号>-<插件键>`。插件键由 `heavyAnalyzePluginKey` 计算，取 `fushi/` 与各 `packages/<名>/` 的 `analysis_options.yaml` 里 `plugins:` 声明的目录（`heavyAnalyzePluginDirs`）下的全部文件（不含 `.dart_tool` 等隐藏目录和 `build/`）的路径与内容。效果：插件源码相同的 worktree 共用一条插件路径和一份构建，分析缓存照样是热的；插件源码不同就换一条路径，server 必然另编一份，不再复用旧插件。插件目录从分析器读的同一个文件解析，新增插件不用另外登记。
- **[x] ② 已加自动化测试** — `fushi/test/tools/heavy_analyze_path_test.dart`「插件按内容分 junction（BUG-5777）」：插件目录从 `plugins:` 读、两个包声明同一个插件只算一个目录；账本内容一改键就变、`.dart_tool` 里的缓存不影响键；junction 路径与 cwd 带上键；本仓库解析出的插件正是 `packages/fushi_lints`。
- **备注**：旧的 `analyze-<槽号>` 插件缓存条目留在 `.plugin_manager` 里不会再被用到，可以随手清掉，不影响正确性。
