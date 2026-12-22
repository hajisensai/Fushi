## BUG-6373 · 数据根搬到自定义位置后再也迁不回默认位置
- **报告**：2026-12-23（代码审查发现，非用户反馈）
- **真实性**：✅ 真 bug。迁出后重启，app 照常往平台目录写 `logs/` 等；再选默认位置时 `fushi/lib/src/storage/data_root_migrator.dart` 的 `_validateTarget` 只忽略偏好文件，把这些当成「目标数据根已存在数据」拒绝。与 [BUG-6372](BUG-6372-data-root-move-drags-platform-fixed.md) 同一根因：迁移器不认平台固定项。
- **[x] ① 已修复** — 校验与合并搬入改用同一个 `platformFixedAreaOf` 判断；平台固定项之外还有别的数据（如另一个主库）仍拒绝覆盖。设置页的预检（`dataRootSupportHasData`）用同一判据，所以迁回默认之后，原来那个只剩旧版残留的目录还能再选，残留在完成页列出。
- **[x] ② 已加自动化测试** — `fushi/test/storage/data_root_platform_fixed_test.dart`：默认 → 自定义 → 默认来回两趟（同盘 / 跨盘），中间模拟 app 写平台目录；默认位置有别的数据时照旧拒绝；`platform_fixed_restore_safety_test.dart`：旧版误搬 → 迁回 → 再迁原目录。
- **备注**：无
