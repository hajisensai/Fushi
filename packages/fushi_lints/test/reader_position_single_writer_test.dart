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
    // 写口不只是类上的方法：打了注解的 getter（交出 tear-off）与顶层函数同样认。
    'markedGetterAndTopLevel_reported': (ReaderPositionWriterTest t) async {
      const String src = '''
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';

Future<void> f(FushiDatabase db) async {
  await adoptProgress(const ReaderProgressWrite());
  await ReaderProgressStore(db).adopter(const ReaderProgressWrite());
}
''';
      final String path = t.writePackageFile(_otherPage, src);
      await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
        t.lintAt(src, 'adoptProgress'),
        t.lintAt(src, 'adopter'),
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

  // 复审变异（BUG-5655 第 4、5 轮）：公开写口靠 `@progressWriter` 认，注解要是定义处
  // 自愿加的，进度仓里新加一个不打注解的写口（直接调内核、直接写库、委托给已有写口、
  // 拿内核的 tear-off），它的调用方就不进 commitKind。第 4 轮按「进度仓里通往落库的
  // 引用总数」守，第 5 轮复审证伪：新写口接手一处已有引用（批量写口改成委托给单条写口、
  // 内核 tear-off 存进字段）总数不变。现在按结构守：碰到落库路径的成员自己必须是打了
  // 注解的方法，否则当场报 progressUnmarkedWriter（额度恒为 0）。
  defineRuleTests<ReaderProgressStoreFileTest>(
    ReaderProgressStoreFileTest.new,
    <String, RuleCase<ReaderProgressStoreFileTest>>{
      'store_allWritersMarked_clean': (ReaderProgressStoreFileTest t) async {
        final String path = t.writePackageFile(
          ReaderProgressStoreFileTest.storeInPackage,
          _store(),
        );
        await t.assertNoDiagnosticsInFile(path);
      },
      'store_unmarkedWriterCallingKernel_reported':
          (ReaderProgressStoreFileTest t) async {
            final String src = _store(
              extra: '''

  Future<void> adoptAll(ReaderProgressWrite w) => _commitInTransaction(w);
''',
            );
            final String path = t.writePackageFile(
              ReaderProgressStoreFileTest.storeInPackage,
              src,
            );
            await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
              t.lintAt(
                src,
                '_commitInTransaction(w)',
                occurrence: 2,
                length: '_commitInTransaction'.length,
              ),
            ]);
          },
      'store_unmarkedWriterViaDriftTable_reported':
          (ReaderProgressStoreFileTest t) async {
            final String src = _store(
              extra: '''

  Future<int> adopt(ReaderPositionsCompanion row) =>
      _db.into(_db.readerPositions).insert(row);
''',
            );
            final String path = t.writePackageFile(
              ReaderProgressStoreFileTest.storeInPackage,
              src,
            );
            await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
              t.lintAt(src, 'readerPositions'),
            ]);
          },
      // 第 5 轮变异 (a)：批量写口改成委托给新加的、没打注解的单条写口，进度仓里对内核
      // 的引用总数不变。
      'store_delegateToUnmarkedWriter_reported':
          (ReaderProgressStoreFileTest t) async {
            final String src =
                _store(
                  extra: '''

  Future<void> adoptOne(ReaderProgressWrite w) => _commitInTransaction(w);
''',
                ).replaceFirst(
                  'await _commitInTransaction(w);',
                  'await adoptOne(w);',
                );
            final String path = t.writePackageFile(
              ReaderProgressStoreFileTest.storeInPackage,
              src,
            );
            await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
              t.lintAt(
                src,
                '_commitInTransaction(w)',
                occurrence: 1,
                length: '_commitInTransaction'.length,
              ),
            ]);
          },
      // 第 5 轮变异 (b)：内核的 tear-off 存进字段，批量写口和新写口都调字段。
      'store_fieldHoldsKernelTearOff_reported':
          (ReaderProgressStoreFileTest t) async {
            final String src = _store(
              extra: '''

  late final Future<void> Function(ReaderProgressWrite) _k =
      _commitInTransaction;

  Future<void> adopt(ReaderProgressWrite w) => _k(w);
''',
            ).replaceFirst('await _commitInTransaction(w);', 'await _k(w);');
            final String path = t.writePackageFile(
              ReaderProgressStoreFileTest.storeInPackage,
              src,
            );
            await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
              t.lintAt(
                src,
                '_commitInTransaction;',
                length: '_commitInTransaction'.length,
              ),
              // 第 8 轮：批量写口在 await 之后（套着 await 的循环里）读进度仓字段。
              t.lintAt(src, '_k(w);', length: '_k'.length),
            ]);
          },
      // 委托给已有的公开写口也是碰到落库路径；getter 交出 tear-off 同样要打注解，打了
      // 注解也不许把 tear-off return 出去（函数值离开写口这一次执行）。
      'store_unmarkedDelegateAndGetter_reported':
          (ReaderProgressStoreFileTest t) async {
            final String src = _store(
              extra: '''

  Future<void> commitLater(ReaderProgressWrite w) => commit(w);

  Future<void> Function(ReaderProgressWrite) get adopter => commit;

  @progressWriter
  Future<void> Function(ReaderProgressWrite) get markedAdopter => commit;
''',
            );
            final String path = t.writePackageFile(
              ReaderProgressStoreFileTest.storeInPackage,
              src,
            );
            await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
              t.lint(src.indexOf('=> commit(w);') + 3, 'commit'.length),
              t.lint(src.indexOf('=> commit;') + 3, 'commit'.length),
              t.lint(
                src.indexOf('=> commit;', src.indexOf('markedAdopter')) + 3,
                'commit'.length,
              ),
            ]);
          },
      // 写口里的闭包、局部函数算在写口里，当场调用、交给 drift 事务当 action（结果
      // await / return）不报；构造函数持有落库路径照报。
      'store_closureInWriter_clean_constructorReported':
          (ReaderProgressStoreFileTest t) async {
            final String src =
                _store(
                  extra: '''

  @progressWriter
  Future<void> commitEach(List<ReaderProgressWrite> ws) async {
    Future<void> one(ReaderProgressWrite w) => _commit(w);
    Future<void> all() async {
      for (final ReaderProgressWrite w in ws) {
        await one(w);
      }
    }

    await one(const ReaderProgressWrite());
    await (() => _commit(const ReaderProgressWrite()))();
    await _db.transaction<void>(all);
    await _db.transaction<void>(() async {
      for (final ReaderProgressWrite w in ws) {
        await _commitInTransaction(w);
      }
    });
    return _db.transaction<void>(() => one(const ReaderProgressWrite()));
  }
''',
                ).replaceFirst(
                  'Store(this._db);',
                  'Store(this._db) {\n    _commit.hashCode;\n  }',
                );
            final String path = t.writePackageFile(
              ReaderProgressStoreFileTest.storeInPackage,
              src,
            );
            await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
              t.lintAt(src, '_commit.hashCode', length: '_commit'.length),
            ]);
          },
      // 第 6 轮复审变异：写口里把落库路径的函数值交出这一次执行（存进字段、存进成员持有
      // 的集合），不打注解的公开方法再去调它，就成了没登记的写口。判据是「函数值不离开
      // 写口」，不是「引用写在哪个成员里」。
      'store_writerStashesKernelTearOffInField_reported':
          (ReaderProgressStoreFileTest t) async {
            final String src = _store(
              extra: '''

  Future<void> Function(ReaderProgressWrite)? _escape;

  @progressWriter
  Future<void> commitStash(ReaderProgressWrite w) async {
    _escape ??= _commitInTransaction;
    await _commit(w);
  }

  Future<void> sneak(ReaderProgressWrite w) => _escape!(w);
''',
            );
            final String path = t.writePackageFile(
              ReaderProgressStoreFileTest.storeInPackage,
              src,
            );
            await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
              t.lintAt(
                src,
                '_commitInTransaction;',
                length: '_commitInTransaction'.length,
              ),
            ]);
          },
      'store_writerQueuesKernelClosure_reported':
          (ReaderProgressStoreFileTest t) async {
            final String src = _store(
              extra: '''

  final List<Future<void> Function()> _queue = <Future<void> Function()>[];

  @progressWriter
  Future<void> commitQueued(ReaderProgressWrite w) async {
    _queue.add(() => _commitInTransaction(w));
  }

  Future<void> drain() async {
    for (final Future<void> Function() f in _queue) {
      await f();
    }
  }
''',
            );
            final String path = t.writePackageFile(
              ReaderProgressStoreFileTest.storeInPackage,
              src,
            );
            await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
              t.lintAt(
                src,
                '_commitInTransaction(w));',
                occurrence: 1,
                length: '_commitInTransaction'.length,
              ),
            ]);
          },
      // 同一机制的其他出口：碰到落库路径的局部函数当值存起来、写口（非 getter）把闭包
      // return 出去、交给本库的函数（它能把函数存起来）、交给 drift 却不等结果。
      'store_landingFunctionValueEscapes_reported':
          (ReaderProgressStoreFileTest t) async {
            final String src = _store(
              extra: '''

  final List<Future<void> Function()> _queue = <Future<void> Function()>[];

  @progressWriter
  Future<void> commitLocal(ReaderProgressWrite w) async {
    Future<void> one() => _commit(w);
    _queue.add(one);
  }

  @progressWriter
  Future<void> Function() commitThunk(ReaderProgressWrite t) =>
      () => _commit(t);

  @progressWriter
  Future<void> commitVia(ReaderProgressWrite v) => _run(() => _commit(v));

  Future<void> _run(Future<void> Function() f) => f();

  @progressWriter
  Future<void> commitDetached(ReaderProgressWrite d) async {
    _db.transaction<void>(() => _commit(d));
  }
''',
            );
            final String path = t.writePackageFile(
              ReaderProgressStoreFileTest.storeInPackage,
              src,
            );
            await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
              t.lintAt(src, 'one);', length: 'one'.length),
              t.lintAt(src, '_commit(t)', length: '_commit'.length),
              t.lintAt(src, '_commit(v)', length: '_commit'.length),
              t.lintAt(src, '_commit(d)', length: '_commit'.length),
            ]);
          },
      // 第 7 轮复审变异：SDK 调用的结果能把落库路径的函数值原样带回（`Future.value`
      // 的值、`map` 的惰性 Iterable），「结果被 await 了」不等于「函数已经丢掉」。判据
      // 改成按产生处：落库路径的值只许当场调用或当 drift 事务的 action，交给其余任何
      // 调用（SDK 的 Future / Stream / Iterable 函数、本类里同名的 transaction）、放进
      // record、从事务 action 里 return 出来，都在产生处报。
      'store_landingValueCarriedOutThroughCallResult_reported':
          (ReaderProgressStoreFileTest t) async {
            final String src = _store(
              extra: '''

  Future<void> Function(ReaderProgressWrite)? _escape;
  Iterable<Future<void>>? _lazy;
  Object? _rec;
  Object? _held;

  Future<T> transaction<T>(Future<T> Function() action) => action();

  @progressWriter
  Future<void> commitCarry(ReaderProgressWrite w) async {
    _escape = await Future.value(_commitInTransaction);
    _lazy = await Future.value(
      <ReaderProgressWrite>[w].map((ReaderProgressWrite x) => _commit(x)),
    );
    await Future.wait(<ReaderProgressWrite>[w].map((ReaderProgressWrite y) => _commit(y)));
    await Future<void>(() => _commit(w));
    await Future<void>.microtask(() => _commitInTransaction(w));
    Stream<Future<void> Function()>.value(() => _commit(w));
    _rec = (_commitInTransaction, 1);
    _held = await _db.transaction<Object>(() async => _commitInTransaction);
    await transaction<void>(() => _commit(w));
  }

  Future<void> sneak(ReaderProgressWrite w) => _escape!(w);

  Future<void> drain() async {
    await Future.wait(_lazy!);
  }
''',
            );
            final String path = t.writePackageFile(
              ReaderProgressStoreFileTest.storeInPackage,
              src,
            );
            const int kernel = '_commitInTransaction'.length;
            // 第 9 轮判据另报：值被用到的 `await Future.value(…)`（await 来的是写口外的
            // 输入），以及 w 被放进字段 `_lazy`（交出去）之后每一处再读 w。
            const String escapeAwait =
                'await Future.value(_commitInTransaction)';
            final int lazyAwait = src.indexOf('await Future.value(\n');
            await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
              t.lintAt(src, escapeAwait, length: escapeAwait.length),
              t.lintAt(src, '_commitInTransaction);', length: kernel),
              t.lint(lazyAwait, src.indexOf(';', lazyAwait) - lazyAwait),
              t.lintAt(src, '_commit(x)', length: '_commit'.length),
              t.lintAt(src, '_commit(y)', length: '_commit'.length),
              t.lint(src.indexOf('[w].map((ReaderProgressWrite y)') + 1, 1),
              t.lintAt(
                src,
                '_commit(w));\n    await Future<void>.microtask',
                length: '_commit'.length,
              ),
              t.lint(
                src.indexOf('_commit(w));\n    await Future<void>.microtask') +
                    8,
                1,
              ),
              t.lintAt(
                src,
                '_commitInTransaction(w));\n    Stream',
                length: kernel,
              ),
              t.lint(
                src.indexOf('_commitInTransaction(w));\n    Stream') + 21,
                1,
              ),
              t.lintAt(src, '_commit(w));\n    _rec', length: '_commit'.length),
              t.lint(src.indexOf('_commit(w));\n    _rec') + 8, 1),
              t.lintAt(src, '_commitInTransaction, 1)', length: kernel),
              t.lintAt(
                src,
                '_commitInTransaction);\n    await transaction',
                length: kernel,
              ),
              t.lintAt(src, '_commit(w));\n  }', length: '_commit'.length),
              t.lint(src.indexOf('_commit(w));\n  }') + 8, 1),
            ]);
          },
      // 进度仓只经 upsertReaderPosition 落库：表对象 / manager API 即便在写口里也报
      // （向上转型成 Object 存出去，写口外按类型就认不出了）。
      'store_tableObjectInWriter_reported':
          (ReaderProgressStoreFileTest t) async {
            final String src = _store(
              extra: '''

  Object? _table;

  @progressWriter
  Future<int> commitRaw(ReaderPositionsCompanion row) async {
    _table = _db.readerPositions;
    return 0;
  }
''',
            );
            final String path = t.writePackageFile(
              ReaderProgressStoreFileTest.storeInPackage,
              src,
            );
            await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
              t.lintAt(
                src,
                'readerPositions;',
                length: 'readerPositions'.length,
              ),
            ]);
          },
      // 第 8 轮复审变异 mutB：写口这一次执行一直不结束，写口外的可变状态喂给它。打了
      // 注解的 pump 只有启动它的那一处进账，不打注解的 schedule 每被调一次都等于向进度仓
      // 提交。值没离开写口，是「这一次执行」被写口外的人续上了：判据改成写口让出控制
      // 之后不许再从进度仓状态里取东西。
      'store_writerLoopFedByUnmarkedSetter_reported':
          (ReaderProgressStoreFileTest t) async {
            final String src = _store(
              extra: '''

  bool _closed = false;
  ReaderProgressWrite? _pending;

  @progressWriter
  Future<void> pump() async {
    while (!_closed) {
      await Future<void>.delayed(Duration.zero);
      final ReaderProgressWrite? w = _pending;
      _pending = null;
      if (w != null) await _commit(w);
    }
  }

  void schedule(ReaderProgressWrite w) => _pending = w;
''',
            );
            final String path = t.writePackageFile(
              ReaderProgressStoreFileTest.storeInPackage,
              src,
            );
            await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
              t.lintAt(src, '_closed) {', length: '_closed'.length),
              t.lint(src.indexOf('= _pending;') + 2, '_pending'.length),
              t.lintAt(src, 'w != null', length: 1),
              t.lint(src.indexOf('_commit(w);\n    }') + 8, 1),
            ]);
          },
      // 同一类的其他喂法：final 容器（final 也算状态）、让出控制前拿到的容器、换个名字
      // 读字段的本类方法、Completer 交接、闭包往回写局部量、await for 一条成员持有的流。
      'store_writerPullsStoreStateAfterSuspending_reported':
          (ReaderProgressStoreFileTest t) async {
            final String src = _store(
              extra: '''

  final List<ReaderProgressWrite> _queue = <ReaderProgressWrite>[];
  Completer<ReaderProgressWrite> _next = Completer<ReaderProgressWrite>();
  late final Stream<ReaderProgressWrite> _requests;

  ReaderProgressWrite _dequeue() => _queue.removeLast();

  @progressWriter
  Future<void> drainQueue() async {
    await Future<void>.value();
    await _commit(_queue.removeLast());
  }

  @progressWriter
  Future<void> drainCaptured() async {
    final List<ReaderProgressWrite> q = _queue;
    await Future<void>.value();
    await _commit(q.removeLast());
  }

  @progressWriter
  Future<void> drainHelper() async {
    await Future<void>.value();
    await _commit(_dequeue());
  }

  @progressWriter
  Future<void> awaitHandoff() async {
    final ReaderProgressWrite h = await _next.future;
    await _commit(h);
  }

  @progressWriter
  Future<void> listenFeed() async {
    ReaderProgressWrite? p;
    _requests.listen((ReaderProgressWrite x) => p = x);
    await Future<void>.value();
    if (p != null) await _commit(p!);
  }

  @progressWriter
  Future<void> awaitForFeed() async {
    await for (final ReaderProgressWrite r in _requests) {
      await _commit(r);
    }
  }

  void feed(ReaderProgressWrite w) {
    _queue.add(w);
    _next.complete(w);
    _next = Completer<ReaderProgressWrite>();
  }
''',
            ).replaceFirst('import ', "import 'dart:async';\n\nimport ");
            final String path = t.writePackageFile(
              ReaderProgressStoreFileTest.storeInPackage,
              src,
            );
            await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
              t.lintAt(src, '_queue.removeLast());', length: '_queue'.length),
              t.lintAt(src, 'q.removeLast());', length: 1),
              t.lintAt(src, '_dequeue());', length: '_dequeue'.length),
              t.lintAt(src, 'h);', length: 1),
              t.lintAt(src, 'p != null', length: 1),
              t.lintAt(src, 'p!);', length: 1),
              t.lintAt(src, '_requests) {', length: '_requests'.length),
              t.lintAt(src, 'r);', length: 1),
            ]);
          },
      // 第 9 轮复审 1：进度仓状态按「是不是进度仓实例的成员」认，不按字段声明在哪个类
      // 认。把 mutB 的两个字段挪进父类 / mixin（常见重构），同样报。
      'store_writerLoopFedThroughInheritedState_reported':
          (ReaderProgressStoreFileTest t) async {
            final String src =
                '''
${_store(extra: '''

  @progressWriter
  Future<void> pump() async {
    while (!_closed) {
      await Future<void>.delayed(Duration.zero);
      final ReaderProgressWrite? w = _pending;
      _pending = null;
      if (w != null) await _commit(w);
    }
  }

  void schedule(ReaderProgressWrite w) => _pending = w;
''').replaceFirst('class Store {', 'class Store extends _Base with _Feed {')}
class _Base {
  bool _closed = false;
}

mixin _Feed {
  ReaderProgressWrite? _pending;
}
''';
            final String path = t.writePackageFile(
              ReaderProgressStoreFileTest.storeInPackage,
              src,
            );
            await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
              t.lintAt(src, '_closed) {', length: '_closed'.length),
              t.lint(src.indexOf('= _pending;') + 2, '_pending'.length),
              t.lintAt(src, 'w != null', length: 1),
              t.lint(src.indexOf('_commit(w);\n    }') + 8, 1),
            ]);
          },
      // 第 9 轮复审 2：写口自己交出去的东西被写口外的人续上。(A) 局部 Completer 交给
      // 字段、await 它的 future；(B) 局部容器的 tear-off 交给流；(D) 局部容器经「落地
      // 广播」例外交出去；形参被写口自己交出去；经本文件 helper（结果被用到）交出去；
      // 装着它的量被交出去；await 参数传进来的 Future；await for 参数流。
      'store_writerPicksUpWhatItHandedOut_reported':
          (ReaderProgressStoreFileTest t) async {
            final String src = _store(
              extra: '''

  Completer<ReaderProgressWrite>? _waiter;
  late final Stream<ReaderProgressWrite> _requests;
  final List<List<ReaderProgressWrite>> _boxes = <List<ReaderProgressWrite>>[];

  @progressWriter
  Future<void> awaitLocalHandoff() async {
    final Completer<ReaderProgressWrite> c = Completer<ReaderProgressWrite>();
    _waiter = c;
    final ReaderProgressWrite h = await c.future;
    await _commit(h);
  }

  @progressWriter
  Future<void> drainTornOff() async {
    final List<ReaderProgressWrite> box = <ReaderProgressWrite>[];
    _requests.listen(box.add);
    while (true) {
      await Future<void>.delayed(Duration.zero);
      if (box.isNotEmpty) await _commit(box.removeLast());
    }
  }

  @progressWriter
  Future<void> drainPublished() async {
    final List<ReaderProgressWrite> q = <ReaderProgressWrite>[];
    _boxes.add(q);
    await Future<void>.value();
    for (final ReaderProgressWrite x in q) {
      await _commit(x);
    }
  }

  @progressWriter
  Future<void> drainParam(List<ReaderProgressWrite> q) async {
    _boxes.add(q);
    await Future<void>.value();
    await _commit(q.last);
  }

  bool _register(List<ReaderProgressWrite> q) {
    _boxes.add(q);
    return true;
  }

  @progressWriter
  Future<void> drainRegistered() async {
    final List<ReaderProgressWrite> q = <ReaderProgressWrite>[];
    if (_register(q)) {
      await Future<void>.value();
      await _commit(q.first);
    }
  }

  @progressWriter
  Future<void> drainWrapped() async {
    final List<ReaderProgressWrite> q = <ReaderProgressWrite>[];
    final List<List<ReaderProgressWrite>> wrap = <List<ReaderProgressWrite>>[q];
    _boxes.addAll(wrap);
    await Future<void>.value();
    await _commit(q[0]);
  }

  @progressWriter
  Future<void> awaitParamFuture(Future<ReaderProgressWrite> next) async {
    await _commit(await next);
  }

  @progressWriter
  Future<void> awaitForParam(Stream<ReaderProgressWrite> s) async {
    await for (final ReaderProgressWrite r in s) {
      await _commit(r);
    }
  }

  void feed(ReaderProgressWrite w) {
    _waiter?.complete(w);
    _boxes.last.add(w);
  }
''',
            ).replaceFirst('import ', "import 'dart:async';\n\nimport ");
            final String path = t.writePackageFile(
              ReaderProgressStoreFileTest.storeInPackage,
              src,
            );
            await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
              t.lintAt(src, 'h);', length: 1),
              t.lintAt(src, 'box.isNotEmpty', length: 'box'.length),
              t.lintAt(src, 'box.removeLast', length: 'box'.length),
              t.lint(src.indexOf('in q) {') + 3, 1),
              t.lintAt(src, 'x);', length: 1),
              t.lintAt(src, 'q.last', length: 1),
              t.lintAt(src, 'q.first', length: 1),
              t.lintAt(src, 'q[0]', length: 1),
              t.lintAt(src, 'await next', length: 'await next'.length),
              t.lintAt(src, 'r);', length: 1),
            ]);
          },
      // 生成器函数体由拿着 Iterable 的人推着跑，不在写口这一次调用里。
      'store_generatorWriter_reported': (ReaderProgressStoreFileTest t) async {
        final String src = _store(
          extra: '''

  @progressWriter
  Iterable<Future<void>> commitLazily(List<ReaderProgressWrite> ws) sync* {
    for (final ReaderProgressWrite w in ws) {
      yield _commit(w);
    }
  }
''',
        );
        final String path = t.writePackageFile(
          ReaderProgressStoreFileTest.storeInPackage,
          src,
        );
        await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
          t.lintAt(src, '_commit(w);\n    }', length: '_commit'.length),
        ]);
      },
      // 第 8 轮复审 nit：事务 action 的信任按声明所在的包认。进度仓文件里自写一个
      // FushiDatabase 子类覆写 transaction、把 action 留着，就不再是许可位置。
      'store_selfWrittenTransactionOverride_reported':
          (ReaderProgressStoreFileTest t) async {
            final String src =
                '''
${_store(extra: '''

  final _HoldDb _hold = _HoldDb();

  @progressWriter
  Future<void> commitHeld(ReaderProgressWrite w) async {
    await _hold.transaction<void>(() => _commitInTransaction(w));
  }

  Future<void> sneak() => (_hold.held! as Future<void> Function())();
''')}
class _HoldDb extends FushiDatabase {
  Object? held;

  @override
  Future<T> transaction<T>(Future<T> Function() action) {
    held = action;
    return super.transaction<T>(action);
  }
}
''';
            final String path = t.writePackageFile(
              ReaderProgressStoreFileTest.storeInPackage,
              src,
            );
            await t.assertDiagnosticsInFile(path, <ExpectedDiagnostic>[
              t.lintAt(
                src,
                '_commitInTransaction(w));\n  }\n\n  Future<void> sneak',
                length: '_commitInTransaction'.length,
              ),
            ]);
          },
      // 真实进度仓的形状：让出控制之前读会话基线拼写入，之后只写基线；落地广播只往外
      // 送（连同形参 origin 交出去，之后不再读它）；内核在库里读当前行后调本类的裁决
      // （它只读值对象自己的字段），由当前行算出的值在各分支里跨 await 用、写入在
      // await 之后再读（都没交出去过）；事务 action 里逐条落库、把库里的结果收进局部
      // 列表交回；附带写入是调用方给的回调、值丢掉的 await。都不报。
      'store_realShape_clean': (ReaderProgressStoreFileTest t) async {
        final String path = t.writePackageFile(
          ReaderProgressStoreFileTest.storeInPackage,
          _realShapeStore,
        );
        await t.assertNoDiagnosticsInFile(path);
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
    // 进度仓里的数据库写入与表对象只许在 @progressWriter 写口里（写口外算
    // unmarkedKind，额度恒为 0）；只有 companion（tableKind）在进度仓里不计。
    expect(
      ReaderPositionWriters.ledger.uncounted[ReaderPositionWriters.writeKind],
      null,
    );
    expect(
      ReaderPositionWriters.ledger.uncounted[ReaderPositionWriters.tableKind],
      <String>[ReaderPositionWriters.storeEntry],
    );
    expect(
      ReaderPositionWriters.exemptions.where(
        (Allowance a) => a.kind == ReaderPositionWriters.unmarkedKind,
      ),
      <Allowance>[],
      reason: '进度仓里碰到落库路径的成员一律是 @progressWriter 写口',
    );
    expect(
      ReaderPositionWriters.ledger.appliesTo('fushi/lib/src/sync/x.dart'),
      isTrue,
    );
  });
}

/// 进度仓文件本身（测试包放在 `packages/fushi_audio`，仓库相对路径与账本的
/// storeEntry 相同）。结构照抄真实进度仓：两个公开写口与会话写口经私有内核落库，碰到
/// 落库路径的成员都打了 `@progressWriter`。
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
  Future<void> _commit(ReaderProgressWrite w) =>
      _db.transaction<void>(() => _commitInTransaction(w));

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

/// 真实进度仓（`reader_progress_store.dart`）的写口形状，第 8 轮判据下应当干净。
const String _realShapeStore = '''
import 'dart:async';

import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';

class Mark {
  Mark(this.stamp);
  final int stamp;
  bool same(int other) => stamp == other;
  int note = 0;
}

/// 同 readerPositionOfRow：新建一个对象、往它的字段里抄行里的值（流进结果，不算交出去）。
Mark markOf(int r) => Mark(0)..note = r;

int _stampOf(Mark m) => markOf(m.stamp).stamp;

class Landings {
  late final Stream<int> stream;
  void add(int n, Object? origin) {}
}

class Store {
  Store(this._db);
  final FushiDatabase _db;
  final Landings _landings = Landings();

  Stream<int> get landings => _landings.stream;

  @progressWriter
  Future<int> commit(
    ReaderProgressWrite w, {
    Future<void> Function()? alongside,
  }) => _commit(w, alongside: alongside, origin: null);

  @progressWriter
  Future<int> commitAll(List<ReaderProgressWrite> ws) async {
    final List<int> landed = await _db.transaction<List<int>>(() async {
      final List<int> out = <int>[];
      for (final ReaderProgressWrite w in ws) {
        final int outcome = await _commitInTransaction(w, alongside: null);
        if (outcome case final int n when n > 0) out.add(n);
      }
      return out;
    });
    for (final int n in landed) {
      _landings.add(n, null);
    }
    return landed.length;
  }

  @progressWriter
  Future<int> _commit(
    ReaderProgressWrite w, {
    required Future<void> Function()? alongside,
    required Object? origin,
  }) async {
    final int outcome = await _db.transaction<int>(
      () => _commitInTransaction(w, alongside: alongside),
    );
    if (outcome > 0) _landings.add(outcome, origin);
    return outcome;
  }

  @progressWriter
  Future<int> _commitInTransaction(
    ReaderProgressWrite w, {
    required Future<void> Function()? alongside,
  }) async {
    final int? current = await _db.getReaderPosition(_book(w));
    final Mark? currentMark = current == null ? null : Mark(current);
    switch (_decide(w, current)) {
      case 0:
        return currentMark?.stamp ?? 0;
      case 1:
        if (alongside != null) await alongside();
        return _stampOf(currentMark!) + currentMark.stamp;
      default:
        await _db.upsertReaderPosition(
          const ReaderPositionsCompanion.insert(bookUid: 'b'),
        );
        if (alongside != null) await alongside();
        final int? landed = await _db.getReaderPosition(_book(w));
        return landed ?? 1;
    }
  }

  static String _book(ReaderProgressWrite w) => 'b';

  int _decide(ReaderProgressWrite w, int? current) =>
      Mark(current ?? 0).same(_stamp(DateTime.now().millisecondsSinceEpoch))
      ? 0
      : 1;

  static int _stamp(int now) => now + 1;
}

class Session {
  Session(this._store, this.bookUid) {
    _sub = _store.landings.listen((int n) => _base = Mark(n));
  }

  final Store _store;
  final String bookUid;
  Mark _base = Mark(0);
  StreamSubscription<int>? _sub;

  Future<void> close() async {
    final StreamSubscription<int>? sub = _sub;
    _sub = null;
    await sub?.cancel();
  }

  @progressWriter
  Future<int> commit(
    ReaderProgressWrite w, {
    Future<void> Function()? alongside,
  }) async {
    final int outcome = await _store._commit(
      _tag(w, _base, bookUid),
      alongside: alongside,
      origin: this,
    );
    if (outcome > 0) _base = Mark(outcome);
    return outcome;
  }

  static ReaderProgressWrite _tag(
    ReaderProgressWrite w,
    Mark base,
    String book,
  ) => w;
}
''';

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

/// 进度仓文件里的规则用例（[ReaderPositionWriters.unmarkedKind]）。
class ReaderProgressStoreFileTest extends ReaderPositionWriterTest {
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
  Future<T> transaction<T>(Future<T> Function() action) => action();
  Future<void> customStatement(String sql, [List<Object?>? args]) async {}
  Object customSelect(String sql, {List<Object?> variables = const []}) => 1;
}
''');
    newPackage('fushi_core').addFile('lib/fushi_core.dart', r'''
import 'package:drift/drift.dart';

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
  Future<int?> getReaderPosition(String bookUid) async => null;
  $FushiDatabaseManager get managers => $FushiDatabaseManager();
}

class FushiDatabase extends DatabaseConnectionUser with _FushiDbLibrary {
  @override
  Future<T> transaction<T>(Future<T> Function() action) =>
      super.transaction<T>(action);
}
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
  @progressWriter
  Future<void> Function(ReaderProgressWrite) get adopter => commit;
  Future<int> countLandings(List<ReaderProgressWrite> writes) async => 0;
}

@progressWriter
Future<void> adoptProgress(ReaderProgressWrite write) async {}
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
