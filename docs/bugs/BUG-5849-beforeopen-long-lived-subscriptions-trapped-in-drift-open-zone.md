## BUG-5849 · beforeopen-long-lived-subscriptions-trapped-in-drift-open-zone
- **报告**：2026-12-05（第 3 批收口：迁移阶梯测试关库挂死时定位，非用户报告；第 3 批引入）
- **真实性**：✅ 真（测试宿主路径）。测试库在 drift 的 `beforeOpen` 里调 `bindDatabaseDefinedRoots`（`packages/fushi_core/lib/src/database/database.dart` beforeOpen 末尾），表更新订阅建在 drift 开库期间的执行器 Zone 里；开库结束后从该 Zone 发出的查询永远等不到结果。重读登记为后台工作后，关库 quiesce 等它退出而挂死（v98/v99/v105/v140/v141/v145/v157 阶梯测试 30s 超时）。生产宿主开库之后才绑根，不受影响。
- **[x] ① 已修复（根绑定这一处）** — `bindDatabaseDefinedRoots` 加 `liveZone`（`packages/fushi_core/lib/src/storage/root_registry.dart`）：首读仍在开库 Zone，表更新订阅与偏好快照触发的重读改在 FushiDatabase 构造时记下的 Zone（`_ownerZone`）里跑。
- **[ ] ① 余项** — 盘点 beforeOpen 里是否还有别的长期订阅 / 定时器，按类收进「beforeOpen 只做一次性工作，长期订阅在开库后由宿主挂」的约束并加守卫。
- **[x] ② 已加自动化测试** — 迁移阶梯测试（`fushi/test/database/migration_v*_test.dart`）关库不再挂死即回归测试。
- **备注**：第 3 批收口分支 `b3-close`。
