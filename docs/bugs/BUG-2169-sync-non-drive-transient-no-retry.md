## BUG-2169 · 非 Google Drive 云后端瞬时网络错误零重试
- **报告**：2026-09-06（用户：同步/互联重构 A4 门槛调查时发现，非用户报告）
- **真实性**：✅ 真 bug（代码路径核实，未真机复现）。根因：
  - 重试层只有一处：`fushi/lib/src/sync/sync_manager.dart:181-203` 对 `SyncBackendError` 且 `isRetryable == true` 做一次清缓存重试。
  - Google Drive 走 `fushi/lib/src/sync/google_drive_handler.dart:136`（`retryTransientSync` 包裹 + 401 刷新重试，BUG-864 修的）。
  - OneDrive / Dropbox / WebDAV 的出站请求（`onedrive_sync_backend.dart` `_graph*`、`dropbox_sync_backend.dart` `_apiPost`/内容上传、`webdav_ops.dart:113` `_client().openUrl`）不捕获 `SocketException` / `TimeoutException` / `HttpException`，原样穿透；`sync_manager.dart:181` 的 `on SyncBackendError` 接不住 → 该书本轮直接失败、零重试。
  - **SFTP 与 FTP 已达标，不在本条范围内**（2026-09-06 复核）：`sftp_sync_backend.dart:540-559` 的 `_guarded` 有 catch-all，把 `SftpStatusError` 与一切传输/IO 异常都包成 `SyncBackendError(..., isRetryable: true)`，且该文件 16 个出站方法**全部**包在 `_guarded` 里；FTP 有 13 处 `isRetryable: true`。给它们再接一层 `isTransientSyncError` 就是本条「另注」自己警告的双重重试。
  - 另注：Dropbox / OneDrive / **WebDAV** 都把 `isRetryable: true` 当「404 / not_found」标记用（`dropbox_sync_backend.dart:250`、`onedrive_sync_backend.dart:277`、`webdav_ops.dart:246,389`），与 `sync_manager` 对该 flag 的「瞬时错误可重试」语义相冲——不存在的路径也会触发一次清缓存重试。修复时要把「不存在」与「瞬时」拆成两个信号，不能只在后端外面再包一层 `retryTransientSync`（那会与 `sync_manager` 的重试叠成双重重试）。
- **[x] ① 已修复** — 拆开「资源不存在」与「瞬时故障」，并统一 OneDrive / Dropbox / WebDAV 出站重试：
  - `fushi/lib/src/sync/sync_backend.dart`：`SyncNotFoundError` 显式默认 `isRetryable: false`，不再借用 `isRetryable` 充当 404 信号。
  - `fushi/lib/src/sync/sync_transient_error.dart`：新增 `isTransientSyncHttpStatus`（408/429/500/502/503/504，显式排除 507 与非 408/429 的 4xx）、`parseSyncRetryAfter`（秒数与 HTTP-date，可注入时钟与上限）、`SyncTransientHttpError`、`runSyncOutboundWithRetry`（按 `Retry-After` 或线性退避有界重试，可注入 `sleep`，耗尽后收口为 `isRetryable: false` 的 `SyncBackendError`，避免与 `SyncManager.syncBook` 叠成双重重试）；`isTransientSyncError` 优先排除 `SyncAuthError` / `SyncNotFoundError` / 不可重试 `SyncBackendError`。
  - `fushi/lib/src/sync/onedrive_sync_backend.dart`：404 改为抛 `SyncNotFoundError`（`findOrCreateRootFolder` / `ensureBookFolder` / `_ensureChildFolder` 改为按 `SyncNotFoundError` 捕获）；全部出站 Graph/下载/小文件上传经 `runSyncOutboundWithRetry` 包裹；`sync_http.dart` 的 `streamUpload` 保留瞬时网络异常透传给重试层、同时本地读文件错误不重试。
  - `fushi/lib/src/sync/dropbox_sync_backend.dart`：409 `not_found` 改为 `SyncNotFoundError(..., isRetryable: false, statusCode: 409)`；`_apiPost`、内容下载/小文件上传/字节资产下载统一经 `runSyncOutboundWithRetry`（含 409 `too_many_write_operations` 与 `Retry-After`）；大文件分块上传复用 `parseSyncRetryAfter`。
  - `fushi/lib/src/sync/webdav_ops.dart` / `fushi/lib/src/sync/webdav_sync_backend.dart`：404 改为 `SyncNotFoundError`（`isRetryable: false`）；云 WebDAV 出站操作（`PROPFIND` / `MKCOL` / `MOVE` / `GET` / `PUT` / `HEAD` / `DELETE` / `openRange` 及内容上传下载）统一经 `runWithTransientRetry` 包裹（次数由 `WebDavSyncBackend` 传；裸 `WebDavOps`——媒体库浏览 / 扫描、连接测试、互联——默认不重试，地址不通要尽快知道）。
  - **「不存在」全后端同一信号，陈旧的文件夹定位符按它作废**：书文件夹 / 同步根的定位符落盘缓存，别处删掉文件夹后它就陈旧了。以前清的只是内存那份，重试时又从磁盘读回同一个旧值。现在 Google Drive 404、SFTP `noSuchFile`、FTP `CWD` / `SIZE` 550、WebDAV 往没有父目录处写的 409 也都抛 `SyncNotFoundError`；`fushi/lib/src/sync/sync_folder_recovery.dart` 把内存与磁盘两份一起作废、按名重新解析一次，`SyncManager.syncBook`、有声书包阶段、对比弹窗、书架列举、云备份镜像都走它，每轮同步开头重新确认同步根。
  - FTP 切目录被拒时以前不看结果，会话停在登录目录，列举 / 上传 / 递归删除都落在那里；现在一律抛错（`FtpSyncBackend._changeDirectory`，来源库的 FTP 同改）。
  - `Retry-After` 的采信上限 30 秒（等待期间不看取消）。
- **[x] ② 已加自动化测试** — 新增 `fushi/test/sync/sync_cloud_backend_retry_test.dart`（全注入 `sleep`/`clock` 零真实等待），覆盖共享分类与 `Retry-After` 解析、OneDrive / Dropbox / WebDAV 三个后端的 404 不重试 / 瞬时超时与断流及 5xx/429 重试成功 / 非 429 4xx 与 507 不重试 / 耗尽返回明确错误、`SyncManager` 对不是缓存来的 404 不走清缓存重试与耗尽不双重重试负向测试、以及 SFTP/FTP 不得重复包裹的源码负向守卫；同步更新 `fushi/test/sync/sync_auth_error_kind_test.dart` 的 404 断言。
  `fushi/test/sync/sync_stale_folder_recovery_test.dart` 与 `sftp_ftp_staged_upload_test.dart` 覆盖六个文件箱后端里 OneDrive / Dropbox / WebDAV / SFTP / FTP 的文件夹、根被删后重建。
- **备注**：2026-07-24 审查 §三-2 提的「四后端 mixin」与本条无关；本条是错误分类缺失，不是重复代码。
