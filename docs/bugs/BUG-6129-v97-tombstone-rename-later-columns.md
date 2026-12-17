## BUG-6129 · v97 修复漂移墓碑时按最新结构拷贝，读取旧库没有的 auto_pruned 导致升级失败
- **报告**：2026-12-12（拍板 utu6rC3BIP 的完整 v182 夹具替换后，旧迁移定向回归发现）
- **真实性**：✅ 真 bug。`packages/fushi_core/lib/src/database/database.dart:1914` 的 v97 漂移修复按当前 Drift 表重建墓碑，将所有当前列从旧表复制过来。BUG-2162 对应的 v95 漂移库仍叫 `removed_at`，还没有 v124、v126、v186 的后续列。实跑改名时 SQLite 报 `no such column: auto_pruned`，迁移中止。
- **[x] ① 已修复** — 只在旧列存在且新列不存在时，原位改名两张表的删除时刻，保留数据、索引和额外列。两列并存时仍以现有 deleted_at 为准，不覆盖、不丢弃旧列。后来的字段由各自台阶添加。
- **[x] ② 已加自动化测试** — `fushi/test/database/migration_v97_schema_drift_repair_test.dart` 覆盖改名时缺少后续列、两表数据和索引、两列并存、正常库短路及继续升级到当前版并写入书籍。
