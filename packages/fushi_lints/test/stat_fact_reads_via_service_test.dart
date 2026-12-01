import 'package:fushi_lints/src/ledger/stat_fact_reads_via_service.dart';
import 'package:fushi_lints/src/ratchet.dart' show Allowance;
import 'package:fushi_lints/src/rules/stat_fact_reads_via_service.dart';
import 'package:test/test.dart' show expect, isTrue, test;

import 'rule_test_base.dart';

void main() {
  defineRuleTests<StatFactReadsInAppTest>(
    StatFactReadsInAppTest.new,
    <String, RuleCase<StatFactReadsInAppTest>>{
      'call_reported': (StatFactReadsInAppTest t) async {
        const String src = '''
import 'package:fushi_core/src/database/database.dart';

Future<List<int>> f(FushiDatabase db) => db.getAllReadingStatistics();
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'getAllReadingStatistics'),
        ]);
      },
      'mixinMember_viaPublicLibrary_reported':
          (StatFactReadsInAppTest t) async {
            // part 里的 mixin 方法、经导出它的公开库引用，照样认。
            const String src = '''
import 'package:fushi_core/fushi_core.dart';

Future<List<int>> f(FushiDatabase db) => db.getStudySegments(profileId: 1);
''';
            await t.assertDiagnostics(src, <ExpectedDiagnostic>[
              t.lintAt(src, 'getStudySegments'),
            ]);
          },
      'tearOff_and_subclass_reported': (StatFactReadsInAppTest t) async {
        const String src = '''
import 'package:fushi_core/fushi_core.dart';

class Mine extends FushiDatabase {}

Future<List<int>> Function() g(Mine db) => db.getAllMiningStatistics;
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'getAllMiningStatistics'),
        ]);
      },
      'sameName_elsewhere_and_docComment_clean':
          (StatFactReadsInAppTest t) async {
            await t.assertNoDiagnostics('''
import 'package:fushi_core/fushi_core.dart';

class Other {
  Future<List<int>> getAllReadingStatistics() async => <int>[];
}

/// Unlike [FushiDatabase.getAllReadingStatistics], this is cached.
Future<List<int>> f(Other o) => o.getAllReadingStatistics();
''');
          },
      'statsModule_uncounted': (StatFactReadsInAppTest t) async {
        final String path = t.writePackageFile('lib/src/stats/goals.dart', '''
import 'package:fushi_core/fushi_core.dart';

Future<List<int>> f(FushiDatabase db) => db.getAllMiningStatistics();
''');
        await t.assertNoDiagnosticsInFile(path);
      },
      'testDirectory_notInScope': (StatFactReadsInAppTest t) async {
        final String path = t.writePackageFile('test/a_test.dart', '''
import 'package:fushi_core/fushi_core.dart';

Future<List<int>> f(FushiDatabase db) => db.getAllReadingStatistics();
''');
        await t.assertNoDiagnosticsInFile(path);
      },
      'allowance_exactCount_clean': (StatFactReadsInAppTest t) async {
        final String path = t.writePackageFile(_compareDialog, '''
import 'package:fushi_core/fushi_core.dart';

Future<List<int>> f(FushiDatabase db) => db.getAllReadingStatistics();
''');
        await t.assertNoDiagnosticsInFile(path);
      },
      'allowance_isPerMethod_and_overCount_reported':
          (StatFactReadsInAppTest t) async {
            const String src = '''
import 'package:fushi_core/fushi_core.dart';

Future<List<int>> f(FushiDatabase db) => db.getAllReadingStatistics();
Future<List<int>> g(FushiDatabase db) => db.getAllReadingStatistics();
Future<List<int>> h(FushiDatabase db) => db.getAllVideoHourlyLogs();
''';
            final String path = t.writePackageFile(_compareDialog, src);
            await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
              t.lintAt(src, 'getAllReadingStatistics'),
              t.lintAt(src, 'getAllReadingStatistics', occurrence: 1),
              t.lintAt(src, 'getAllVideoHourlyLogs'),
            ]);
          },
      'allowance_unused_isStale': (StatFactReadsInAppTest t) async {
        final String path = t.writePackageFile(_compareDialog, '''
void f() {}
''');
        await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
          t.staleAllowance(),
        ]);
      },
    },
  );
  defineRuleTests<StatFactReadsInEngineTest>(
    StatFactReadsInEngineTest.new,
    <String, RuleCase<StatFactReadsInEngineTest>>{
      'engineLib_reported': (StatFactReadsInEngineTest t) async {
        const String src = '''
import 'package:fushi_core/fushi_core.dart';

Future<List<int>> f(FushiDatabase db) => db.getFavoriteSentenceStatRows();
''';
        await t.assertDiagnostics(src, <ExpectedDiagnostic>[
          t.lintAt(src, 'getFavoriteSentenceStatRows'),
        ]);
      },
      'engineStats_uncounted': (StatFactReadsInEngineTest t) async {
        final String path = t.writePackageFile('lib/stats/stat_facts.dart', '''
import 'package:fushi_core/fushi_core.dart';

Future<List<int>> f(FushiDatabase db) => db.getAllReadingHourlyLogs();
''');
        await t.assertNoDiagnosticsInFile(path);
      },
    },
  );

  test('账本：每种读取都把统计模块记为不计数，豁免只用管着的 kind', () {
    for (final String read in StatFactReads.factReads) {
      expect(
        StatFactReads.ledger.isUncounted(
          'packages/fushi_engine/lib/stats/stat_facts.dart',
          read,
        ),
        isTrue,
        reason: read,
      );
    }
    for (final Allowance a in StatFactReads.exemptions) {
      expect(StatFactReads.factReads.contains(a.kind), isTrue, reason: a.path);
    }
  });
}

const String _compareDialog = 'lib/src/sync/sync_compare_dialog.dart';

const String _database = '''
part 'database_statistics.part.dart';

class FushiDatabase with _FushiDbStatistics {
  Future<List<int>> getAllReadingStatistics() async => <int>[];
  Future<List<int>> getAllVideoHourlyLogs() async => <int>[];
  Future<List<int>> getAllReadingHourlyLogs() async => <int>[];
  Future<List<int>> getAllMiningStatistics() async => <int>[];
  Future<List<int>> getFavoriteSentenceStatRows() async => <int>[];
}
''';

const String _statisticsPart = '''
part of 'database.dart';

mixin _FushiDbStatistics {
  Future<List<int>> getStudySegments({int? profileId}) async => <int>[];
}
''';

abstract class _StatFactReadsTest extends FushiRuleTest {
  @override
  void setUp() {
    rule = StatFactReadsViaService();
    newPackage('fushi_core')
      ..addFile('lib/fushi_core.dart', "export 'src/database/database.dart';")
      ..addFile('lib/src/database/database.dart', _database)
      ..addFile(
        'lib/src/database/database_statistics.part.dart',
        _statisticsPart,
      );
    super.setUp();
  }
}

class StatFactReadsInAppTest extends _StatFactReadsTest {}

class StatFactReadsInEngineTest extends _StatFactReadsTest {
  @override
  String get packageDir => 'packages/fushi_engine';
}
