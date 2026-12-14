## BUG-5911 · 换游戏封面的写口绕过账本直接删受管封面文件，新图写失败时指针指着已删的文件
- **报告**：2026-12-07（PR #4974 实现方提出，合并任务第三轮核实）
- **真实性**：✅ 真 bug。`game_covers` 是 `galgames.cover_path` 的账本区域（`packages/fushi_core/lib/src/database/stored_path_inventory.dart:131,389`），
  按设计「回收器是 Fushi 里唯一删受管文件的地方」（`packages/fushi_engine/lib/foundation/managed_file_keeper.dart:10`）。但
  `fushi/lib/src/mining/galgame_cover_resolver.dart` 的 `saveGameCoverFromFile`（`:320`）/ `saveGameCoverBytes`（`:345`）落新图前先调
  `_deleteExistingCovers`（`:356-371`）把 `<id>.*` 全删：
  - 绕过账本（不经回收器的锁内权威核对、同名覆盖作废判断）；
  - 先删后写：新图写失败（`applyCoverFile` 抛 → 返回 null）时旧图已没了，库里指针还指着它，封面丢失。
- **[x] ① 已修复** — 删掉 `_deleteExistingCovers`，写口只原子落新图；换扩展名时 `GalgameRepository.replaceCover` 改写指针，库触发器释放旧图、
  回收器删；落盘后指针没写成的新图与存量残留由对账孤儿扫描收（`kEngineManagedSweeps` 加 `ManagedSweep('game_covers')`，宿主没登记该区域就跳过）。
  提交见集成分支 integ/merge-1207c。
- **[x] ② 已加自动化测试** — `packages/fushi_engine/test/foundation/managed_file_keeper_test.dart`「游戏封面（换封面的写口不删旧图）」两条：
  换扩展名后旧图由回收器删、新图 live；没被引用的新图被对账当孤儿收、被指着的不动。`fushi/test/mining/galgame_cover_resolver_test.dart`
  改断言写口不删旧图。
- **备注**：同类「app 代码直接 delete 受管区域文件」没有做全仓盘点 / 守卫，留作后续。
