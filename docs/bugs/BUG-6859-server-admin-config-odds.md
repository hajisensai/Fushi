## BUG-6859 · fushi_server：管理端、配置与凭据的零散问题
- **报告**：2026-12-24（https://github.com/hajisensai/Fushi/issues/5754 ；读代码发现，没有在真实部署上复现）
- **真实性**：✅ 真 bug，14 处逐条核对都成立（位置在 `packages/fushi_server/lib/src/`，注明的除外）：
  1. 换 AI 提供商没填新 key：`admin/admin_api.dart` `_aiFromBody` 把空 key 一律当「不改」，旧 key 会发给新主机。Torznab key（`admin/resource_indexer_settings.dart` `_parseIndexer`）、BT 站 Cookie（`_updateBtSite`，检测请求就带上了）、qBittorrent 密码（`_putSettingsLocked`）是同一机制。
  2. 保存制卡落点：`admin/web_ui.dart` 只收集页面上显示的配置文件、却整份 PUT `miningDecks` / `profileNames`，已停止提供的那份被清掉。
  3. BT 站重新检测：`admin/admin_api.dart` `_reprobeBtSite` 写回探测前读到的整条；`_updateBtSite` 换地址时同样如此。
  4. `config/server_torrent_session_config.dart` 的 Tracker 地址手拼双引号；公共转义也没管换行等控制字符。
  5. `admin/admin_backups.dart` `_putSchedule` 不经 `adminConfigMutation`，与别的设置同时保存会互相盖掉。
  6. `admin/admin_library_contents.dart` 只放行设备推送的，已移除的扫描根留下的条目也按「下次扫描会建回来」拒绝。
  7. `admin/admin_ops.dart` 移除扫描根的撤销凭据不含 `enabled`，`_addLibraryLocked` 也不收。
  8. `packages/fushi_engine/lib/sync/fushi_sync_server/pairing.part.dart` 两个配对入口原样收下对端自报的名字，`ctl` 与 `pair ls` 原样打印。
  9. `ctl/ctl_commands.dart` 远程令牌只有 `--token`。
  10. `leaderboard_store.dart` 先写私钥再 `chmod`；互联对端 token、Plex 凭据、TLS 私钥（engine）、app 的排行榜账户是同一写法。
  11. `config/server_config.dart` `_bool` 认不出就返回 null 取默认；配置里共有 5 份各写各的布尔认法。
  12. `server_data_lock.dart` 把一切加锁失败都报成被占，打不开锁文件、写不了持有者提示则直接抛异常栈；`self_update/server_release.dart` `currentReleaseBundleRoot` 只认 `release.json`。
  13. `config/server_config.dart` `save` 直接 `writeAsString`：配置（含 admin_token、密码、AI key）按 umask 建成其他用户可读、从不收紧，写到一半断电 / 盘满就剩半份；还原时留的 `.pre-restore-*` 旧配置同样可读。
  14. `admin/web_ui.dart` `syncSecretNotes`：提供商选成「不用 AI」时只比地址，存着自定义地址就仍显示「留空不改」，而保存会删掉整段 AI 设置（含 key）。
- **[x] ① 已修复** —
  1. 地址的协议 / 主机 / 端口变了又没给新凭据就清掉旧的，只改路径不清：AI key、Torznab key、BT 站 Cookie、qBittorrent 密码共用 `config/credential_host.dart` 一个判据。BT 站在发检测请求之前就判，检测不通过时存着的 Cookie 不动。WebUI 里 AI、Torznab、qBittorrent 的「留空不改」提示按表单里的地址实时换成「会清掉旧的」，BT 站写在标签里。
  2. 新增 `profileNamesPatch`，WebUI 改发 `miningDecksPatch` / `profileNamesPatch`，只带页面上显示的那几份。
  3. 写回时在串行段里重读当前那条，只并入探测得到的字段；期间换了地址 / 规则 / Cookie 的，重新检测丢弃旧结果，编辑回 409。
  4. 手写 YAML 的转义收成一份（`config/yaml_scalars.dart`），控制字符一并转义，Tracker 地址也走它。
  5. 放进同一个串行写入口。
  6. 放行 `removedRoot`；只删库里的条目，库根里的原文件不碰。同一本书若还在现有的扫描根里（例如换了目录，也就是移除旧根、加新根），下次扫描会重新入库、阅读进度从头开始，确认框、`ctl` 帮助和 README 都写明；视频按文件名认回观看进度。扫描不把旧条目改挂到新根：认不准会挂到别的书上，丢进度的风险更大。仍落在另一个配置着的同类根下的条目算那个根的；代下载来源按落盘根认，下载后端没起来时也不误判。
  7. 撤销凭据带上 `enabled`；升级前记下的三字段凭据照样能撤销。
  8. 入口剥掉控制字符、双向控制符并限 64 个码点；`CommandIo` 的人读输出统一剥掉终端控制字符，列表的一格不许跨行（库里的旧名字也走这里）；`--json` 不变。
  9. 给了 `--url` 时读 `FUSHI_ADMIN_TOKEN`，帮助里先说它；不带 `--url` 仍用本机配置里的令牌。
  10. 先建空文件、收紧、再写；失败删掉临时文件（`fushi_cli` 的 `owner_only_file.dart`，服务端三处与本机控制通道的发现文件共用），TLS 私钥、app 的排行榜账户与反馈单改成同一顺序。
  11. 全部布尔项共用 `yamlBool`：true / yes / on、false / no / off（引号、大小写不限），空取默认，其他写法报错并点名键。
  12. 只有系统报的占用错误才算被占，其余（含建目录、打开锁文件、写持有者提示）以 69 退出并写明路径与原因；换包日志也算发布包的证据。
  13. 经 `config/server_config_file.dart`：临时文件收紧后再写、再原子替换（Windows 用 `ReplaceFileW`，保留 ACL），属主 / 组 / ACL 照旧。符号链接写它指向的文件；目录不可写、单文件挂载、硬链接、保不住属主的就地写，中途失败写回旧内容。文件属主不是数据目录属主、或设了 ACL 时不收紧：跑服务的账户可能正靠它读配置。已有的宽权限文件在下次保存时收紧。
  14. 提供商为空单独给出「不用 AI：保存会清掉已设置的 key」，与地址无关。
- **[x] ② 已加自动化测试** — `packages/fushi_server/test/`：`admin_ai_settings_test`（1、7、14，提示由 node 执行页面里真正的函数）、`admin_srs_test`（2，node 执行页面里真正的保存处理器再打真 API）、`admin_resource_indexers_test`（1、3，打乱顺序）、`server_config_test`（4、11）、`server_auto_backup_test`（5，打乱顺序）、`admin_library_contents_test`（6）、`peer_name_terminal_test`（8）、`ctl_commands_test`（9）、`owner_only_file_test`（10）、`server_config_file_test` / `server_config_file_posix_test` / `server_backup_test`（13）、`server_data_lock_test` / `server_self_update_test`（12）；`fushi/test/sync/interconnect_device_name_test.dart`（8 的两个配对入口）、`fushi/test/leaderboard/leaderboard_store_test.dart`（10）、`packages/fushi_core/test/process_directory_lock_test.dart`（12）。
- **备注**：`admin_library_contents_test` 原来断言已移除的扫描根的条目不可删，正是第 6 条的错误行为，改成可删。
