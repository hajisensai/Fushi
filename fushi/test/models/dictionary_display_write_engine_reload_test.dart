// 架构重构 J3：引擎重排是「装载输入」的派生，而且**只有一个判据**。
//
// 仓库这一层不预判「这次写入影不影响引擎」：每一次本机词典写入都请求一次派生
// （`onCacheRebuild`），是否真的重装只看派生出的 `EngineLoadSpec` 与引擎里那份是否
// 相等。此前仓库里另有一份字段白名单（`engineLoadInputsEqual`）做预筛——第二个判据，
// 漏一个字段就是「写了但引擎没跟上」的静默通路（fail-open），已删。
//
// 引擎那一层（spec 相等就不排期：纯显示写入不会让引擎重装）见
// `packages/fushi_dictionary/test/engine_load_spec_test.dart`。

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/dictionary_repository.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';

void main() {
  group('每一次本机词典写入都请求派生，仓库不预筛', () {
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

    test('改显示名：请求派生（spec 相等与否由引擎判）', () async {
      await repo.setDictionaryDisplayName(dict('A'), '我的词典');
      expect(dict('A').displayName, '我的词典');
      expect(rebuilds, 1);
    });

    test('折叠 / 展开：每次写入各请求一次', () async {
      await repo.setDictionaryCollapseState(
        dict('A'),
        'ja',
        DictionaryCollapseState.collapsed,
      );
      await repo.cycleDictionaryCollapseState(dict('A'), 'ja');
      expect(rebuilds, 2);
    });

    test('开关：请求派生', () async {
      await repo.setDictionaryHidden(dict('A'), 'ja', true);
      expect(rebuilds, 1);
      // 写回同一个值：仓库照样请求（它不比较字段），引擎按 spec 相等不动。
      await repo.setDictionaryHidden(dict('A'), 'ja', true);
      expect(rebuilds, 2);
    });

    test('重排顺序：一次批量写入只请求一次', () async {
      await repo.updateDictionaryOrder(<Dictionary>[
        dict('A').copyWith(order: 1),
        dict('B').copyWith(order: 0),
      ]);
      expect(rebuilds, 1);
    });

    test('persistDictionary（导入 / 覆盖导入）：元数据没变也请求——磁盘字节可能换了', () async {
      await repo.persistDictionary(dict('A'));
      expect(rebuilds, 1);
    });
  });
}
