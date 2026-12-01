import 'package:fushi_lints/src/ledger/reader_position_single_writer.dart';
import 'package:fushi_lints/src/ratchet.dart' show Allowance;
import 'package:fushi_lints/src/rules/reader_position_single_writer.dart';
import 'package:test/test.dart' show expect, isTrue, test;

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
  Page(this.session);
  final AppModel appModel = AppModel();
  final ReaderProgressSession session;

  Future<void> _persistPosition() => session.commit(sectionIndex: 1);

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
          // 会话提交恰好用满额度；数据库写入与 companion 没有额度。
          await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
            t.lintAt(src, 'upsertReaderPosition'),
            t.lintAt(src, 'ReaderPositionsCompanion.insert'),
          ]);
        },
    'soleWriter_exactAllowance_clean': (ReaderPositionWriterTest t) async {
      final String path = t.writePackageFile(_navigation, '''
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';

Future<void> persist(FushiDatabase db) async {
  final ReaderProgressStore store = ReaderProgressStore(db);
  await store.findByBookUid('b');
  await store.openSession('b').commit(sectionIndex: 1);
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
    'newCommitter_reported': (ReaderPositionWriterTest t) async {
      const String src = '''
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';

Future<void> persist(FushiDatabase db) =>
    ReaderProgressStore(db).commit(const ReaderProgressWrite());
''';
      final String path = t.writePackageFile(_otherPage, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, 'commit'),
      ]);
    },
    'tearOff_cascade_prefix_reported': (ReaderPositionWriterTest t) async {
      const String src = '''
import 'package:fushi_audio/fushi_audio.dart' as audio;
import 'package:fushi_core/fushi_core.dart' as core;

void f(core.FushiDatabase db) {
  final audio.ReaderProgressStore store = audio.ReaderProgressStore(db);
  final Future<void> Function(core.ReaderPositionsCompanion) put =
      db.upsertReaderPosition;
  store..commit(const audio.ReaderProgressWrite());
  put.hashCode;
}
''';
      final String path = t.writePackageFile(_otherPage, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, 'upsertReaderPosition'),
        t.lintAt(src, 'commit'),
      ]);
    },
    'subclassOverride_reported': (ReaderPositionWriterTest t) async {
      const String src = '''
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';

class MyStore extends ReaderProgressStore {
  MyStore(super.db);

  @override
  Future<void> commit(ReaderProgressWrite write) => super.commit(write);
}

Future<void> f(FushiDatabase db) async {
  await MyStore(db).commit(const ReaderProgressWrite());
  await MyStore(db).findByBookUid('b');
}
''';
      final String path = t.writePackageFile(_otherPage, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, 'commit', occurrence: 2),
        t.lintAt(src, 'commit', occurrence: 3),
      ]);
    },
    'driftTable_reported': (ReaderPositionWriterTest t) async {
      const String src = '''
import 'package:fushi_core/fushi_core.dart';

Future<void> f(FushiDatabase db, ReaderPositionsCompanion row) async {
  await db.into(db.readerPositions).insert(row);
}
''';
      final String path = t.writePackageFile(_otherPage, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, 'readerPositions'),
        t.lintAt(src, 'row', occurrence: 1),
      ]);
    },
    'sameNameElsewhere_reads_docs_clean': (ReaderPositionWriterTest t) async {
      final String path = t.writePackageFile(_otherPage, '''
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';

class Journal {
  Future<void> commit(Object write) async {}
  Future<void> upsertReaderPosition(Object row) async {}
}

/// Unlike [ReaderProgressStore.commit], this writes nothing.
Future<void> f(FushiDatabase db, Journal journal) async {
  await journal.commit(0);
  await journal.upsertReaderPosition(0);
  await ReaderProgressStore(db).findByBookUid('b');
}
''');
      await t.assertNoDiagnosticsInFile(path);
    },
    // BUG-5655：作用域扩到全 app——同步 / 互联 / Kavita 等页面之外的写者同样不许绕开进度仓。
    'appWide_syncDatabaseWrite_reported': (ReaderPositionWriterTest t) async {
      const String src = '''
import 'package:fushi_core/fushi_core.dart';

Future<void> f(FushiDatabase db) =>
    db.upsertReaderPosition(ReaderPositionsCompanion.insert(bookUid: 'b'));
''';
      final String path = t.writePackageFile('lib/src/sync/progress.dart', src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, 'upsertReaderPosition'),
        t.lintAt(src, 'ReaderPositionsCompanion.insert'),
      ]);
    },
    'pageLayerKinds_outsidePages_clean': (ReaderPositionWriterTest t) async {
      // 位置所有者 / 镜像字段是页面层的不变式，页面之外不判。
      final String path = t.writePackageFile('lib/src/sync/progress.dart', '''
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_engine/epub/reading_position_machine.dart';

class Cache {
  ReaderPosition? last;
  final ReadingPositionMachine machine = ReadingPositionMachine();
}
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

  test('账本：数据库写入与表在进度仓之外没有额度，页面层各一处', () {
    int allowed(String path, String kind) => ReaderPositionWriters.exemptions
        .where((Allowance a) => a.path == path && a.kind == kind)
        .fold<int>(0, (int s, Allowance a) => s + a.count);
    expect(allowed('fushi/$_navigation', ReaderPositionWriters.commitKind), 1);
    expect(allowed('fushi/$_shell', ReaderPositionWriters.ownerKind), 1);
    for (final String kind in <String>[
      ReaderPositionWriters.writeKind,
      ReaderPositionWriters.tableKind,
      ReaderPositionWriters.mirrorKind,
    ]) {
      expect(
        ReaderPositionWriters.exemptions.where((Allowance a) => a.kind == kind),
        <Allowance>[],
        reason: kind,
      );
    }
    expect(
      ReaderPositionWriters.ledger.uncounted[ReaderPositionWriters.ownerKind],
      <String>[ReaderPositionWriters.driverEntry],
    );
    for (final String kind in <String>[
      ReaderPositionWriters.writeKind,
      ReaderPositionWriters.tableKind,
    ]) {
      expect(ReaderPositionWriters.ledger.uncounted[kind], <String>[
        ReaderPositionWriters.storeEntry,
      ]);
    }
    expect(
      ReaderPositionWriters.ledger.appliesTo('fushi/lib/src/sync/x.dart'),
      isTrue,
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
}

class FushiDatabase with _FushiDbLibrary {}
''');
    newPackage('fushi_audio').addFile('lib/fushi_audio.dart', '''
import 'package:fushi_core/fushi_core.dart';

class ReaderPosition {}

class ReaderProgressWrite {
  const ReaderProgressWrite();
}

class ReaderProgressSession {
  Future<void> commit({required int sectionIndex}) async {}
}

class ReaderProgressStore {
  ReaderProgressStore(this.db);
  final FushiDatabase db;
  Future<ReaderPosition?> findByBookUid(String bookUid) async => null;
  ReaderProgressSession openSession(String bookUid) => ReaderProgressSession();
  Future<void> commit(ReaderProgressWrite write) => db.upsertReaderPosition(
    const ReaderPositionsCompanion.insert(bookUid: 'b'),
  );
}
''');
    newPackage('fushi_engine').addFile(
      'lib/epub/reading_position_machine.dart',
      '''
class ReadingAnchor {
  const ReadingAnchor();
}

class ReaderRestoreAnchor {
  const ReaderRestoreAnchor();
}

class ReadingPositionState {}

typedef PositionSampleToken = ({int generation, int section});

class ReadingPositionMachine {}
''',
    );
    super.setUp();
  }
}
