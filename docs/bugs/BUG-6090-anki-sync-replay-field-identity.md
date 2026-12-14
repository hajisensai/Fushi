## BUG-6090 · Anki 整库下载后重放本机卡片，字段重排会导致内容错位
- **报告**：2026-12-12（反馈 Ib-Ndxqx2w）
- **真实性**：✅ 真 bug。修前 `packages/fushi_engine/lib/anki_sync/anki_sync_miner.dart:129–161` 按缓存顺序保存值，`anki_sync_session.dart:655–674` 重放时同样按原顺序传给按当前序号写入的 helper，同名笔记类型改字段后会错位或截断。
- **[x] ① 已修复** — 日志保留制卡时字段名，每次写入前依据当前集合字段名重排。字段缺失、重复或旧日志无法验证时保留待处理记录。
- **[x] ② 已加自动化测试** — `packages/fushi_engine/test/anki_sync_session_test.dart` 覆盖整库下载后字段重排、增加、删除、重复与恢复重试。
