## BUG-6372 · 数据根搬走后浏览器扩展、扩展签名私钥、快捷方式图标等平台固定内容失效
- **报告**：2026-12-23（代码审查发现，非用户反馈）
- **真实性**：✅ 真 bug。`StorageRootId.platformSupport` 声明了 `migratesWithDataRoot: false`，但默认位置下它与旧 support 根是同一个目录；`fushi/lib/src/storage/data_root_migrator.dart` 的 `supportExclude` 只排除偏好文件与开库锁，其余连同浏览器扩展副本、`.crx` 与签名私钥、图标、日志、加密存储、录音等全部搬进新数据根，读写方却一直按平台目录找。`data_root_platform_fixed_test.dart` 在修复前实跑为红。
- **[x] ① 已修复** — 平台固定项只由登记表派生一份（`app_storage_areas.dart` 的 `platformFixedAreaOf`），搬移 / 目标校验 / 清理都问它；漏登记的 `shortcut_icon_*.ico`、制卡录音目录、`flutter_secure_storage.dat`、`libCachedImageData.*` 补登记。已被误搬的由 `platform_fixed_restore.dart` 在启动时移回（不覆盖、可中断、可重复），签名私钥两把都在时都留。
- **[x] ② 已加自动化测试** — `fushi/test/storage/data_root_platform_fixed_test.dart`（来回两趟、逐区域真搬）、`platform_fixed_restore_test.dart`（恢复、私钥各情形、每一步被杀 / 出错后再启动）、`platform_fixed_area_guard_test.dart`（新的平台目录读写方与依赖插件必须登记）、`data_root_migrator_rollback_fault_test.dart`（故障矩阵里平台固定项一律不许动）。
- **备注**：装在浏览器里的扩展由哪把钥匙签，程序没有记录（扩展不报 ID），判断依据写在 `platform_fixed_restore.dart` 的 `_restoreCrxKey` 注释里。跨盘时安装包、入门卡包与临时文件不复制回来，留在数据根里并记日志。同一批里还修了同盘改名搬移后链接失效：指向书库内部的绝对链接、指向没搬走内容的相对链接在提交前改写并可回滚，改不了的在完成页列出。
