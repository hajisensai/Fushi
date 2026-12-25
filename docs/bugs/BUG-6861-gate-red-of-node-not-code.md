## BUG-6861 · 合并门把节点的毛病判成新红：ssh 会话用不了 DPAPI、测试进程没起来
- **报告**：2026-12-25，合并 #5835 时合并门两处伪红。unit 6 在 wight-win 上 `tracking_plugin_manager_test` 红 4 条，报 `Bad state: 系统拒绝保护凭据密钥`，同一文件在 wight-mac 重跑全过。unit 5 `heavy_analyze_path_test` 4 条（errno 448，其中一条改写后没了 errno）、unit 1 `bangumi_token_migration_test`（凭据写失败被产品代码吞掉，报错里看不出来）同类。unit 8 在本机 `popup_summary_mouse_focus_test` 报 `Connection closed before test suite loaded`，一条断言没跑。
- **真实性 / 根因**：真 bug，两处。
  - 这句报错来自 `native/fushi_music/src/plugin/vault.rs` `data_key`：插件第一次存凭据时用 `CryptProtectData` 封装数据密钥，用密钥登录的 ssh 会话被系统拒绝（同 BUG-6497）。`dist_plan.dart` 的 `dpapi` 登记项只认安全存储那一处代码和英文报错，插件引擎的测试一条都没认出来，按报错兜底也没接住。
  - `dist_results.dart` 只在没有任何报错事件时才算「没跑成」（`runAborted`）。测试进程在加载前没了，package:test 会记一条报错，于是当成测试红；它只能在本机跑，分类重跑又避开原节点，等于从没重试过。
- **[x] ① 已修复** — `dpapi`、`dir-links`、`wmi` 改为沿 import 认（`dist_plan.dart` `DistEntryScan`）：用到会建链接 / 用 DPAPI / 查 WMI 的产品声明就要该能力，不靠报错文字、不逐个文件补记号；报错补上这几句，`heavy_analyze_path.dart` 改写报错时留住 errno。`DistBatchResult.testerGone`：整批的报错全是「进程在加载前没了」时不算判决，只重跑没起来的套件一次、不避开原节点；再这样仍判红，编译失败和夹着别的报错的照旧判红。
- **[x] ② 已加自动化测试**：`dist_host_exe_guard_test`、`dist_plan_test`、`sched_node_abilities_test`（识别与报错）、`dist_stall_recovery_test`、`sched_dist_job_test`（重跑一次转绿、再死判红、编译失败不吞）。
