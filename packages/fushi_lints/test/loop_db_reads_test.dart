import 'package:fushi_lints/src/ledger/ledger.dart';
import 'package:fushi_lints/src/ledger/loop_db_reads.dart';
import 'package:fushi_lints/src/rules/loop_db_reads.dart';

import 'rule_test_base.dart';

void main() {
  defineRuleTests<LoopDbReadsInAppTest>(
    LoopDbReadsInAppTest.new,
    <String, RuleCase<LoopDbReadsInAppTest>>{
      'everyLoopForm_reported': (LoopDbReadsInAppTest t) async {
        const String src = '''
import 'package:fushi_core/fushi_core.dart';

Future<void> f(FushiDatabase db, List<String> keys) async {
  for (final String key in keys) {
    await db.getVideoBookByBookUid(key);
  }
  for (int i = 0; i < keys.length; i++) await db.getEpubBookByUid(keys[i]);
  while (await db.getItemImages(keys.first) != null) {}
  do {
    await db.getVideoScrapeMeta(keys.first);
  } while (keys.isEmpty);
}
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'getVideoBookByBookUid'),
          t.lintAt(src, 'getEpubBookByUid'),
          t.lintAt(src, 'getItemImages'),
          t.lintAt(src, 'getVideoScrapeMeta'),
        ]);
      },
      'closuresCollectionForAndTopLevel_reported':
          (LoopDbReadsInAppTest t) async {
            const String src = '''
import 'package:fushi_core/fushi_core.dart';

Future<void> f(FushiDatabase db, List<String> keys) async {
  await Future.wait<void>(keys.map((String k) => db.getEpubBookByUid(k)));
  final List<Object?> books = <Object?>[
    for (final String k in keys) await db.getVideoBookByBookUid(k),
  ];
  for (final Object? row in books) {
    await loadVideoMetadataWork(db, row);
  }
  for (final String k in keys) {
    final Future<Object?> Function(String) read = db.getItemImages;
    await read(k);
  }
}
''';
            await t.assertDiagnostics(src, <ExpectedDiagnostic>[
              t.lintAt(src, 'getEpubBookByUid'),
              t.lintAt(src, 'getVideoBookByBookUid'),
              t.lintAt(src, 'loadVideoMetadataWork'),
              t.lintAt(src, 'getItemImages'),
            ]);
          },
      'onceAndBatchAndLookalikes_clean': (LoopDbReadsInAppTest t) async {
        await t.assertNoDiagnostics('''
import 'package:fushi_core/fushi_core.dart';

class Other {
  Future<Object?> getVideoBookByBookUid(String key) async => null;
}

Future<void> f(FushiDatabase db, Other other, List<String> keys) async {
  await db.getVideoBookByBookUid(keys.first);
  final Map<String, Object> rows = await db.videoBooksByUids(<String>[
    for (final String k in keys) k,
  ]);
  for (final String k in keys) {
    rows[k];
    await other.getVideoBookByBookUid(k);
  }
  for (final Object? _ in <Object?>[await db.getEpubBookByUid(keys.first)]) {}
}
''');
      },
    },
  );
  defineRuleTests<LoopDbReadsInEngineTest>(
    LoopDbReadsInEngineTest.new,
    <String, RuleCase<LoopDbReadsInEngineTest>>{
      'allowance_exact_exceeded_stale': (LoopDbReadsInEngineTest t) async {
        final (String path, String kind) = _singleEngineAllowance();
        final String once =
            '''
import 'package:fushi_core/fushi_core.dart';

Future<void> f(FushiDatabase db, List<String> keys) async {
  for (final String key in keys) {
    await db.$kind(key);
  }
}
''';
        await t.assertNoDiagnosticsInFile(t.writePackageFile(path, once));
        await t.assertDiagnosticsInFile(
          t.writePackageFile('lib/media/other.dart', once),
          <ExpectedDiagnostic>[t.lintAt(once, kind)],
        );
      },
      'allowance_unused_isStale': (LoopDbReadsInEngineTest t) async {
        final (String path, String _) = _singleEngineAllowance();
        await t.assertDiagnosticsInFile(
          t.writePackageFile(path, 'void f() {}\n'),
          <ExpectedDiagnostic>[t.staleAllowance()],
        );
      },
    },
  );
}

/// 账里 fushi_engine 的一条「某文件只豁免一处」：返回包内路径与读口名。
(String, String) _singleEngineAllowance() {
  final List<Allowance> all = LoopDbReads.ledger.allowances;
  final Allowance one = all.firstWhere(
    (Allowance a) =>
        a.count == 1 &&
        a.kind == 'getVideoBookByBookUid' &&
        a.path.startsWith('packages/fushi_engine/') &&
        all.where((Allowance b) => b.path == a.path).length == 1,
  );
  return (one.path.substring('packages/fushi_engine/'.length), one.kind);
}

const String _fushiCore = '''
class FushiDatabase {
  Future<Object?> getVideoBookByBookUid(String key) async => null;
  Future<Object?> getEpubBookByUid(String key) async => null;
  Future<Object?> getItemImages(String key) async => null;
  Future<Object?> getVideoScrapeMeta(String key) async => null;
  Future<Map<String, Object>> videoBooksByUids(List<String> keys) async =>
      <String, Object>{};
}

Future<Object?> loadVideoMetadataWork(FushiDatabase db, Object? row) async =>
    null;
''';

class LoopDbReadsInAppTest extends FushiRuleTest {
  @override
  void setUp() {
    rule = LoopDbReadsRule();
    newPackage('fushi_core').addFile('lib/fushi_core.dart', _fushiCore);
    super.setUp();
  }
}

class LoopDbReadsInEngineTest extends LoopDbReadsInAppTest {
  @override
  String get packageDir => 'packages/fushi_engine';
}
