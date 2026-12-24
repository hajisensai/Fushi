## BUG-6448 · SFTP 不校验服务器主机密钥
- **报告**：2026-12-24（https://github.com/hajisensai/Fushi/issues/5735 ，代码审查发现）
- **真实性**：✅ 真 bug。三处各自构造 `SSHClient`（`sftp_sync_backend.dart` 的 `testConnection` 与 `_ensureConnected`、`source_file_system.dart` 的 `_connectSftp`）都没传 `onVerifyHostKey`，dartssh2 此时接受任何主机密钥：网络路径上的冒充者能拿到登录密码，私钥登录时能收走 / 篡改同步数据。
  审查又发现校验可以整个绕过：dartssh2 2.x 收到密钥交换之前的明文消息也照常处理。冒充者不做密钥交换、直接发 `SERVICE_ACCEPT`，客户端就把密码明文发给它；直接发 `USERAUTH_SUCCESS`，一条没加密、没验过主机密钥的连接就算登录成功。
- **[x] ① 已修复** — 依赖升到 dartssh2 4.5.0（取代本仓对 2.11.0 的补丁）：从连上起就处于密钥交换状态，完成之前非传输层消息一律不处理，登录类消息也不会发出去，并支持防截断的 strict kex。它是普通 hosted 依赖，`pubspec.lock` 钉住，各构建入口用的是同一份。`connectSsh` 另外保证：校验回调没跑过就不交出连接；握手、登录各限 30 秒；上游 4.0 起不再默认提供的旧算法追加在末尾，老 NAS 照样连得上。
  三处收成 `ssh_connection.dart` 的 `connectSsh`：首次登录成功后按 `host:port` 把指纹记进设备本地偏好（`ssh_known_host|…`，不随备份 / 设置同步走），之后不一致就在发送凭据之前断开。后台同步 / 扫描一律只拒绝（`SyncAuthFailureKind.hostKeyChanged`：中止本轮、不登出）；用户点「测试连接」或手动重新扫描来源时弹窗对照新旧指纹，确认才改信。测试连接成功时显示指纹，格式同 `ssh-keygen -l`（`SHA256:…`）。
- **[x] ② 已加自动化测试** — `fushi/test/sync/ssh_host_key_test.dart`（对着 `test/helpers/fake_ssh_server.dart` 真握手）；`ssh_pre_kex_test.dart`（裸 socket 冒充者在密钥交换前发 `SERVICE_ACCEPT` / `USERAUTH_SUCCESS`；2.11.0 上红，抓到明文密码）。
- **备注**：升级后第一次连接即视为首次信任，不弹窗。服务器新增别的类型的密钥、协商结果随之改变时也会判为不一致，需重新信任一次。
