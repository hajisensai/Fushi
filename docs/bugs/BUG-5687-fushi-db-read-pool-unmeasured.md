## BUG-5687 · fushi.db 只有一条连接，长读（统计聚合、库管家扫描）与 UI 短读、写事务同一条队列排队；读池接不接待实测
- **报告**：2026-12-01（用户：架构重构 F8 数据库层 double-open-single-connection 第二步，审计 `docs/reviews/2026-11-28-architecture-audit/database.md`）
- **真实性**：⏳ 机制属实、影响未实测。`packages/fushi_core/lib/src/database/database.dart:467` 开库 isolate 里只起一个 drift 服务端、一条 sqlite 连接（`DriftIsolate.inCurrent(() => DatabaseConnection(NativeDatabase.opened(db)))`），WAL 下事务外的只读查询与写事务共用一条请求队列。同一机制在 srs.db 上有实测（BUG-3961：长读拖慢短读，设置页约 20s）；fushi.db 上统计聚合（`database_statistics.part.dart`）与库管家扫描的长读挡住 UI 短读是推断，没有数据。
- **[ ] ① 未修复** — F8 第一步（后台 isolate 单次开库）已在 arch/db-layer 做完，读池是第二步。做法：先拿真实库副本量统计页 / 库管家长读对 UI 短读的阻塞时长；值得做时读池连接在同一开库 isolate 里于写连接建好之后再开，只做失败分类、不参与侧车恢复（恢复阶梯必须在全部连接建立之前串行跑完，否则删侧车会损坏别的连接持有的 WAL）；每条读连接装同一组 `_applyOpenPragmas`（墙钟 busy 超时 + 自定义 SQL 函数）；需要读己之写的路径放进事务。另外要实测多进程（`:popup`、服务端）共享 WAL 时读池对 checkpoint 饥饿 / WAL 增长的影响。
- **[ ] ② 未加自动化测试** — 计划：实测脚本落到 `fushi/tool/`（真实库副本上并发跑长读 + 短读，量短读 p95），接读池后补「长读期间短读不排队」的集成测试。
- **备注**：不改持久化格式。
