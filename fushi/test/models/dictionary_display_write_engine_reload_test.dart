// 架构重构 J3：引擎重排是「装载输入」的派生，不是每次元数据写入的副作用。
//
// 此前 `DictionaryRepository` 的每一次发布都无条件调引擎重排回调：折叠、改显示名这类
// 纯显示写入也会触发 UI isolate 上逐本 `existsSync` 的盘点，并让下一次查词把整套词典
// 卸了重装。现在只有可能影响装载的写入（装载输入变了，或磁盘字节可能换了）才调回调。
//
// 本文件守仓库这一层；引擎那一层（派生出的 spec 与当前那份相等就不排期）见
// `packages/fushi_dictionary/test/engine_load_spec_test.dart`。

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/dictionary_repository.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';

void main() {
  group('显示写入不碰引擎，装载写入才重排', () {
    late FushiDatabase db;
    late DictionaryRepository repo;
    late int rebuilds;

    setUp(() async {
      db = FushiDatabase.forTesting(NativeDatabase.memory());
      rebuilds = 0;
      repo = DictionaryRepository(db, onCacheRebuild: () => rebuilds++);
      for (final (int i, String name) in <String>['A', 'B'].indexed) {
        await db.upsertDictionaryMeta(
          DictionaryMetadataCompanion(
            name: Value<String>(name),
            formatKey: const Value<String>('yomichan'),
            order: Value<int>(i),
            type: const Value<String>('term'),
          ),
        );
      }
      await repo.loadFromDb();
      rebuilds = 0;
    });

    tearDown(() async {
      repo.dispose();
      await db.close();
    });

    Dictionary dict(String name) =>
        repo.dictionaries.firstWhere((Dictionary d) => d.name == name);

    test('改显示名：不重排', () async {
      await repo.setDictionaryDisplayName(dict('A'), '我的词典');
      expect(dict('A').displayName, '我的词典');
      expect(rebuilds, 0);
    });

    test('折叠 / 展开：不重排', () async {
      await repo.setDictionaryCollapseState(
        dict('A'),
        'ja',
        DictionaryCollapseState.collapsed,
      );
      await repo.cycleDictionaryCollapseState(dict('A'), 'ja');
      expect(rebuilds, 0);
    });

    test('开关：重排', () async {
      await repo.setDictionaryHidden(dict('A'), 'ja', true);
      expect(rebuilds, 1);
      // 写回同一个值：装载输入没变，不重排。
      await repo.setDictionaryHidden(dict('A'), 'ja', true);
      expect(rebuilds, 1);
    });

    test('重排顺序：重排（桶内顺序是引擎的词典优先级）', () async {
      await repo.updateDictionaryOrder(<Dictionary>[
        dict('A').copyWith(order: 1),
        dict('B').copyWith(order: 0),
      ]);
      expect(rebuilds, 1);
    });

    test('persistDictionary（导入 / 覆盖导入）：元数据没变也重排——磁盘字节可能换了', () async {
      await repo.persistDictionary(dict('A'));
      expect(rebuilds, 1);
    });
  });

  group('engineLoadInputsEqual（哪些字段算装载输入）', () {
    Dictionary base() => Dictionary(
      name: 'A',
      formatKey: 'yomichan',
      order: 0,
      type: DictionaryType.term,
      metadata: const <String, String>{'k': 'v'},
      hiddenLanguages: const <String>[],
      collapsedLanguages: const <String>[],
    );

    test('纯显示字段不算', () {
      final Dictionary a = base();
      final Dictionary b = base()
        ..displayName = '别名'
        ..collapsedLanguages = <String>['ja']
        ..expandedLanguages = <String>['en'];
      expect(DictionaryRepository.engineLoadInputsEqual(a, b), isTrue);
    });

    test('类型 / 顺序 / 开关 / 手动语言 / metadata 都算', () {
      final Dictionary a = base();
      for (final Dictionary b in <Dictionary>[
        base().copyWith(type: DictionaryType.kanji),
        base().copyWith(order: 3),
        base()..hiddenLanguages = <String>['ja'],
        base()..languageOverride = 'zh',
        base().copyWith(metadata: const <String, String>{'k': 'w'}),
      ]) {
        expect(DictionaryRepository.engineLoadInputsEqual(a, b), isFalse);
      }
    });
  });
}
