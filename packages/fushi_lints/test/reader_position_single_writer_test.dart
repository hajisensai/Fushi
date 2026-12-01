import 'package:fushi_lints/src/ledger/reader_position_single_writer.dart';
import 'package:fushi_lints/src/ratchet.dart' show Allowance;
import 'package:fushi_lints/src/rules/reader_position_single_writer.dart';
import 'package:test/test.dart' show expect, test;

import 'rule_test_base.dart';

void main() {
  defineRuleTests<ReaderPositionWriterTest>(ReaderPositionWriterTest.new, <
    String,
    RuleCase<ReaderPositionWriterTest>
  >{
    // 复审的变异（wave2a）：在阅读器里绕开唯一写口、直接走数据库 API 写库。旧的文本
    // 守卫只认 `.save(bookUid:` 的调用形状，这一处漏过去了。
    'reviewMutation_databaseUpsertInReader_reported':
        (ReaderPositionWriterTest t) async {
          const String src = '''
import 'dart:async';

import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';

class AppModel {
  final FushiDatabase database = FushiDatabase();
}

class Page {
  final AppModel appModel = AppModel();

  Future<void> _persistPosition() async {
    final ReaderPositionRepository repo = ReaderPositionRepository(
      appModel.database,
    );
    await repo.save(bookUid: 'b', sectionIndex: 1);
  }

  void _syncPositionFromCurrentCue() {
    unawaited(
      appModel.database.upsertReaderPosition(
        ReaderPositionsCompanion.insert(bookUid: 'b'),
      ),
    );
  }
}
''';
          final String path = t.writePackageFile(_navigation, src);
          // 额度 1，命中 2：整文件的写入都报；companion 没有额度。
          await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
            t.lintAt(src, 'save'),
            t.lintAt(src, 'upsertReaderPosition'),
            t.lintAt(src, 'ReaderPositionsCompanion.insert'),
          ]);
        },
    'soleWriter_exactAllowance_clean': (ReaderPositionWriterTest t) async {
      final String path = t.writePackageFile(_navigation, '''
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';

Future<void> persist(FushiDatabase db) async {
  final ReaderPositionRepository repo = ReaderPositionRepository(db);
  await repo.findByBookUid('b');
  await repo.save(bookUid: 'b', sectionIndex: 1);
}
''');
      await t.assertNoDiagnosticsInFile(path);
    },
    'soleWriter_removed_isStale': (ReaderPositionWriterTest t) async {
      final String path = t.writePackageFile(_navigation, '''
void persist() {}
''');
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.staleAllowance(),
      ]);
    },
    'otherPage_repositorySave_reported': (ReaderPositionWriterTest t) async {
      const String src = '''
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';

Future<void> persist(FushiDatabase db) =>
    ReaderPositionRepository(db).save(bookUid: 'b', sectionIndex: 1);
''';
      final String path = t.writePackageFile(_otherPage, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, 'save'),
      ]);
    },
    'tearOff_cascade_prefix_reported': (ReaderPositionWriterTest t) async {
      const String src = '''
import 'package:fushi_audio/fushi_audio.dart' as audio;
import 'package:fushi_core/fushi_core.dart' as core;

void f(core.FushiDatabase db) {
  final audio.ReaderPositionRepository repo = audio.ReaderPositionRepository(db);
  final Future<int> Function(String) drop = db.deleteReaderPosition;
  repo..delete('b');
  drop('b');
}
''';
      final String path = t.writePackageFile(_otherPage, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, 'deleteReaderPosition'),
        t.lintAt(src, 'delete', occurrence: 1),
      ]);
    },
    'subclassOverride_reported': (ReaderPositionWriterTest t) async {
      const String src = '''
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';

class MyRepo extends ReaderPositionRepository {
  MyRepo(super.db);

  @override
  Future<void> save({required String bookUid, required int sectionIndex}) =>
      super.save(bookUid: bookUid, sectionIndex: sectionIndex);
}

Future<void> f(FushiDatabase db) async {
  await MyRepo(db).save(bookUid: 'b', sectionIndex: 1);
  await MyRepo(db).findByBookUid('b');
}
''';
      final String path = t.writePackageFile(_otherPage, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, 'save', occurrence: 1),
        t.lintAt(src, 'save', occurrence: 2),
      ]);
    },
    'driftTable_and_conditionalUpsert_reported':
        (ReaderPositionWriterTest t) async {
          const String src = '''
import 'package:fushi_core/fushi_core.dart';

Future<void> f(FushiDatabase db, ReaderPositionsCompanion row) async {
  await db.into(db.readerPositions).insert(row);
  await db.upsertReaderPositionIfUnchanged(row);
}
''';
          final String path = t.writePackageFile(_otherPage, src);
          await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
            t.lintAt(src, 'readerPositions'),
            t.lintAt(src, 'row', occurrence: 1),
            t.lintAt(src, 'upsertReaderPositionIfUnchanged'),
            t.lintAt(src, 'row', occurrence: 2),
          ]);
        },
    'sameNameElsewhere_reads_docs_clean': (ReaderPositionWriterTest t) async {
      final String path = t.writePackageFile(_otherPage, '''
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';

class Store {
  Future<void> save({required String bookUid}) async {}
  Future<void> upsertReaderPosition(Object row) async {}
}

/// Unlike [ReaderPositionRepository.save], this writes nothing.
Future<void> f(FushiDatabase db, Store store) async {
  await store.save(bookUid: 'b');
  await store.upsertReaderPosition(0);
  await ReaderPositionRepository(db).findByBookUid('b');
}
''');
      await t.assertNoDiagnosticsInFile(path);
    },
    'outOfScope_sync_clean': (ReaderPositionWriterTest t) async {
      final String path = t.writePackageFile('lib/src/sync/progress.dart', '''
import 'package:fushi_core/fushi_core.dart';

Future<void> f(FushiDatabase db) =>
    db.upsertReaderPosition(ReaderPositionsCompanion.insert(bookUid: 'b'));
''');
      await t.assertNoDiagnosticsInFile(path);
    },
    'owner_secondMachineInPage_reported': (ReaderPositionWriterTest t) async {
      const String src = '''
import 'package:fushi_engine/epub/reading_position_machine.dart';

class Shadow {
  final ReadingPositionMachine position = ReadingPositionMachine();
}
''';
      final String path = t.writePackageFile(_otherPage, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, 'ReadingPositionMachine', occurrence: 1),
      ]);
    },
    'owner_pageDriver_exactAllowance_clean':
        (ReaderPositionWriterTest t) async {
          t.writePackageFile(ReaderPositionWriterTest.driverInPackage, _driver);
          final String path = t.writePackageFile(_shell, '''
import '../../reader/reading_position_driver.dart';

class PageState {
  late final ReadingPositionDriver _position = ReadingPositionDriver();
  int get section => _position.hashCode;
}
''');
          await t.assertNoDiagnosticsInFile(path);
        },
    'owner_secondDriver_reported': (ReaderPositionWriterTest t) async {
      t.writePackageFile(ReaderPositionWriterTest.driverInPackage, _driver);
      const String src = '''
import '../../reader/reading_position_driver.dart';

class PageState {
  late final ReadingPositionDriver _position = ReadingPositionDriver();
  ReadingPositionDriver fresh() => ReadingPositionDriver();
}
''';
      final String path = t.writePackageFile(_shell, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, 'ReadingPositionDriver', occurrence: 1),
        t.lintAt(src, 'ReadingPositionDriver', occurrence: 3),
      ]);
    },
    'owner_driverCreatesMachine_uncounted': (ReaderPositionWriterTest t) async {
      final String path = t.writePackageFile(
        ReaderPositionWriterTest.driverInPackage,
        _driver,
      );
      await t.assertNoDiagnosticsInFile(path);
    },
    'mirrorFields_reported': (ReaderPositionWriterTest t) async {
      const String src = '''
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_engine/epub/reading_position_machine.dart';

ReaderPosition? lastSaved;

class PageState {
  ReadingAnchor? _lastLiveProgress;
  List<ReaderRestoreAnchor> _queue = <ReaderRestoreAnchor>[];
  ({int section, ReadingAnchor anchor})? _snapshot;
  PositionSampleToken? _token;
  late ReadingPositionState _state;
}
''';
      final String path = t.writePackageFile(_otherPage, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, 'lastSaved'),
        t.lintAt(src, '_lastLiveProgress'),
        t.lintAt(src, '_queue = <ReaderRestoreAnchor>[]'),
        t.lintAt(src, '_snapshot'),
        t.lintAt(src, '_token'),
        t.lintAt(src, '_state'),
      ]);
    },
    'finalValues_and_primitives_clean': (ReaderPositionWriterTest t) async {
      // int / double 存的镜像在类型上与别的数无从区分：规则的边界（见规则注释）。
      final String path = t.writePackageFile(_otherPage, '''
import 'package:fushi_engine/epub/reading_position_machine.dart';

class PageState {
  PageState(this.anchor);
  final ReadingAnchor anchor;
  static const ReaderRestoreAnchor start = ReaderRestoreAnchor();
  double _lastProgress = 0;
  void f() {
    _lastProgress = 1;
  }
}
''');
      await t.assertNoDiagnosticsInFile(path);
    },
  });

  test('账本：唯一写口与唯一所有者各一处，位置值字段没有额度', () {
    int allowed(String path, String kind) => ReaderPositionWriters.exemptions
        .where((Allowance a) => a.path == path && a.kind == kind)
        .fold<int>(0, (int s, Allowance a) => s + a.count);
    expect(allowed('fushi/$_navigation', ReaderPositionWriters.writeKind), 1);
    expect(allowed('fushi/$_shell', ReaderPositionWriters.ownerKind), 1);
    expect(
      ReaderPositionWriters.exemptions.where(
        (Allowance a) => a.kind == ReaderPositionWriters.mirrorKind,
      ),
      <Allowance>[],
    );
    expect(
      ReaderPositionWriters.ledger.uncounted[ReaderPositionWriters.ownerKind],
      <String>[ReaderPositionWriters.driverEntry],
    );
  });
}

const String _navigation =
    'lib/src/pages/implementations/reader_fushi/navigation.part.dart';
const String _shell = 'lib/src/pages/implementations/reader_fushi_page.dart';
const String _otherPage = 'lib/src/pages/implementations/other_page.dart';

const String _driver = '''
import 'package:fushi_engine/epub/reading_position_machine.dart';

class ReadingPositionDriver {
  final ReadingPositionMachine _machine = ReadingPositionMachine();
  int get generation => _machine.hashCode;
}
''';

class ReaderPositionWriterTest extends FushiRuleTest {
  static const String driverInPackage =
      'lib/src/reader/reading_position_driver.dart';

  @override
  void setUp() {
    rule = ReaderPositionSingleWriter();
    newPackage('fushi_core').addFile('lib/fushi_core.dart', r'''
class $ReaderPositionsTable {}

class ReaderPositionsCompanion {
  const ReaderPositionsCompanion.insert({required String bookUid});
}

class InsertStatement {
  Future<int> insert(Object row) async => 0;
}

mixin _FushiDbLibrary {
  $ReaderPositionsTable get readerPositions => $ReaderPositionsTable();
  InsertStatement into(Object table) => InsertStatement();
  Future<void> upsertReaderPosition(ReaderPositionsCompanion pos) async {}
  Future<bool> upsertReaderPositionIfUnchanged(
    ReaderPositionsCompanion pos,
  ) async => true;
  Future<int> deleteReaderPosition(String bookUid) async => 0;
}

class FushiDatabase with _FushiDbLibrary {}
''');
    newPackage('fushi_audio').addFile('lib/fushi_audio.dart', '''
import 'package:fushi_core/fushi_core.dart';

class ReaderPosition {}

class ReaderPositionRepository {
  ReaderPositionRepository(this.db);
  final FushiDatabase db;
  Future<ReaderPosition?> findByBookUid(String bookUid) async => null;
  Future<void> save({required String bookUid, required int sectionIndex}) =>
      db.upsertReaderPosition(ReaderPositionsCompanion.insert(bookUid: bookUid));
  Future<void> delete(String bookUid) async {
    await db.deleteReaderPosition(bookUid);
  }
}
''');
    newPackage('fushi_engine')
        .addFile('lib/epub/reading_position_machine.dart', '''
class ReadingAnchor {
  const ReadingAnchor();
}

class ReaderRestoreAnchor {
  const ReaderRestoreAnchor();
}

class ReadingPositionState {}

typedef PositionSampleToken = ({int generation, int section});

class ReadingPositionMachine {}
''');
    super.setUp();
  }
}
