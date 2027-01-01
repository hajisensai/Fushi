import 'ledger.dart';

/// `fushi_reader_position_single_writer` 的账。规则说明见
/// `lib/src/rules/reader_position_single_writer.dart`。
///
/// 两层不变式：
/// - **库层**（全 app 作用域）：书级进度（`reader_positions`、单章漫画那一章的章状态）只经
///   单一进度仓 `ReaderProgressStore`（`fushi_audio`）写入。数据库写入 API（落库原语
///   `putBookPosition` 与它文字书分支的后端 `upsertReaderPosition`）、表对象、companion、
///   manager API 在进度仓之外一处都没有（BUG-5655 收口后存量为 0）；进度仓里通往落库的
///   引用只能出现在打了 `@progressWriter` 的写口里（[unmarkedKind]，额度恒为 0）；手写
///   SQL 改这张表存量为 0（备份导出按表规则整表清副本，不写表名字面量）。
/// - **页面层**（[pagePrefixes]）：阅读器页面只有一个位置所有者，没有位置的镜像字段
///   （架构重构 G1）。
///
/// 向进度仓提交（[commitKind]）是合法写法，但每个提交点都登记在账：新加一个写者要在
/// 这里多一行、在评审里看得见，额度只减不增。
abstract final class ReaderPositionWriters {
  static const String ruleName = 'fushi_reader_position_single_writer';

  /// 绕开进度仓、直接调书级进度的数据库写入 API（`FushiDatabase.putBookPosition` 落库
  /// 原语、它文字书分支的后端 `upsertReaderPosition`）。
  static const String writeKind = 'positionWrite';

  /// 直接碰 `reader_positions` 表对象或它的 companion（drift 的 `into` / `update` /
  /// `delete` / `select`、手拼行）。读走数据层的读 API，写走进度仓。
  static const String tableKind = 'positionTable';

  /// 值流到 drift / sqlite3 执行原语的手写 SQL 里改 `reader_positions` 的表引用
  /// （`INSERT` / `REPLACE INTO`、`UPDATE`、`DELETE FROM`、DDL）。
  static const String sqlKind = 'positionSql';

  /// 新建阅读位置的所有者（`ReadingPositionMachine` / `ReadingPositionDriver`）。只在
  /// [pagePrefixes] 下判。
  static const String ownerKind = 'positionOwner';

  /// 可写的位置值字段：类型是位置机的值类型（`ReadingAnchor` / `ReaderRestoreAnchor` /
  /// `ReadingPositionState` / `PositionSampleToken`）或落库模型 `ReaderPosition` 的非
  /// final 字段 / 顶层变量——位置的镜像。只在 [pagePrefixes] 下判。
  static const String mirrorKind = 'positionMirrorField';

  /// 向进度仓提交写入：引用进度仓上打了 `@progressWriter` 的写口
  /// （`ReaderProgressStore.commit` / `commitAll`、`ReaderProgressSession.commit`）。
  static const String commitKind = 'progressCommit';

  /// 进度仓里不合结构的落库引用（只在 [storeEntry] 里判，额度恒为 0）：数据库写入 API、
  /// 引用打了 `@progressWriter` 的成员（含私有落库内核 `_commit` /
  /// `_commitInTransaction`），不是「打了 `@progressWriter` 的方法 / getter / setter /
  /// 顶层函数自己函数体里的当场调用」——写在没打注解的成员、字段 / 顶层变量的初始化式、
  /// 构造函数里；取成 tear-off；套在闭包 / 局部函数里（drift 事务的 action 除外）；写在
  /// 生成器体里。进度仓里出现表对象 / manager API 也算这一类。
  ///
  /// [commitKind] 按注解认写口，这一类保证注解不靠定义处自愿（碰到落库路径的成员自己
  /// 必须是写口），并让进度仓里根本不产生可以存起来、交出去的落库函数值：落库函数只有
  /// 写口成员本身，而它们只能被当场调用。全是语法位置上的判断，不追数据流（判据与信任
  /// 边界见规则 `ReaderPositionSingleWriter` 的类注释）。
  static const String unmarkedKind = 'progressUnmarkedWriter';

  /// 位置机的唯一持有者：驱动器自己新建它。
  static const String driverEntry =
      'fushi/lib/src/reader/reading_position_driver.dart';

  /// 单一进度仓本身：唯一调数据库写入 API、拼 companion 的地方。
  static const String storeEntry =
      'packages/fushi_audio/lib/src/audiobook/reader_progress_store.dart';

  /// 页面层不变式（位置所有者、位置镜像）的适用范围。
  static const List<String> pagePrefixes = <String>[
    'fushi/lib/src/pages/implementations/',
    'fushi/lib/src/reader/',
  ];

  static const List<Allowance> exemptions = <Allowance>[
    // ALLOWANCES-BEGIN
    Allowance(
      'fushi/lib/src/pages/implementations/reader_fushi_page.dart',
      ownerKind,
      1,
      '阅读器页面唯一的位置所有者字段 _position（ReadingPositionDriver，G1）',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/reader_fushi/navigation.part.dart',
      commitKind,
      1,
      '小说阅读器的唯一写口 _persistPosition（位置驱动器的 writePosition，会话提交）',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/reader_pdf_page.dart',
      commitKind,
      1,
      'PDF 阅读器的唯一写口 _persistPosition（会话提交）',
    ),
    Allowance(
      'fushi/lib/src/media/manga/reader/page/manga_progress_recorder.dart',
      commitKind,
      1,
      '漫画阅读器的唯一写口 MangaProgressRecorder._commit（单章作品的会话提交，篇幅 / 读完随同一事务）',
    ),
    Allowance(
      'fushi/lib/src/sync/remote_book_download.dart',
      commitKind,
      1,
      '远程书架下载书后回填对端进度（来源更新才落）',
    ),
    Allowance(
      'fushi/lib/src/sync/sync_manager.dart',
      commitKind,
      1,
      '云同步收尾采用远端进度（比较后写入）',
    ),
    Allowance(
      'fushi/lib/src/sync/interconnect_book_progress_sync.dart',
      commitKind,
      1,
      '互联 client 落地对端书级进度（比较后写入，文字书 / 单卷漫画同一入口）',
    ),
    Allowance(
      'packages/fushi_engine/lib/sync/local_library_host_service/books.part.dart',
      commitKind,
      1,
      '本机作互联 host 时对端来源书级进度的唯一提交点 _commitHostBookProgress：对端 putBookProgress（寄存器裁决后比较后写入）与 progress-only 书记录收养（来源严格较新才落）共用',
    ),
    Allowance(
      'fushi/lib/src/sync/media_server_books/media_server_book_progress_sync.dart',
      commitKind,
      1,
      '媒体服务器（Jellyfin）书级进度采用：裁决后比较后写入',
    ),
    Allowance(
      'fushi/lib/src/media/kavita/kavita_book_binding_store.dart',
      commitKind,
      2,
      'Kavita 采用服务器进度（开书 / 后台对账共用）/ 服务器标已读未读后对齐本地，顺带记一致的页',
    ),
    Allowance(
      'packages/fushi_engine/lib/media/manga/manga_progress_store.dart',
      commitKind,
      1,
      '作品页给单章漫画标已读 / 未读、来源里的卷换了页表后按页迁移进度：章状态仓按形态转交书级进度仓（读完标记 / 篇幅随同一事务）',
    ),
    Allowance(
      'packages/fushi_engine/lib/media/audiobook/subtitle_body_anchor_remap.dart',
      commitKind,
      1,
      '字幕书正文按 cue 重建后按句子迁移阅读位置（RelocatedProgressWrite：同一位置换坐标，行未被改过才写、时间戳原样）',
    ),
    Allowance(
      'fushi/lib/src/media/library_progress_reset.dart',
      commitKind,
      1,
      '书架「重置阅读状态」',
    ),
    Allowance(
      'fushi/lib/src/sync/external_reader_import/external_reader_import_service.dart',
      commitKind,
      1,
      '外部阅读器（Hoshi）备份导入（来源更新才落）',
    ),
    Allowance(
      'fushi/lib/src/sync/backup_merge_target.dart',
      commitKind,
      1,
      '备份合并导入：门面把 src 库的阅读位置整批经进度仓 commitAll（来源更新 / 只补缺才落）',
    ),
    // ALLOWANCES-END
  ];

  static const RuleLedger ledger = RuleLedger(
    name: ruleName,
    // 全 app：Flutter app、无头引擎（本机作互联 host 的写者在那里）、服务端、进度仓
    // 所在的 fushi_audio。fushi_core 是写入 API 的定义处（DAO、删书级联），不在作用域。
    scope: <String>[
      'fushi/lib/',
      'packages/fushi_audio/lib/',
      'packages/fushi_engine/lib/',
      'packages/fushi_server/lib/',
    ],
    kinds: <String>{
      writeKind,
      tableKind,
      sqlKind,
      ownerKind,
      mirrorKind,
      commitKind,
      unmarkedKind,
    },
    allowances: exemptions,
    uncounted: <String, List<String>>{
      ownerKind: <String>[driverEntry],
      // 进度仓里写口内的数据库写入与表对象不报、写口外的算 [unmarkedKind]；companion
      // 是裁决拼整行的正常写法，不计。
      tableKind: <String>[storeEntry],
    },
  );
}
