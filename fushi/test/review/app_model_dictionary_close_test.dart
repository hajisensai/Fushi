import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/dictionary_repository.dart';
import 'package:fushi/src/startup/exit_flush_registry.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' show Database;

import '../helpers/test_platform_services.dart';

class _MetadataInsertGate extends QueryInterceptor {
  Completer<void>? gate;
  final Completer<void> entered = Completer<void>();

  @override
  Future<int> runInsert(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    final Completer<void>? pending = gate;
    if (pending != null && statement.contains('dictionary_metadata')) {
      gate = null;
      entered.complete();
      await pending.future;
    }
    return executor.runInsert(statement, args);
  }
}

final class _CloseRecordingDatabase extends FushiDatabase {
  _CloseRecordingDatabase(QueryExecutor executor) : super.forTesting(executor);

  int closeCalls = 0;
  bool failHistoryWrite = false;

  @override
  Future<void> close() {
    closeCalls++;
    return super.close();
  }

  @override
  Future<DictionaryHistorySyncResult> syncDictionaryHistory({
    required List<DictionaryHistoryRetainedRow> retained,
    required List<DictionaryHistoryCompanion> inserted,
  }) {
    if (failHistoryWrite) {
      throw const FileSystemException('injected history flush failure');
    }
    return super.syncDictionaryHistory(retained: retained, inserted: inserted);
  }
}

// Only the next platform startup is inert. The three close/retry entry points,
// repository queue and SQLite file persistence below are production code.
class _RestartBoundaryAppModel extends AppModel {
  _RestartBoundaryAppModel() : super(testPlatformServices());

  int initialiseCalls = 0;
  bool? repoReadyAtInitialise;

  @override
  Future<void> initialise() async {
    initialiseCalls++;
    repoReadyAtInitialise = _hasDictRepo(this);
  }
}

Future<void> _close(_RestartBoundaryAppModel model, String boundary) =>
    switch (boundary) {
      'closeDatabase' => model.closeDatabase(),
      'closeForPopup' => model.closeForPopup(),
      'retryInitialise' => model.retryInitialise(),
      _ => throw ArgumentError.value(boundary),
    };

/// 本代会话有没有词典仓库（`AppModel.dictRepo` 没有开着的会话就抛 [PrefsNotLoadedError]，
/// BUG-5637 删掉了 `isDictionaryRepoReady`）。
bool _hasDictRepo(AppModel model) {
  try {
    model.dictRepo;
    return true;
  } on PrefsNotLoadedError {
    return false;
  }
}

/// 文件库夹具：本文件测的是关库前把排队的写落进文件、重开能读回，不测掉电持久性。
/// 关掉逐语句 fsync（`synchronous = OFF`，写照样进文件、同进程重开可见）：否则新建库时
/// 整条迁移阶梯每句一次 fsync，本机就要 3～4 s，满载的慢节点上单个用例超过 30 s。
NativeDatabase _fileDb(File file) => NativeDatabase(
  file,
  setup: (Database raw) => raw.execute('PRAGMA synchronous = OFF'),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final String boundary in <String>[
    'closeDatabase',
    'closeForPopup',
    'retryInitialise',
  ]) {
    test(
      '$boundary drains queued metadata before closing the file DB',
      () async {
        final Directory scratch = Directory.systemTemp.createTempSync(
          'fushi-dictionary-close-',
        );
        final File databaseFile = File(p.join(scratch.path, 'fixture.sqlite'));
        final _MetadataInsertGate fault = _MetadataInsertGate();
        final _CloseRecordingDatabase db = _CloseRecordingDatabase(
          _fileDb(databaseFile).interceptWith(fault),
        );
        final DictionaryRepository repo = DictionaryRepository(db);
        final _RestartBoundaryAppModel model = _RestartBoundaryAppModel()
          ..wireDatabaseForTesting(db, dictionaryRepository: repo);
        try {
          await repo.loadFromDb();
          await repo.persistDictionary(
            Dictionary(
              name: 'close fixture',
              formatKey: 'yomichan',
              order: 0,
              displayName: 'before',
            ),
          );
          expect(ExitFlushRegistry.instance.callbackCount, 1);
          final Dictionary snapshot = repo.dictionaries.single;
          final Completer<void> gate = Completer<void>();
          fault.gate = gate;
          final Future<void> rename = repo.setDictionaryDisplayName(
            snapshot,
            'after',
          );
          await fault.entered.future;
          final Future<void> language = repo.setDictionaryLanguageOverride(
            snapshot,
            'ja',
          );
          bool finished = false;
          final Future<void> closing = _close(model, boundary).then((_) {
            finished = true;
          });
          try {
            // Empty event turn settles async quiesce while SQL remains blocked.
            await Future<void>(() {});
            expect(
              db.closeCalls,
              0,
              reason: 'a Dart-queued write must enter Drift before close',
            );
            expect(finished, isFalse);
          } finally {
            gate.complete();
            await rename;
            await language;
            await closing;
          }
          expect(db.closeCalls, 1);
          if (boundary == 'retryInitialise') {
            expect(model.initialiseCalls, 1);
            expect(model.repoReadyAtInitialise, isFalse);
            expect(_hasDictRepo(model), isFalse);
            expect(
              ExitFlushRegistry.instance.callbackCount,
              0,
              reason: 'retry must unregister the old repository callback',
            );
          }
          final FushiDatabase reopened = FushiDatabase.forTesting(
            _fileDb(databaseFile),
          );
          try {
            final DictionaryMetaRow stored =
                (await reopened.getAllDictionaryMetadata()).single;
            expect(stored.displayName, 'after');
            expect(stored.languageOverride, 'ja');
          } finally {
            await reopened.close();
          }
        } finally {
          repo.dispose();
          if (db.closeCalls == 0) await db.close();
          scratch.deleteSync(recursive: true);
        }
      },
    );

    test(
      // BUG-5637：词典仓库随会话一起建，没有「库开了、仓库还没建」的窗口；部分初始化
      // 停在仓库还没装载的地方，三个关库入口照样收得干净。
      '$boundary accepts partial init before the dictionary repo is loaded',
      () async {
        final _CloseRecordingDatabase db = _CloseRecordingDatabase(
          NativeDatabase.memory(),
        );
        final _RestartBoundaryAppModel model = _RestartBoundaryAppModel()
          ..wireDatabaseForTesting(db);
        try {
          await db.getAllDictionaryMetadata();
          expect(_hasDictRepo(model), isTrue);
          expect(
            () => model.dictRepo.dictionaries,
            throwsA(isA<PrefsNotLoadedError>()),
            reason: 'an unloaded repository must not read as "no dictionaries"',
          );
          await _close(model, boundary);
          expect(db.closeCalls, 1);
          if (boundary == 'retryInitialise') {
            expect(model.initialiseCalls, 1);
            expect(model.repoReadyAtInitialise, isFalse);
          }
        } finally {
          if (db.closeCalls == 0) await db.close();
        }
      },
    );
  }

  for (final String boundary in <String>['closeDatabase', 'closeForPopup']) {
    test('$boundary still closes when the history flush fails', () async {
      final _CloseRecordingDatabase db = _CloseRecordingDatabase(
        NativeDatabase.memory(),
      );
      final DictionaryRepository repo = DictionaryRepository(db);
      final _RestartBoundaryAppModel model = _RestartBoundaryAppModel()
        ..wireDatabaseForTesting(db, dictionaryRepository: repo);
      try {
        await repo.loadFromDb();
        repo.addHistoryResult(
          DictionarySearchResult(
            searchTerm: 'fixture',
            entries: <DictionaryEntry>[DictionaryEntry(word: 'fixture')],
          ),
          10,
        );
        db.failHistoryWrite = true;
        // 查词历史是可丢的 debounce 数据：它写失败不能让关库停在半路
        // （已标记未初始化、连接却还开着）。
        await _close(model, boundary);
        expect(db.closeCalls, 1);
      } finally {
        repo.dispose();
        if (db.closeCalls == 0) await db.close();
      }
    });
  }

  test('retry keeps the old connection and repo if flushing fails', () async {
    final Directory scratch = Directory.systemTemp.createTempSync(
      'fushi-dictionary-close-retry-',
    );
    final File databaseFile = File(p.join(scratch.path, 'fixture.sqlite'));
    final _CloseRecordingDatabase db = _CloseRecordingDatabase(
      _fileDb(databaseFile),
    );
    final DictionaryRepository repo = DictionaryRepository(db);
    final _RestartBoundaryAppModel model = _RestartBoundaryAppModel()
      ..wireDatabaseForTesting(db, dictionaryRepository: repo);
    try {
      await repo.loadFromDb();
      repo.addHistoryResult(
        DictionarySearchResult(
          searchTerm: 'fixture',
          entries: <DictionaryEntry>[DictionaryEntry(word: 'fixture')],
        ),
        10,
      );
      db.failHistoryWrite = true;
      await model.retryInitialise();
      expect(db.closeCalls, 0);
      expect(model.initialiseCalls, 0);
      expect(_hasDictRepo(model), isTrue);
      expect(ExitFlushRegistry.instance.callbackCount, 1);
      expect(model.initError, contains('injected history flush failure'));
      expect(
        await db.getAllDictionaryMetadata(),
        isEmpty,
        reason: 'the retained connection is still usable',
      );
      db.failHistoryWrite = false;
      await model.retryInitialise();
      expect(db.closeCalls, 1);
      expect(model.initialiseCalls, 1);
      expect(_hasDictRepo(model), isFalse);
      final FushiDatabase reopened = FushiDatabase.forTesting(
        _fileDb(databaseFile),
      );
      try {
        final rows = await reopened.getAllDictionaryHistory();
        expect(
          rows,
          hasLength(1),
          reason: 'retry without another lookup must retain failed history',
        );
        expect(
          DictionarySearchResult.fromJson(rows.single.resultJson).searchTerm,
          'fixture',
        );
      } finally {
        await reopened.close();
      }
    } finally {
      repo.dispose();
      if (db.closeCalls == 0) await db.close();
      scratch.deleteSync(recursive: true);
    }
  });
}
