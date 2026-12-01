import 'ledger.dart';

/// `fushi_reader_position_single_writer` 的账。规则说明见
/// `lib/src/rules/reader_position_single_writer.dart`。
///
/// 存量是 2026-12-01 纳入时的盘点（页面层与 `fushi/lib/src/reader/`）：小说阅读器的
/// 唯一写口与唯一的位置所有者，加上两个别的页面各自的进度写口（单一进度仓 M6/B 之前的
/// 存量，BUG-5655，只减不增）。
abstract final class ReaderPositionWriters {
  static const String ruleName = 'fushi_reader_position_single_writer';

  /// 调用 / 引用 `reader_positions` 的写入 API（`ReaderPositionRepository.save` /
  /// `delete`、`FushiDatabase.upsertReaderPosition` / `upsertReaderPositionIfUnchanged` /
  /// `deleteReaderPosition`）。
  static const String writeKind = 'positionWrite';

  /// 直接碰 `reader_positions` 表对象或它的 companion（drift 的 `into` / `update` /
  /// `delete` / `select`、手拼行）。页面层读写一律经 `ReaderPositionRepository`。
  static const String tableKind = 'positionTable';

  /// 新建阅读位置的所有者（`ReadingPositionMachine` / `ReadingPositionDriver`）。
  static const String ownerKind = 'positionOwner';

  /// 可写的位置值字段：类型是位置机的值类型（`ReadingAnchor` / `ReaderRestoreAnchor` /
  /// `ReadingPositionState` / `PositionSampleToken`）或落库模型 `ReaderPosition` 的非
  /// final 字段 / 顶层变量——位置的镜像。
  static const String mirrorKind = 'positionMirrorField';

  /// 位置机的唯一持有者：驱动器自己新建它。
  static const String driverEntry =
      'fushi/lib/src/reader/reading_position_driver.dart';

  static const String _bug5655 = '单一进度仓（M6/B）之前各页面自己的进度写口，BUG-5655';

  static const List<Allowance> exemptions = <Allowance>[
    // ALLOWANCES-BEGIN
    Allowance(
      'fushi/lib/src/pages/implementations/reader_fushi/navigation.part.dart',
      writeKind,
      1,
      '小说阅读器的唯一写口 _persistPosition（位置驱动器的 writePosition）',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/reader_fushi_page.dart',
      ownerKind,
      1,
      '阅读器页面唯一的位置所有者字段 _position（ReadingPositionDriver，G1）',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/reader_history/remote.part.dart',
      writeKind,
      1,
      '远程书架下载书后回填对端进度：$_bug5655',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/reader_history/remote.part.dart',
      tableKind,
      1,
      '同上一条，手拼 ReaderPositionsCompanion：$_bug5655',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/reader_pdf_page.dart',
      writeKind,
      1,
      'PDF 阅读器的位置写口：$_bug5655',
    ),
    // ALLOWANCES-END
  ];

  static const RuleLedger ledger = RuleLedger(
    name: ruleName,
    // 页面层与阅读器支撑库。数据层（fushi_core 的 DAO、fushi_audio 的
    // ReaderPositionRepository）是写入 API 的定义处，不在作用域；同步 / 互联 / Kavita 等
    // 非页面写者归单一进度仓（BUG-5655），由那一批把作用域扩到全 app。
    scope: <String>[
      'fushi/lib/src/pages/implementations/',
      'fushi/lib/src/reader/',
    ],
    kinds: <String>{writeKind, tableKind, ownerKind, mirrorKind},
    allowances: exemptions,
    uncounted: <String, List<String>>{
      ownerKind: <String>[driverEntry],
    },
  );
}
