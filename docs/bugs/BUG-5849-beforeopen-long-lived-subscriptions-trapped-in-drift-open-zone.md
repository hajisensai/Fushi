## BUG-5849 · beforeopen-long-lived-subscriptions-trapped-in-drift-open-zone
- **报告**：2026-12-05（第 3 批收口：迁移阶梯测试关库挂死时定位，非用户报告；第 3 批引入）
- **真实性**：✅ 真（测试宿主路径）。测试库在 drift 的 `beforeOpen` 里调 `bindDatabaseDefinedRoots`（`packages/fushi_core/lib/src/database/database.dart` beforeOpen 末尾），表更新订阅建在 drift 开库期间的执行器 Zone 里；开库结束后从该 Zone 发出的查询永远等不到结果。重读登记为后台工作后，关库 quiesce 等它退出而挂死（v98/v99/v105/v140/v141/v145/v157 阶梯测试 30s 超时）。生产宿主开库之后才绑根，不受影响。
- **[x] ① 已修复（根绑定这一处）** — `bindDatabaseDefinedRoots` 加 `liveZone`（`packages/fushi_core/lib/src/storage/root_registry.dart`）：首读仍在开库 Zone，表更新订阅与偏好快照触发的重读改在 FushiDatabase 构造时记下的 Zone（`_ownerZone`）里跑。
- **[x] ① 余项（盘点 + 守卫）** — 盘点结论：`beforeOpen` 里只有降级 / 最低版本拒绝、形状对账、profiles 列错位修复（一次性）与测试库替宿主绑根；绑根是唯一带长期订阅的一步，现行实现（第 3 批收口后改过，不再是上文的 `liveZone`）让订阅回调不进开库 Zone（`_callbacksInDispatcher`）、重读换回库的常规执行器（`_refreshZone`）；`onCreate` / `onUpgrade` 与 `migrations/**` 里没有订阅 / 定时器 / 后台工作。守卫 `fushi/test/database/before_open_one_shot_guard_test.dart`（语法树）：`beforeOpen` 只许调点名的一次性步骤，迁移代码不许出现长期订阅 / 定时器原语，绑根必须带上述两道 Zone 处理。
- **[x] ② 已加自动化测试** — 迁移阶梯测试（`fushi/test/database/migration_v*_test.dart`）关库不再挂死即回归测试。
- **备注**：第 3 批收口分支 `b3-close`；余项第 5 批 `arch/b5-b3-leftovers` 结案。
