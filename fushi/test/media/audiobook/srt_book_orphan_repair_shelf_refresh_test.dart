import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;

import '../../helpers/test_platform_services.dart';

class _DbAppModel extends AppModel {
  _DbAppModel(this._db) : super(testPlatformServices());

  final FushiDatabase _db;

  @override
  FushiDatabase get database => _db;
}

/// BUG-5828：启动修复 [SrtBookRepository.removeOrphanedPairedRows] 在后台跑，可能晚于
/// 书架首次出图。书架的字幕书数据（[srtBooksProvider]）订阅 `watchSrtBookUids()`
/// 的 uid 集合（BUG-793）：修复删掉行，集合变了，书单重读一次、原书卡回来；修复
/// 什么都没删，不写表，书单不重读。这里在 provider 层锁这两条。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late Directory docs;
  late FushiDatabase db;
  late ProviderContainer container;
  late List<List<String>> triggers;
  late StreamSubscription<List<String>> triggerSub;

  setUp(() async {
    docs = await Directory.systemTemp.createTemp('srt_orphan_refresh_');
    AudiobookStorage.documentsRootResolver = () async => docs;
    db = FushiDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() async {
    await triggerSub.cancel();
    container.dispose();
    await db.close();
    AudiobookStorage.documentsRootResolver = null;
    if (docs.existsSync()) {
      try {
        docs.deleteSync(recursive: true);
      } on FileSystemException {
        // Windows 上偶发句柄未释放，与测试结论无关。
      }
    }
  });

  /// 修复前删除的结局：配对行还在，`audiobooks` 行与持久目录都没了。
  Future<void> seedLegacyOrphan(String bookKey) async {
    final Directory dir = await AudiobookStorage.ensurePersistDir(bookKey);
    final File audio = File(p.join(dir.path, 'tts_0.m4a'))
      ..writeAsStringSync('A');
    await SrtBookRepository(db).save(
      SrtBook()
        ..uid = epubBackedSrtBookUid(bookKey)
        ..title = bookKey
        ..srtPath = p.join(dir.path, 'book.srt')
        ..audioPaths = <String>[audio.path]
        ..importedAt = 1
        ..bookKey = bookKey,
    );
    await AudiobookStorage.deletePersistDir(bookKey);
  }

  Future<void> seedStandalone(String uid) => SrtBookRepository(db).save(
    SrtBook()
      ..uid = uid
      ..title = uid
      ..srtPath = '/subs/$uid.srt'
      ..importedAt = 1
      ..bookKey = '',
  );

  /// 书架那条书单（[srtBooksProvider]）的最新一份（uid 排序）。
  List<String>? shelfList() {
    final List<SrtBook>? v = container.read(srtBooksProvider).valueOrNull;
    return v == null
        ? null
        : (<String>[for (final SrtBook b in v) b.uid]..sort());
  }

  Future<void> waitUntil(bool Function() done) async {
    final Stopwatch sw = Stopwatch()..start();
    while (!done()) {
      if (sw.elapsed > const Duration(seconds: 10)) {
        fail('timed out; triggers=$triggers shelf=${shelfList()}');
      }
      await container.pump();
      await Future<void>.delayed(Duration.zero);
    }
  }

  /// 订书架书单，同时订它重读的触发源：与 provider 同一个表达式
  /// `watchSrtBookUids().distinct(listEquals)`（`_srtBookUidsProvider`）。
  Future<void> startWatching() async {
    container = ProviderContainer(
      overrides: <Override>[appProvider.overrideWith((_) => _DbAppModel(db))],
    );
    container.listen(srtBooksProvider, (_, _) {});
    await container.read(srtBooksProvider.future);
    triggers = <List<String>>[];
    triggerSub = db
        .watchSrtBookUids()
        .distinct(listEquals)
        .listen(
          (List<String> uids) => triggers.add(List<String>.of(uids)..sort()),
        );
    await waitUntil(() => triggers.isNotEmpty); // 首份 = 订阅时的现状，不是重读。
  }

  test('repair removes a row → the shelf trigger fires once and the shelf '
      'list loses the orphan', () async {
    await seedLegacyOrphan('BK');
    await seedStandalone('srtbook_1');
    await startWatching();
    expect(shelfList(), <String>['srtbook_1', epubBackedSrtBookUid('BK')]);

    expect(await SrtBookRepository(db).removeOrphanedPairedRows(), 1);
    await waitUntil(() => triggers.length >= 2);
    await waitUntil(() => listEquals(shelfList(), <String>['srtbook_1']));
    expect(
      ReaderFushiSource.audiobookShadowedBookKeys(
        container.read(srtBooksProvider).requireValue,
        formatOf: (String _) => BookFormat.epub,
      ),
      isEmpty,
    );

    // 对照写入：变更通知按顺序到达，修复若多触发了一次，会排在对照这一份前面。
    await seedStandalone('srtbook_2');
    await waitUntil(() => triggers.length >= 3);
    expect(triggers, <List<String>>[
      <String>['srtbook_1', epubBackedSrtBookUid('BK')],
      <String>['srtbook_1'],
      <String>['srtbook_1', 'srtbook_2'],
    ]);
  });

  test('repair removes nothing → the shelf trigger does not fire', () async {
    await seedStandalone('srtbook_1');
    await startWatching();

    expect(await SrtBookRepository(db).removeOrphanedPairedRows(), 0);
    await seedStandalone('srtbook_2');
    await waitUntil(() => triggers.length >= 2);
    expect(triggers, <List<String>>[
      <String>['srtbook_1'],
      <String>['srtbook_1', 'srtbook_2'],
    ]);
  });
}
