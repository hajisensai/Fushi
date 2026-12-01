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
- **[x] ① 已修复**（2026-12-01，分支 `arch/reader-progress-store`，PR #4761；拍板台 `design-reader-progress-store` 集成方按用户授权拍「做」）：新建单一进度仓 `packages/fushi_audio/lib/src/audiobook/reader_progress_store.dart`（`ReaderProgressStore`，取代并删除 `ReaderPositionRepository`）。所有写入都是一份 `ReaderProgressWrite` 交给 `commit`，读当前行、裁决、写入（含与位置同落同滚的附带写入，如漫画章级进度）在一个事务里；裁决只在该文件：本机动作 `LocalProgressWrite`（现在且严格新于旧行，可「无行不造」）、外来位置 `AdoptedProgressWrite`（来源时刻；`DecidedAgainst` 比较后写入 / `SourceNewer` 来源更新才落；Kavita 的「严格新于本地」）、阅读器会话 `ReaderProgressSession`（会话记着最后看见的行：库里行没被别人改过就写；被改过而会话位置没动过 → 让位给外部落地；动过 → 本机最新动作胜出）。上面列的写者全部改为提交（云同步、互联 client、本机 host、Kavita 三处（开书与后台两条采用路径共用 `kavitaServerProgressWrite`，开书那条不再用「现在」盖章）、重置、外部导入、远程回填、小说 / PDF / 漫画阅读器）。外部落地经进度仓的落地广播到达开着的阅读器，按同一条裁决（`reconcileSessionLanding`）决定是否跳过去（小说阅读器在有声书跟读 / 歌词模式 / 临时浏览 / 恢复在飞时不跳，基线也不动）。删 `FushiDatabase.upsertReaderPositionIfUnchanged` / `deleteReaderPosition`（比较后写入搬进进度仓）；同步类「外来位置没有精确锚」一律写 -1，旧精确锚不再残留。表结构未改。
- **[x] ② 已加自动化测试**：`fushi/test/media/audiobook/reader_progress_store_test.dart`（三类来源的裁决、会话：没动过的 flush 不盖外部落地 / 动过的胜出 / 落地广播只给外部写入 / reconcile 真值表、附带写入同事务回滚）；`fushi/test/sync/outbound_progress_landing_cas_test.dart` 改测进度仓的比较后写入。analyzer 规则 `fushi_reader_position_single_writer` 作用域扩到全 app（`fushi/lib/`、`packages/fushi_{audio,engine,server}/lib/`）：数据库写入 API / 表对象 / companion 在进度仓之外额度 0；新增 kind `progressCommit` 把每个提交点登记在账（只减不增）；位置所有者 / 镜像字段仍只在页面层判（`packages/fushi_lints/test/reader_position_single_writer_test.dart`）。
- **备注**：未做真机复测（用户已取消真机验证）；阅读器「跟到外部落地」的跳转走既有的章内恢复链（小说 `_navigateToChapterAndWait`、PDF `goToPage`、漫画 `_jumpToPage`），三种 view mode 的真机验证待补。备份恢复 / 合并用手写 SQL 整库替换这张表，不是进度写者，不经进度仓（lint 也看不见手写 SQL）。
