## BUG-5688 · 迁移测试手搭局部表，生产迁移台阶反过来为夹具写存在性守卫（v182 的 9 个 _tableExists）
- **报告**：2026-12-01（用户：架构重构 F8 数据库层 migration-ladder-patch-stack 核验补充，审计 `docs/reviews/2026-11-28-architecture-audit/database.md`）
- **真实性**：✅ 真问题。`packages/fushi_core/lib/src/database/database.dart:3770` v182 台阶要 9 个 `_tableExists` 全过才跑 `purgeDanglingVideoBookRefs`，注释原话「只有迁移测试的局部建表夹具会缺表」——测试夹具的形状渗进了生产迁移代码。根因在测试侧：`fushi/test/database/migration_v*_test.dart` 约 90 个文件各自 `CREATE TABLE` 手搭只含本步关心的几张表的旧库，再 `user_version = N-1` 开库升级；阶梯的每一步因此都得容忍「表不在」，339 处 `_tableExists` / `_columnExists` 里有一部分只为这些夹具存在。
- **[ ] ① 未修复** — 方向：迁移测试统一从真实形状的旧库出发（F8 已落地 v75 真实 schema 夹具 `packages/fushi_core/test/fixtures/fushi_db_v75_schema.sql` 与等价守卫 `schema_upgrade_equivalence_test.dart`；按需再 dump 各测试起点版本的真实 schema，或从 v75 夹具升到 N-1 再塞本步数据），全部改完后删掉只为夹具存在的存在性守卫（先删 v182 这 9 个）。第 3 批单次迁移会整体重写阶梯，届时一并收口；在那之前不在旧阶梯上加新的夹具守卫。
- **[ ] ② 未加自动化测试** — 计划：改完后加源码守卫，迁移测试不得再手写 `CREATE TABLE` 搭旧库（只能经真实 schema 夹具）。
- **备注**：不改持久化格式；与第 3 批单次迁移同期。
