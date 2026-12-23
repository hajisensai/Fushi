import 'ledger.dart';

/// `fushi_video_rows_via_intake` 的账。规则说明见
/// `lib/src/rules/video_rows_via_intake.dart`。
///
/// 视频条目表（`video_books`）的新建 / 覆盖只经入库单一入口 `VideoLibraryIntake`
/// （架构重构 E4）。三种写法各一个 kind：
///
/// - [upsertKind]：调用 / tear-off fushi_core `FushiDatabase.upsertVideoBook` 与它的批量版
///   `upsertVideoBooks`（[upsertMethods]）——只许入口本身（[intakeFile]）；
/// - [tableInsertKind]：对视频条目表的 drift 新建 / 整行覆盖（`into(videoBooks)`、Batch
///   与 `TableStatements` 的 `insert*` / `replace*`、`update(videoBooks).replace`）——只许那一个
///   写入原语的定义处（[primitiveFile]）；
/// - [sqlInsertKind]：字符串里写 `INSERT … INTO video_books` 的裸 SQL。
abstract final class VideoRowsViaIntake {
  static const String ruleName = 'fushi_video_rows_via_intake';

  static const String upsertKind = 'upsertVideoBook';

  /// 算作 [upsertKind] 的写入原语：单条与批量。
  static const Set<String> upsertMethods = <String>{
    'upsertVideoBook',
    'upsertVideoBooks',
  };
  static const String tableInsertKind = 'drift insert/replace on videoBooks';
  static const String sqlInsertKind = 'INSERT INTO video_books';

  /// 入库单一入口。
  static const String intakeFile =
      'packages/fushi_engine/lib/media/video/video_library_intake.dart';

  /// 写入原语 `upsertVideoBook` 的定义处。
  static const String primitiveFile =
      'packages/fushi_core/lib/src/database/database_prefs_media.part.dart';

  static final RuleLedger ledger = RuleLedger(
    name: ruleName,
    scope: const <String>[
      'fushi/lib/',
      'packages/fushi_core/lib/',
      'packages/fushi_engine/lib/',
      'packages/fushi_server/lib/',
    ],
    kinds: const <String>{upsertKind, tableInsertKind, sqlInsertKind},
    allowances: const <Allowance>[
      Allowance(
        'fushi/lib/src/sync/backup_merge/backup_merge_engine.dart',
        sqlInsertKind,
        1,
        '备份合并按表 INSERT…SELECT 搬行（与其余各表同一机制）：恢复的是备份里已有身份的'
            '行，不是入库，不经身份解析',
      ),
    ],
    uncounted: const <String, List<String>>{
      upsertKind: <String>[intakeFile],
      tableInsertKind: <String>[primitiveFile],
    },
  );
}
