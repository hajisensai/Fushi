## BUG-6448 · SFTP 不校验服务器主机密钥
- **报告**：2026-12-24（https://github.com/hajisensai/Fushi/issues/5735 ，代码审查发现）
- **真实性**：✅ 真 bug。三处各自构造 `SSHClient`（`sftp_sync_backend.dart` 的 `testConnection` 与 `_ensureConnected`、`source_file_system.dart` 的 `_connectSftp`）都没传 `onVerifyHostKey`，dartssh2 此时接受任何主机密钥：网络路径上的冒充者能拿到登录密码，私钥登录时能收走 / 篡改同步数据。
- **[x] ① 已修复** — 三处收成 `ssh_connection.dart` 的 `connectSsh`：首次登录成功后按 `host:port` 把指纹记进设备本地偏好（`ssh_known_host|…`，不随备份 / 设置同步走），之后不一致就在发送凭据之前断开。后台同步 / 扫描一律只拒绝（`SyncAuthFailureKind.hostKeyChanged`：中止本轮、不登出）；用户点「测试连接」或手动重新扫描来源时弹窗对照新旧指纹，确认才改信。测试连接成功时显示指纹，格式同 `ssh-keygen -l -E md5`。
- **[x] ② 已加自动化测试** — `fushi/test/sync/ssh_host_key_test.dart`（对着 `test/helpers/fake_ssh_server.dart` 真握手）。
- **备注**：升级后第一次连接即视为首次信任，不弹窗。指纹是 dartssh2 回调给的 MD5。服务器新增别的类型的密钥、协商结果随之改变时也会判为不一致，需重新信任一次。
