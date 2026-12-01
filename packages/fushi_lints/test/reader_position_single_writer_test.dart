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
        t.lintAt(src, 'commit', occurrence: 1),
        t.lintAt(src, 'commit', occurrence: 2),
      ]);
    },
    // 复审变异（BUG-5655 第 3 轮）：批量写口 commitAll 曾因规则按名字 'commit' 认写口而
    // 不算 commitKind，任何文件都能不登记就向进度仓提交。现在按 `@progressWriter` 认：
    // 直接调用、tear-off、级联一样报；只读的 countLandings 不报。
    'commitAll_call_tearOff_cascade_reported':
        (ReaderPositionWriterTest t) async {
          const String src = '''
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';

Future<void> f(FushiDatabase db) async {
  final ReaderProgressStore store = ReaderProgressStore(db);
  await store.countLandings(const <ReaderProgressWrite>[]);
  await ReaderProgressStore(db).commitAll(const <ReaderProgressWrite>[]);
  final Future<int> Function(List<ReaderProgressWrite>) all = store.commitAll;
  store..commitAll(const <ReaderProgressWrite>[]);
  all.hashCode;
}
''';
          final String path = t.writePackageFile(_otherPage, src);
          await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
            t.lintAt(src, 'commitAll', occurrence: 0),
            t.lintAt(src, 'commitAll', occurrence: 1),
            t.lintAt(src, 'commitAll', occurrence: 2),
          ]);
        },
    'commitAll_overrideInSubclass_reported':
        (ReaderPositionWriterTest t) async {
          const String src = '''
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';

class BatchStore extends ReaderProgressStore {
  BatchStore(super.db);

  @override
  Future<int> commitAll(List<ReaderProgressWrite> writes) async => 0;
}

Future<void> f(FushiDatabase db) async {
  await BatchStore(db).commitAll(const <ReaderProgressWrite>[]);
}
''';
          final String path = t.writePackageFile(_otherPage, src);
          await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
            t.lintAt(src, 'commitAll', occurrence: 1),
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
    // 复审变异（BUG-5655 返修）：drift 的 manager API 绕开表对象 / companion 也能写这张表。
    'managers_delete_reported': (ReaderPositionWriterTest t) async {
      const String src = '''
import 'package:fushi_core/fushi_core.dart';

Future<void> f(FushiDatabase db) async {
  await db.managers.readerPositions.filter((byUid) => byUid).delete();
}
''';
      final String path = t.writePackageFile('lib/src/sync/x.dart', src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, 'readerPositions'),
        t.lintAt(src, 'byUid', occurrence: 1),
      ]);
    },
    'managers_update_reported': (ReaderPositionWriterTest t) async {
      const String src = '''
import 'package:fushi_core/fushi_core.dart';

Future<void> f(FushiDatabase db) async {
  await db.managers.readerPositions.update((o) => o);
}
''';
      final String path = t.writePackageFile('lib/src/sync/x.dart', src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, 'readerPositions'),
      ]);
    },
    'managers_create_reported': (ReaderPositionWriterTest t) async {
      const String src = '''
import 'package:fushi_core/fushi_core.dart';

Future<void> f(FushiDatabase db) async {
  await db.managers.readerPositions.create((o) => o);
}
''';
      final String path = t.writePackageFile('lib/src/sync/x.dart', src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, 'readerPositions'),
      ]);
    },
    // 复审（BUG-5655 返修）：备份合并曾用手写 SQL 对这张表做 LWW、绕开进度仓。改这张表
    // 的 SQL 每处各计一个；只读的 SELECT / JOIN、不流到执行原语的散文不算。
    'rawSql_writes_reported_reads_clean': (ReaderPositionWriterTest t) async {
      const String src = r'''
import 'package:drift/drift.dart';

const String _t = 'reader_positions';

Future<void> f(DatabaseConnectionUser db, String src) async {
  await db.customStatement('UPDATE reader_positions SET section_index = 1');
  await db.customStatement('INSERT INTO "main"."reader_positions" (a) '
      'SELECT a FROM $src.reader_positions AS s');
  await db.customStatement('DELETE FROM ' + _t);
  await db.customStatement('REPLACE INTO reader_positions (a) VALUES (1)');
  db.customSelect('SELECT * FROM reader_positions');
  db.customSelect('SELECT * FROM media JOIN reader_positions p ON p.a = 1');
  print('DELETE FROM reader_positions');
}
''';
      final String path = t.writePackageFile('lib/src/sync/x.dart', src);
      final int insertAt = src.indexOf("'INSERT INTO");
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, "'UPDATE reader_positions SET section_index = 1'"),
        t.lintAt(
          src,
          "'INSERT INTO",
          length: src.indexOf("AS s'") + "AS s'".length - insertAt,
        ),
        t.lintAt(src, "'DELETE FROM ' + _t"),
        t.lintAt(src, "'REPLACE INTO reader_positions (a) VALUES (1)'"),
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

  // 复审变异（BUG-5655 第 4 轮）：公开写口靠 `@progressWriter` 认，可注解是定义处自愿
  // 加的。进度仓里新加一个公开写口、不打注解、直接调私有内核（或直接写库 / 拿表对象
  // 写），它的调用方就不进 commitKind。现在进度仓文件里每个通往落库的引用都登记，
  // 新写口不管打没打注解都会让计数超额。
  defineRuleTests<ReaderProgressKernelTest>(
    ReaderProgressKernelTest.new,
    <String, RuleCase<ReaderProgressKernelTest>>{
      'kernel_exactAllowance_clean': (ReaderProgressKernelTest t) async {
        final String path = t.writePackageFile(
          ReaderProgressKernelTest.storeInPackage,
          _store(),
        );
        await t.assertNoDiagnosticsInFile(path);
      },
      'kernel_unmarkedWriterCallingKernel_reported':
          (ReaderProgressKernelTest t) async {
            final String src = _store(
              extra: '''

  Future<void> adoptAll(ReaderProgressWrite w) => _commitInTransaction(w);
''',
            );
            final String path = t.writePackageFile(
              ReaderProgressKernelTest.storeInPackage,
              src,
            );
            await t.assertDiagnosticsInFile(
              path,
              _kernelSites(
                t,
                src,
                extra: <ExpectedDiagnostic>[
                  t.lintAt(
                    src,
                    '_commitInTransaction(w)',
                    occurrence: 2,
                    length: 20,
                  ),
                ],
              ),
            );
          },
      'kernel_unmarkedWriterViaDriftTable_reported':
          (ReaderProgressKernelTest t) async {
            final String src = _store(
              extra: '''

  Future<int> adopt(ReaderPositionsCompanion row) =>
      _db.into(_db.readerPositions).insert(row);
''',
            );
            final String path = t.writePackageFile(
              ReaderProgressKernelTest.storeInPackage,
              src,
            );
            await t.assertDiagnosticsInFile(
              path,
              _kernelSites(
                t,
                src,
                extra: <ExpectedDiagnostic>[t.lintAt(src, 'readerPositions')],
              ),
            );
          },
      'kernel_removedPath_isStale': (ReaderProgressKernelTest t) async {
        final String path = t.writePackageFile(
          ReaderProgressKernelTest.storeInPackage,
          _store().replaceFirst('_commit(w);', 'Future<void>.value();'),
        );
        await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
          t.staleAllowance(),
        ]);
      },
    },
  );

  test('账本：数据库写入与表在进度仓之外没有额度，页面层各一处', () {
    int allowed(String path, String kind) => ReaderPositionWriters.exemptions
        .where((Allowance a) => a.path == path && a.kind == kind)
        .fold<int>(0, (int s, Allowance a) => s + a.count);
    expect(allowed('fushi/$_navigation', ReaderPositionWriters.commitKind), 1);
    expect(
      allowed(
        'fushi/lib/src/sync/backup_merge_engine.dart',
        ReaderPositionWriters.commitKind,
      ),
      1,
      reason: '备份合并经进度仓 commitAll 整批提交，登记在账',
    );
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
    // 手写 SQL 改这张表只有备份导出清空副本一处；备份合并经进度仓提交（commitKind）。
    expect(
      <String>[
        for (final Allowance a in ReaderPositionWriters.exemptions)
          if (a.kind == ReaderPositionWriters.sqlKind) '${a.path}:${a.count}',
      ],
      <String>['fushi/lib/src/sync/backup_service.dart:1'],
    );
    expect(
      ReaderPositionWriters.ledger.uncounted[ReaderPositionWriters.ownerKind],
      <String>[ReaderPositionWriters.driverEntry],
    );
    // 进度仓里的数据库写入不再整文件不计数，而是按通往落库的引用逐个登记
    // （kernelKind）；只有 companion（tableKind）在进度仓里不计。
    expect(
      ReaderPositionWriters.ledger.uncounted[ReaderPositionWriters.writeKind],
      null,
    );
    expect(
      ReaderPositionWriters.ledger.uncounted[ReaderPositionWriters.tableKind],
      <String>[ReaderPositionWriters.storeEntry],
    );
    expect(
      <String>[
        for (final Allowance a in ReaderPositionWriters.exemptions)
          if (a.kind == ReaderPositionWriters.kernelKind)
            '${a.path}:${a.count}',
      ],
      <String>['${ReaderPositionWriters.storeEntry}:5'],
    );
    expect(
      ReaderPositionWriters.ledger.appliesTo('fushi/lib/src/sync/x.dart'),
      isTrue,
    );
  });
}

/// 进度仓文件本身（测试包放在 `packages/fushi_audio`，仓库相对路径与账本的
/// storeEntry 相同）。结构照抄真实进度仓：两个公开写口与会话写口经私有内核落库。
String _store({String extra = ''}) =>
    '''
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';

class Store {
  Store(this._db);
  final FushiDatabase _db;

  @progressWriter
  Future<void> commit(ReaderProgressWrite w) => _commit(w);

  @progressWriter
  Future<void> commitAll(List<ReaderProgressWrite> ws) async {
    for (final ReaderProgressWrite w in ws) {
      await _commitInTransaction(w);
    }
  }

  @progressWriter
  Future<void> _commit(ReaderProgressWrite w) => _commitInTransaction(w);

  @progressWriter
  Future<void> _commitInTransaction(ReaderProgressWrite w) =>
      _db.upsertReaderPosition(
        const ReaderPositionsCompanion.insert(bookUid: 'b'),
      );
$extra}

class Session {
  Session(this._store);
  final Store _store;

  @progressWriter
  Future<void> commit(ReaderProgressWrite w) => _store._commit(w);
}
''';

/// [src] 里进度仓现有的 5 个通往落库的引用（按源码顺序，[extra] 插在第 4 个之后）。
List<ExpectedDiagnostic> _kernelSites(
  ReaderProgressKernelTest t,
  String src, {
  List<ExpectedDiagnostic> extra = const <ExpectedDiagnostic>[],
}) => <ExpectedDiagnostic>[
  t.lintAt(src, '_commit(w)', length: '_commit'.length),
  t.lintAt(src, '_commitInTransaction(w)', length: 20),
  t.lintAt(src, '_commitInTransaction(w)', occurrence: 1, length: 20),
  t.lintAt(src, 'upsertReaderPosition'),
  ...extra,
  t.lintAt(src, '_commit(w)', occurrence: 1, length: '_commit'.length),
];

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

/// 进度仓文件里的规则用例（[ReaderPositionWriters.kernelKind]）。
class ReaderProgressKernelTest extends ReaderPositionWriterTest {
  @override
  String get packageDir => 'packages/fushi_audio';

  static const String storeInPackage =
      'lib/src/audiobook/reader_progress_store.dart';
}

class ReaderPositionWriterTest extends FushiRuleTest {
  static const String driverInPackage =
      'lib/src/reader/reading_position_driver.dart';

  @override
  void setUp() {
    rule = ReaderPositionSingleWriter();
    newPackage('drift').addFile('lib/drift.dart', '''
class DatabaseConnectionUser {
  Future<void> customStatement(String sql, [List<Object?>? args]) async {}
  Object customSelect(String sql, {List<Object?> variables = const []}) => 1;
}
''');
    newPackage('fushi_core').addFile('lib/fushi_core.dart', r'''
class $ReaderPositionsTable {}

class $$ReaderPositionsTableFilterComposer {}

class $$ReaderPositionsTableTableManager {
  $$ReaderPositionsTableTableManager filter(
    Object Function($$ReaderPositionsTableFilterComposer f) where,
  ) => this;
  Future<int> delete() async => 0;
  Future<int> update(Object Function(Object o) set) async => 0;
  Future<int> create(Object Function(Object o) row) async => 0;
}

class $FushiDatabaseManager {
  $$ReaderPositionsTableTableManager get readerPositions =>
      $$ReaderPositionsTableTableManager();
}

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
  $FushiDatabaseManager get managers => $FushiDatabaseManager();
}

class FushiDatabase with _FushiDbLibrary {}
''');
    newPackage('fushi_audio').addFile('lib/fushi_audio.dart', '''
import 'package:fushi_core/fushi_core.dart';

class ReaderPosition {}

class ReaderProgressWrite {
  const ReaderProgressWrite();
}

final class ProgressWriter {
  const ProgressWriter._();
}

const ProgressWriter progressWriter = ProgressWriter._();

class ReaderProgressSession {
  @progressWriter
  Future<void> commit({required int sectionIndex}) async {}
}

class ReaderProgressStore {
  ReaderProgressStore(this.db);
  final FushiDatabase db;
  Future<ReaderPosition?> findByBookUid(String bookUid) async => null;
  ReaderProgressSession openSession(String bookUid) => ReaderProgressSession();
  @progressWriter
  Future<void> commit(ReaderProgressWrite write) => db.upsertReaderPosition(
    const ReaderPositionsCompanion.insert(bookUid: 'b'),
  );
  @progressWriter
  Future<int> commitAll(List<ReaderProgressWrite> writes) async => 0;
  Future<int> countLandings(List<ReaderProgressWrite> writes) async => 0;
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
