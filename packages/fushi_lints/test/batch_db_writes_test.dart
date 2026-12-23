import 'package:fushi_lints/src/ledger/batch_db_writes.dart';
import 'package:fushi_lints/src/rules/batch_db_writes.dart';

import 'rule_test_base.dart';

void main() {
  defineRuleTests<BatchDbWritesInAppTest>(
    BatchDbWritesInAppTest.new,
    <String, RuleCase<BatchDbWritesInAppTest>>{
      'everyLoopForm_reported': (BatchDbWritesInAppTest t) async {
        const String src = '''
import 'package:fushi_core/fushi_core.dart';

Future<void> f(FushiDatabase db, List<String> keys) async {
  for (final String key in keys) {
    await db.addToCollection(1, key);
  }
  for (int i = 0; i < keys.length; i++) await db.removeFromCollection(1, keys[i]);
  while (keys.isNotEmpty) {
    if (keys.length > 1) await db.setEpubBookCompleted(keys.removeLast());
  }
  do {
    await db.addToCollectionRaw(1, keys.first);
  } while (keys.isEmpty);
}
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'addToCollection'),
          t.lintAt(src, 'removeFromCollection'),
          t.lintAt(src, 'setEpubBookCompleted'),
          t.lintAt(src, 'addToCollectionRaw'),
        ]);
      },
      'closuresAndCollectionFor_reported': (BatchDbWritesInAppTest t) async {
        const String src = '''
import 'package:fushi_core/fushi_core.dart';

Future<void> f(FushiDatabase db, List<String> keys) async {
  await Future.wait<void>(keys.map((String k) => db.addToCollection(1, k)));
  await Future.wait<void>(<Future<void>>[
    for (final String k in keys) db.removeFromCollection(1, k),
  ]);
  for (final String k in keys) {
    await db.transaction(() async {
      await db.setEpubBookCompleted(k);
    });
  }
}
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'addToCollection'),
          t.lintAt(src, 'removeFromCollection'),
          t.lintAt(src, 'setEpubBookCompleted'),
        ]);
      },
      'onceAndBatchAndLookalikes_clean': (BatchDbWritesInAppTest t) async {
        await t.assertNoDiagnostics('''
import 'package:fushi_core/fushi_core.dart';

class Other {
  Future<List<String>> addToCollection(int id, String key) async => <String>[];
}

Future<void> f(FushiDatabase db, Other other, List<String> keys) async {
  await db.addToCollection(1, keys.first);
  await db.transaction(() => db.removeFromCollection(1, keys.first));
  await db.addAllToCollection(1, <String>[for (final String k in keys) k]);
  for (final String k in await db.setEpubBookCompleted(keys.first)) {
    await other.addToCollection(1, k);
  }
}

class Menu {
  void build(FushiDatabase db, List<int> rows) {
    for (final int _ in rows) {
      _add(db);
    }
  }

  Future<void> _add(FushiDatabase db) => db.addToCollection(1, 'k');
}
''');
      },
    },
  );
  defineRuleTests<BatchDbWritesInEngineTest>(
    BatchDbWritesInEngineTest.new,
    <String, RuleCase<BatchDbWritesInEngineTest>>{
      'allowance_exact_exceeded_stale': (BatchDbWritesInEngineTest t) async {
        const String once = '''
import 'package:fushi_core/fushi_core.dart';

Future<void> f(FushiDatabase db, List<int> collections) async {
  for (final int id in collections) {
    await db.addAllToCollection(id, <String>['k']);
  }
}
''';
        final String path = _twoKindPath();
        // 这个文件在账上有两种单条写口，各用掉自己的名额。
        await t.assertNoDiagnosticsInFile(
          t.writePackageFile(path, '''
$once
Future<void> g(FushiDatabase db, List<String> names) async {
  for (final String name in names) {
    await db.createMediaCollection(name);
  }
}
'''),
        );
        final String other = t.writePackageFile('lib/media/other.dart', once);
        await t.assertDiagnosticsInFile(other, <ExpectedDiagnostic>[
          t.lintAt(once, 'addAllToCollection'),
        ]);
      },
      'allowance_unused_isStale': (BatchDbWritesInEngineTest t) async {
        final String path = _twoKindPath();
        await t.assertDiagnosticsInFile(
          t.writePackageFile(path, 'void f() {}\n'),
          <ExpectedDiagnostic>[t.staleAllowance(), t.staleAllowance()],
        );
      },
    },
  );
}

/// 账上恰好登记了 addAllToCollection 与 createMediaCollection 各一处的文件（相对引擎包）。
String _twoKindPath() {
  final Map<String, Set<String>> single = <String, Set<String>>{};
  for (final a in BatchDbWrites.ledger.allowances) {
    if (a.count == 1) (single[a.path] ??= <String>{}).add(a.kind);
  }
  return single.entries
      .firstWhere(
        (e) => e.value.containsAll(const <String>{
          'addAllToCollection',
          'createMediaCollection',
        }),
      )
      .key
      .substring('packages/fushi_engine/'.length);
}

const String _fushiCore = '''
class FushiDatabase {
  Future<void> addToCollection(int id, String key) async {}
  Future<void> addToCollectionRaw(int id, String key) async {}
  Future<void> addAllToCollection(int id, List<String> keys) async {}
  Future<void> removeFromCollection(int id, String key) async {}
  Future<List<String>> setEpubBookCompleted(String key) async => <String>[];
  Future<void> addTagToVideoBook(String uid, int tagId) async {}
  Future<int> createMediaCollection(String name) async => 0;
  Future<T> transaction<T>(Future<T> Function() action) => action();
}
''';

class BatchDbWritesInAppTest extends FushiRuleTest {
  @override
  void setUp() {
    rule = BatchDbWritesRule();
    newPackage('fushi_core').addFile('lib/fushi_core.dart', _fushiCore);
    super.setUp();
  }
}

class BatchDbWritesInEngineTest extends BatchDbWritesInAppTest {
  @override
  String get packageDir => 'packages/fushi_engine';
}
