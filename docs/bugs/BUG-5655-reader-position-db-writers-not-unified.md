## BUG-5655 · reader_positions 的 DB 层写者（同步 / 互联 / Kavita / 重置 / 导入）各写各的，没有单一进度仓
- **报告**：2026-12-01（架构重构 G1 ReadingPositionMachine 遗留项，审计域 reader）
- **真实性**：✅ 真遗留。G1 把**阅读器会话内**的位置收成一个所有者（`ReadingPositionMachine`，写库只经 `fushi/lib/src/pages/implementations/reader_fushi/navigation.part.dart` `_persistPosition`），但 `reader_positions` 表在 DB 层仍有多个互不知情的写者：
  - `fushi/lib/src/sync/sync_manager.dart:1210`（同步收尾，`upsertReaderPositionIfUnchanged`）
  - `fushi/lib/src/sync/interconnect_book_progress_sync.dart:618`（互联对端进度）
  - `packages/fushi_engine/lib/sync/local_library_host_service/books.part.dart:563`（本机作互联 host 时对端 `putBookProgress`）
  - `fushi/lib/src/media/kavita/kavita_book_service.dart:427` / `:470`、`fushi/lib/src/media/kavita/kavita_epub_sync.dart:171`（Kavita）
  - `fushi/lib/src/media/library_progress_reset.dart:123`（重置进度）
  - `fushi/lib/src/sync/external_reader_import/external_reader_import_service.dart:336`（外部阅读器导入）
  - `fushi/lib/src/pages/implementations/reader_history/remote.part.dart:1289`（远程历史）
  - `fushi/lib/src/pages/implementations/reader_pdf_page.dart:366`（PDF 阅读器自己的写口）
  它们各自决定「新旧谁赢」（有的比时间戳、有的比较后写、有的直接覆盖），阅读器打开期间这些写入不会进位置机（会话内不回读），关书时阅读器 flush 会按会话内位置覆盖掉它们写进来的值；反之亦然。委托描述把「同步、互联」列为要经位置机的写者，实际它们是 DB 层写者、不在阅读器会话里，不该经页面级状态机。
- **[ ] ① 未修复** — 根本解属于 M6 / B 工作流（单一进度仓）：建一个进度仓持有 `reader_positions` 的全部写入与冲突裁决（版本 / 来源 / 时间戳一处判），上述写者全部改为向它提交；阅读器的位置机订阅它的变更（会话内收到外部更新时按同一裁决决定是否跳转），`_persistPosition` 改为向进度仓提交。波及同步 / 互联 / Kavita / 导入多个子系统，集成方 2026-12-01 定为第 3 批 M6/B 做；方案已上拍板台 `design-reader-progress-store`（<https://rank.fushi.moe/dev/decisions>，[拍板台说明](../agent/decision-board.md)）等维护者拍。
- **[ ] ② 未加自动化测试** — 届时把 analyzer 规则 `fushi_reader_position_single_writer`（`packages/fushi_lints/lib/src/rules/reader_position_single_writer.dart`）的作用域从页面层扩到全 app，上面这些存量写者进它的账本只减不增，「新写者没经进度仓就红」由它判。
- **备注**：页面层（`fushi/lib/src/pages/implementations/` 与 `fushi/lib/src/reader/`）现在已由同一条规则守住：按解析出的元素认 `reader_positions` 的写入 API（`ReaderPositionRepository.save/delete`、`upsertReaderPosition*` / `deleteReaderPosition`），以及表对象 / companion 的直接使用；小说阅读器只有 `navigation.part.dart` 的 `_persistPosition` 一处（账本额度 1），`reader_history/remote.part.dart` 与 `reader_pdf_page.dart` 两处是本 BUG 的存量、登记在账本里。
