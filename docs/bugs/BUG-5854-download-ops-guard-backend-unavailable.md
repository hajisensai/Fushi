## BUG-5854 · download-ops-guard-backend-unavailable
- **报告**：2026-12-05（develop 收尾合并任务：bfa4bffa6e 让设置页按领域异常接住 `VideoDownloadBackendUnavailable` 时发现，未审）
- **真实性**：✅ 真问题（未复现到用户可见故障，按代码路径判）。下载任务三面（app / CLI / 服务端）共用的错误映射 `packages/fushi_engine/lib/sync/downloads/download_ops.dart:247` `_guard` 只映射 `VideoDownloadAlreadyQueued` / `VideoDownloadPipelineActionRequired` / `FormatException` / `ArgumentError`，**不映射** `VideoDownloadBackendUnavailable`（`packages/fushi_engine/lib/media/video/download/video_download_backend_identity.dart:57`，99 / 113 行抛出：运行库缺失 / 下载服务没备好）。经 `_guard` 的 `targets` / `add` 等操作碰到后端不可用时，异常原样穿出，宿主按未分类错误处理（500 一类），而不是可操作的「后端没配好」。
  - 同类：同一组领域异常还有第二份映射表 `fushi/lib/src/ops/ctl_video_routes.dart:903`（`VideoDownloadBackendUnavailable` → `rejected`、`VideoDownloadPipelineActionRequired` → `rejected`），与 `_guard` 的 `409 action_required` 不一致——同一异常在两个入口给出不同错误码。
- **[ ] ① 未修复** — 根本解：领域异常 → `CtlFailure` 的映射收成一份（`_guard` 那份），`ctl_video_routes` 改用它；补上 `VideoDownloadBackendUnavailable`。改错误码属于公共契约变更（CLI / 服务端客户端可见），按拍板台流程定错误码后一次做完。
- **[ ] ② 未加自动化测试** — 计划：`packages/fushi_server/test/download_ops_contract_test.dart` 加「后端不可用 → 约定错误码」用例；再加对齐守卫：`VideoDownload*` 领域异常每一种都在唯一映射表里有一项。
- **备注**：未查实是否已有用户撞到。
