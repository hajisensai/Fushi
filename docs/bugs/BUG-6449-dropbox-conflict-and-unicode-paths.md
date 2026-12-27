## BUG-6449 · Dropbox 同步第二轮起报 Not found，中日文书名的书全部失败
- **报告**：2026-12-24（[GitHub #5722](https://github.com/hajisensai/Fushi/issues/5722)，读代码发现）
- **真实性**：✅ 真 bug，两个独立原因，都在 `fushi/lib/src/sync/dropbox_sync_backend.dart`（行号按修复前）。① `:157-167` 409 只看外层 `.tag == 'path'` 就报 Not found，`create_folder_v2` 撞上已有文件夹的 `path/conflict/folder` 也被算进去；三处建文件夹（`:224`、`:266`、`:844`）在消息文本里找 `409` 来放行，而那条消息不含 `409`，于是继续抛出。反过来，无写权限等其它 `path` 错误又被删除 / 查找当成「不存在」吞掉。② 五处把 `jsonEncode` 的结果直接放进 `Dropbox-API-Arg` 请求头，路径含中日文时 `dart:io` 抛 `FormatException: Invalid HTTP header field value`。
- **[x] ① 已修复** — 409 按内层 tag 落成类型：`not_found` → `SyncNotFoundError`，`conflict/folder` → 文件夹已存在，其余照常抛出并带回包原文；调用方按类型捕获，不看消息和 `isRetryable`。三处建文件夹收成一个 `_createFolder`。五处请求头统一走 `_apiArg`，非 ASCII 与 DEL 转成 `\uXXXX`（Dropbox 文档要求的写法）。
- **[x] ② 已加自动化测试** — `fushi/test/sync/dropbox_conflict_and_unicode_test.dart`：请求经真的 `dart:io` 打到本机假 Dropbox。修复前 8 项里 7 项失败。
- **备注**：没有连真实 Dropbox 账号验证。
