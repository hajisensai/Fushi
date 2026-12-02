// 正则抠 Dart 源码守卫（fushi/test/build/regex_declaration_body_guard_test.dart）的两张表
// ——账本 `regexDartSourceCaptureLedger` 与豁免表 `_notDartSource`——相对基线「只随判据
// 收紧而升」（#4830 第六审）。
//
// 为什么不在守卫测试里比：守卫跑在 dist worker 的工作树快照与 PR CI 的浅克隆上，拿不到
// 基线的历史；守卫只管「表 == 现状」，「表相对基线只减不增」要全历史，由
// 仓库根 tool/regex_ledger/bin/regex_ledger_monotonic.dart 在 history-guard.yml 的全历史 job 里跑。
//
// 规则：基线 → 现在，新键或处数上调即红；唯一放行条件是同一 diff 里判据文件
// （[judgeFiles]）本身改了——账本只能随判据收紧而升，不能为躲判据往表里加。
//
// 两张表按语法树取条目（不拿正则扫 Dart 源码，守卫要禁的正是那个）。
import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';

/// 判据：改了它们才放行表的上调（仓库相对路径）。
const List<String> judgeFiles = <String>[
  'fushi/test/helpers/dart_source_regex_scan.dart',
  'fushi/test/helpers/dart_resolved_tree.dart',
];

/// 账本所在文件（仓库相对路径）。
const String ledgerFile =
    'fushi/test/build/regex_dart_source_capture_ledger.dart';

/// 豁免表 `_notDartSource` 所在文件（守卫本身，仓库相对路径）。
const String guardFile =
    'fushi/test/build/regex_declaration_body_guard_test.dart';

/// [was] → [now] 里上调的条目（新键、处数变大）；[judgeChanged] 时全部放行。键是
/// 「文件」（账本）或「文件 ⟂ 正则」（豁免表），[table] 只用于提示。
List<String> ratchetProblems({
  required Map<String, int> was,
  required Map<String, int> now,
  required bool judgeChanged,
  required String table,
}) => <String>[
  if (!judgeChanged)
    for (final MapEntry<String, int> e in now.entries)
      if (e.value > (was[e.key] ?? 0))
        '$table 的 ${e.key} ${was[e.key] ?? 0} → ${e.value}：相对基线上调，'
            '而判据（${judgeFiles.join('、')}）在这次 diff 里没改。账本 / 豁免表只能随'
            '判据收紧而升：新增的改走语法树或改进判据，不许往表里加',
];

/// 两张表的基线版与现在版源码（文件不存在为 null）对比出的全部问题。
List<String> monotonicProblems({
  required String? baseLedger,
  required String? headLedger,
  required String? baseGuard,
  required String? headGuard,
  required bool judgeChanged,
}) => <String>[
  ...ratchetProblems(
    was: parseLedger(baseLedger),
    now: parseLedger(headLedger),
    judgeChanged: judgeChanged,
    table: '账本',
  ),
  ...ratchetProblems(
    was: parseExemptions(baseGuard),
    now: parseExemptions(headGuard),
    judgeChanged: judgeChanged,
    table: '_notDartSource',
  ),
];

/// 一份账本源码里 `regexDartSourceCaptureLedger` 的条目（没有为空）。
Map<String, int> parseLedger(String? source) => <String, int>{
  for (final MapLiteralEntry e in _mapEntriesOf(
    source,
    'regexDartSourceCaptureLedger',
  ))
    if (e.key case final SimpleStringLiteral k)
      if (e.value case final IntegerLiteral v) k.value: v.value ?? 0,
};

/// 一份守卫源码里 `_notDartSource` 的「文件 ⟂ 正则 → 处数」。值是 `(语料, 处数)`；旧格式
/// （值只是语料说明字符串、没有处数）按 1 处算。
Map<String, int> parseExemptions(String? source) => <String, int>{
  for (final MapLiteralEntry f in _mapEntriesOf(source, '_notDartSource'))
    if (f.key case final SimpleStringLiteral file)
      if (f.value case final SetOrMapLiteral inner)
        for (final CollectionElement p in inner.elements)
          if (p case MapLiteralEntry(key: final SimpleStringLiteral pattern))
            '${file.value} ⟂ ${pattern.value}': switch (p.value) {
              RecordLiteral(fields: [_, IntegerLiteral(:final int? value)]) =>
                value ?? 0,
              _ => 1,
            },
};

List<MapLiteralEntry> _mapEntriesOf(String? source, String variable) {
  if (source == null) return const <MapLiteralEntry>[];
  final CompilationUnit unit = parseString(
    content: source,
    throwIfDiagnostics: false,
  ).unit;
  for (final CompilationUnitMember d in unit.declarations) {
    if (d is! TopLevelVariableDeclaration) continue;
    for (final VariableDeclaration v in d.variables.variables) {
      final Expression? init = v.initializer;
      if (v.name.lexeme == variable && init is SetOrMapLiteral) {
        return <MapLiteralEntry>[
          for (final CollectionElement e in init.elements)
            if (e is MapLiteralEntry) e,
        ];
      }
    }
  }
  return const <MapLiteralEntry>[];
}
