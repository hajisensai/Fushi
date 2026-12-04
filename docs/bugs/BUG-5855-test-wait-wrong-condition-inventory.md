## BUG-5855 · test-wait-wrong-condition-inventory
- **报告**：2026-12-05（develop 收尾合并任务：全量 dist_test 里多条用例因等待条件错位而红）
- **真实性**：✅ 真问题（测试侧）。b906b2a46b 把 test/ 下约 170 处「按轮数封顶的墙钟轮询」机械改写成 `untilReal` / `pumpRealUntil` / `untilListenable`，部分改写把**原来轮询结束后才断言的终态**换成了**中间状态**或换错了对象，导致：
  - 等到的条件过早成立 → 随后的断言读到未收尾的状态（3f7b61ed4c 修的 galgame / gal_hook 两处）；
  - 条件永远不成立 → 20 秒超时（bfa4bffa6e「状态等待改等真实收尾状态」修的几处；`fushi/test/lookup/gal_hook_overlay_thread_isolation_guard_test.dart` 的 `done()` 超时）。
  - 已修的几处是全量里撞红的；没撞红的同类改写没有逐处复核（尤其「等的条件 ≠ 后面断言的条件」的写法在宿主快时也能过，慢机器上才红；2026-12-05 第一轮全量里 wight-mac 上 `leaderboard_ui_test.dart:355` `settleIo`、`galgame_scrape_dialog_test.dart:213/293` 曾超时，第二轮全量（20261205-050423-66cd）里已绿，未单独登记）。
  - 第二种错位（2026-12-05 全量里三台机器都挂死 10 分钟）：`untilRealAsync` / `untilReal`（`fushi/test/helpers/real_until.dart:34`）两轮之间的 `Future.delayed` 落在 testWidgets 的 fake zone 里，没人推进就永不触发——判据第一次不成立就挂到框架超时。`fushi/test/pages/home_dashboard_page_test.dart` 的 `settleCoverProbes`（b906b2a46b 改写）已改用新增的 `pumpRealUntilAsync`（`fushi/test/helpers/pump_real_until.dart`）。testWidgets 里直接调 `untilReal*`（不在 `runAsync` 内）的其余调用点没逐处复核，启发式扫描约 20 处候选（如 `manga_fushi_page_test.dart:568/971/1077`、`reader_gallery_page_test.dart:1017/1029`、`game_stream_panel_test.dart:743`），判据首轮成立时不挂所以没撞红。根本解里同时要把「testWidgets 回调里、`runAsync` 外不得调 `untilReal*`」收进 AST 守卫。
- **[ ] ① 未修复** — 根本解：盘点 b906b2a46b 改过的每一处等待，确认等的条件就是之后断言依赖的终态；把「等待条件与紧随其后的断言对象一致」收成 `real_async_wait_ratchet_guard_test` 的 AST 检查（等待谓词读的状态 ⊇ 下一条 expect 读的状态），让错位写不出来。
- **[ ] ② 未加自动化测试** — 上述 AST 检查即自动化约束。
- **备注**：b906b2a46b 共改约 170 处，清单 `git show --stat b906b2a46b`。
