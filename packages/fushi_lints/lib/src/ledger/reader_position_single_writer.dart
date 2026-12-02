import 'ledger.dart';

/// `fushi_reader_position_single_writer` 的账。规则说明见
/// `lib/src/rules/reader_position_single_writer.dart`。
///
/// 两层不变式：
/// - **库层**（全 app 作用域）：`reader_positions` 只经单一进度仓 `ReaderProgressStore`
///   （`fushi_audio`）写入。数据库写入 API、表对象、companion、manager API 在进度仓之外
///   一处都没有（BUG-5655 收口后存量为 0）；进度仓里通往落库的引用只能出现在打了
///   `@progressWriter` 的写口里（[unmarkedKind]，额度恒为 0）；手写 SQL 改这张表只有
///   备份导出清空副本里的进度一处（[sqlKind]）。
/// - **页面层**（[pagePrefixes]）：阅读器页面只有一个位置所有者，没有位置的镜像字段
///   （架构重构 G1）。
///
/// 向进度仓提交（[commitKind]）是合法写法，但每个提交点都登记在账：新加一个写者要在
/// 这里多一行、在评审里看得见，额度只减不增。
abstract final class ReaderPositionWriters {
  static const String ruleName = 'fushi_reader_position_single_writer';

  /// 绕开进度仓、直接调 `reader_positions` 的数据库写入 API
  /// （`FushiDatabase.upsertReaderPosition`）。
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

  /// 进度仓里不在写口里的落库引用（只在 [storeEntry] 里判，额度恒为 0）：调数据库写入
  /// API、碰表对象或 manager API、引用打了 `@progressWriter` 的成员（含私有落库内核
  /// `_commit` / `_commitInTransaction`），所在的成员却不是打了 `@progressWriter` 的
  /// 方法 / getter / setter / 顶层函数（没打注解的这些成员、字段或顶层变量的初始化式、
  /// 构造函数）。
  ///
  /// [commitKind] 按注解认写口，这一类保证注解不靠定义处自愿：进度仓里一个成员只要
  /// 碰到落库路径（直接碰，或委托给别的写口 / 拿它的 tear-off），它自己就必须是打了
  /// 注解的写口，外部对它的每个引用于是都进 [commitKind] 的账。字段 / 构造函数持有
  /// 落库路径（`_k = _commitInTransaction`）一律报：字段上的注解不跟到它的隐式 getter，
  /// 外部引用认不出来，所以写口只能是方法 / getter / setter / 顶层函数。
  ///
  /// 写口里落库路径的值离开这一次执行（存起来、交给别的调用、return 出去、生成器体里
  /// 落库），以及写口让出控制之后再读进度仓状态（被写口外的人续上执行），同样算这一类
  /// （判据见规则 `ReaderPositionSingleWriter` 的类注释）。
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
      'fushi/lib/src/media/manga/reader/manga_fushi_page.dart',
      commitKind,
      1,
      '漫画阅读器的唯一写口 _persistPosition（会话提交，章级进度随同一事务）',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/reader_history/remote.part.dart',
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
      '互联 client 落地对端进度（比较后写入，单卷漫画章级随同一事务）',
    ),
    Allowance(
      'packages/fushi_engine/lib/sync/local_library_host_service/books.part.dart',
      commitKind,
      1,
      '本机作互联 host 时对端 putBookProgress（寄存器裁决后比较后写入）',
    ),
    Allowance(
      'fushi/lib/src/media/kavita/kavita_book_service.dart',
      commitKind,
      2,
      'Kavita 后台对账采用服务器进度 / 服务器标已读未读后对齐本地',
    ),
    Allowance(
      'fushi/lib/src/media/kavita/kavita_epub_sync.dart',
      commitKind,
      1,
      'Kavita 开书对账采用服务器进度',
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
      'fushi/lib/src/sync/backup_merge_engine.dart',
      commitKind,
      1,
      '备份合并导入：src 库的阅读位置整批经进度仓 commitAll（来源更新 / 只补缺才落）',
    ),
    Allowance(
      'fushi/lib/src/sync/backup_service.dart',
      sqlKind,
      1,
      '备份导出：没勾「进度」时清空导出副本里的 reader_positions（副本库，不是本库的进度写者）',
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
