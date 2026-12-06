## BUG-5858 · drift-zone-key-root-registry
- **报告**：2026-12-05（第 4 批收口：develop 尖端全量红排查时登记；第 3 批 root_registry 关库修法的遗留，非用户报告）
- **真实性**：✅ 真（外部依赖的临时兼容层，登记待清理）。`packages/fushi_core/lib/src/storage/root_registry.dart:497` 用 drift 内部的 Zone 键 `#DatabaseConnectionUser`（drift 2.33 `lib/src/runtime/api/connection_user.dart` 的私有 `_zoneRootUserKey`）在 `_refreshZone`（同文件 :502，调用点 :407 `bindDatabaseDefinedRoots` 的变化驱动重读）里把连接绑定换回库本身：写库方在事务 / `beforeOpen` 作用域里派发表更新时，重读不能跟着用作用域里已结束的执行器（否则 `A transaction was used after being closed`、关库挂死）。drift 没有公开「换回常规执行器」的入口，所以借了它的私有 Zone 键——这是依赖 drift 内部实现的兼容层，不是本仓库的契约。
  - **影响范围**：所有经 `bindDatabaseDefinedRoots` 绑定的连接（app 主库、`:popup`、复习写入宿主、`fushi_server`、测试库）上由表更新 / 偏好快照触发的根重读。drift 一旦改了这个键名或连接路由方式，换回不生效：事务内写来源表 / 下载根偏好后的重读会打在已关闭的事务执行器上，表现为重读抛错或关库挂住。
  - **兜底**：drift 在 pubspec 钉在 `>=2.33.0 <2.34.0`（`packages/fushi_core/pubspec.yaml`、`fushi/pubspec.yaml`）；`packages/fushi_core/test/root_registry_test.dart` 里经写入口在事务中写来源表 / 下载根偏好的用例在键失效时会变红。升级 drift 前必须先跑它。
  - **清理条件**：把「根变了要重读」改成不依赖 drift 内部的写入口通知——写入口（偏好写、来源表增删）在事务提交**之后**、在自己的调用方 Zone 里显式通知 `rootRegistry` 重读（或由 `FushiDatabase` 暴露公开的「事务后回调」），表更新订阅只兜外部写；做完删掉 `_driftConnectionUserKey` 与 `_refreshZone`。
- **[ ] ① 未修复** — 只登记，未改代码（第 4 批收口任务明确只登记）。清理方案见上「清理条件」。
- **[ ] ② 未加自动化测试** — 现有 `root_registry_test` 兜住键失效；清理时补「事务内写根后重读不经 drift 私有键」的用例并删掉对私有键的依赖。
- **备注**：与 BUG-5853（drift `_openingLock` 卡在已死 FakeAsync 里）同属「依赖 drift 内部锁 / Zone 行为」一类。
