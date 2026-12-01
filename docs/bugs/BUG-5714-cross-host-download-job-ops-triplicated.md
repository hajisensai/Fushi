## BUG-5714 · 下载任务 / 宿主任务能力在 app ctl、服务端 admin、互联 host 各写一份
- **报告**：2026-12-01（架构审查 C3「跨宿主能力只写一份」盘点，`docs/reviews/2026-11-28-architecture-audit/cli-ops.md`）
- **真实性**：✅ 真问题（结构性，与订阅同一类）。订阅已在 arch/capability-ops 收成一份（声明 `packages/fushi_cli/lib/src/ops/specs/subscription_ops.dart`，实现 `packages/fushi_engine/lib/sync/subscriptions/subscription_ops.dart` 的 `buildSubscriptionOps`，三个宿主只注入门面）；同一类里还剩两项各宿主手写：
  - **下载任务**：app 控制通道 `fushi/lib/src/ops/ctl_data_routes.dart:613-900`（`/api/admin/downloads*`，手写 `CtlRoute`，含 resume / priority / details 三条服务端没有的），服务端 admin `packages/fushi_server/lib/src/admin/admin_api.dart:968`（`_downloads` 等）+ `admin_endpoints.dart:27,207,325,336,528` 的 `ServerOps`，互联 host `packages/fushi_engine/lib/sync/downloads/host_download_routes.dart:41,143`（`/api/downloads` 子树手工切路径）。三处参数校验、回包形状、错误体各写各的，语义能分叉（订阅那一份就分叉过：服务端 enable 缺参静默停用、互联拒 `..` 而新建入口不拒）。
  - **宿主任务（jobs）**：服务端 admin `admin_api.dart:256,959`（`ServerOps.jobList`）与互联 `packages/fushi_engine/lib/sync/host_jobs/host_job_routes.dart:1-53,187`（`/api/jobs` 子树手工切路径）。
- **[ ] ① 未修复** — 按订阅的做法：`<Cap>Ops` 声明 + engine `build<Cap>Ops(mount, host)`，app ctl / 服务端 admin / 互联三面挂同一份；app 与服务端操作 id 已持久化进 `ai_agent_actions.op_id`，沿用各自的 id。
- **[ ] ② 未加自动化测试** — 照 `packages/fushi_server/test/subscription_ops_contract_test.dart`：同一个假门面挂三个面，逐条核对参数校验、回包与声明一致。
- **备注**：互联面的下载回包是已配对设备在用的 wire，迁移时只增不减。
