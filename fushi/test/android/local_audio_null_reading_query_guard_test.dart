import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:test/test.dart';

import '../helpers/dart_decl_ast.dart';
import '../helpers/source_guard.dart';

/// 应用内反馈 Dd9HikrfRx source-scan guard：本地音频库的「读音精确优先」查询在
/// Dart（[LocalAudioDb]，桌面端）与 Android 原生（`TtsChannelHandler`）各有一份。
/// Yomitan 本地音频库里 forvo 行的 reading 全是 NULL；旧写法 `reading = ?` 在别的
/// 子来源有一行读音精确命中时把 forvo 整体排除，日语词永远出不了 Forvo。两端必须
/// 用同一条把 NULL 读音算作命中的 SQL —— Android 原生 SQLiteDatabase 在这里跑不了，
/// 故逐字比对 Java 源码里的 SQL 与 Dart 侧那条。
void main() {
  final File dartDb = File(
    '../packages/fushi_engine/lib/dictionary/local_audio_db.dart',
  );
  final File ttsHandler = File(
    'android/app/src/main/java/app/fushi/reader/TtsChannelHandler.java',
  );

  // 插值表达式不属于 SQL 常量文本，不能让它两侧的片段误拼成一个词。
  String literalText(StringLiteral node) => switch (node) {
    AdjacentStrings() => node.strings.map(literalText).join(),
    StringInterpolation() =>
      node.elements
          .map(
            (InterpolationElement e) =>
                e is InterpolationString ? e.value : '\u0000',
          )
          .join(),
    _ => node.stringValue ?? '',
  };

  const String exactSql =
      'SELECT file, source FROM entries '
      'WHERE expression = ? AND (reading = ? OR reading IS NULL) '
      'ORDER BY reading IS NULL, rowid';

  test('Dart query treats a NULL reading as a match', () {
    final DartSource db = DartSource.file(dartDb.path);
    final List<String> queries = nodesOf<StringLiteral>(
      db.body('_queryMetas'),
    ).map(literalText).toList();
    expect(queries, contains(startsWith(exactSql)));
    expect(
      nodesOf<StringLiteral>(db.unit).map(literalText),
      isNot(contains(contains('AND reading = ?'))),
    );
  });

  test('Android native query uses the very same SQL', () {
    final String src = maskComments(ttsHandler.readAsStringSync());
    final String sql = initializerExpression(
      src,
      'LOCAL_AUDIO_READING_MATCH_SQL',
    )!;
    final RegExp join = RegExp(r'"\s*\+\s*"');
    expect(sql.replaceAll(join, ''), '"$exactSql"');
    expect(src.replaceAll(join, ''), isNot(contains('AND reading = ?')));
    // 这条 SQL 只在 queryLocalAudioEntries 里跑一次；单条查询与「选择音频源」
    // 全量查询两处都必须经它（逐词形候选循环），不各自手写一份。
    expect(
      RegExp(
        r'rawQuery\(\s*LOCAL_AUDIO_READING_MATCH_SQL\b',
      ).allMatches(src).length,
      1,
    );
    expect(
      RegExp(
        r'queryLocalAudioEntries\(\s*db,\s*candidate,',
      ).allMatches(src).length,
      2,
      reason: '单条查询与「选择音频源」全量查询两处都必须经 queryLocalAudioEntries',
    );
    expect(
      RegExp(
        r'for \(String candidate : expressionCaseCandidates\(expression\)\)',
      ).allMatches(src).length,
      2,
      reason: '两处都必须按大小写候选词形逐个试（原词优先）',
    );
  });

  test('Both sides try case variants in the same order', () {
    // Dart 侧集合字面量与 Java 侧 out.add(...) 序列都必须是
    // 原词 → 全小写 → 首字母大写 → 逐词首字母大写 → 全大写。
    const List<String> order = <String>[
      'expression',
      'lower',
      'sentence',
      'title',
      'upper',
    ];
    final String dart = dartDb.readAsStringSync();
    final Match? dartSet = RegExp(
      r'return <String>\{\s*expression,\s*lower,\s*sentence,\s*title,\s*'
      r'expression\.toUpperCase\(\),\s*\}',
    ).firstMatch(dart);
    expect(dartSet, isNotNull, reason: 'Dart 候选顺序被改了：$order');
    final String java = ttsHandler.readAsStringSync();
    final Match? javaAdds = RegExp(
      r'out\.add\(expression\);\s*out\.add\(lower\);\s*out\.add\(sentence\);\s*'
      r'out\.add\(title\.toString\(\)\);\s*'
      r'out\.add\(expression\.toUpperCase\(Locale\.ROOT\)\);',
    ).firstMatch(java);
    expect(javaAdds, isNotNull, reason: 'Java 候选顺序与 Dart 不一致：$order');
  });
}
