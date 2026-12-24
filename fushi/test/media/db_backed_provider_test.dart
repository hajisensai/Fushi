// 书架 / 标签 provider 的失效契约：数据变了就刷新、数据没变就一条查询都不跑。
//
// 此前它们整体 `watch(appProvider)`：任何偏好 / 主题通知都把整架查询重跑一遍，而真正
// 改数据的写口反倒要各自记得 `ref.invalidate`。现在只订库句柄 + 读过的表
// （`loadFromDatabase`）。这里全部走真实写口落库、**不做任何手动 invalidate**，断言查询
// 条数与刷新结果；BUG-793 / BUG-4356 / BUG-5569 的「任意写口都刷新」也由这里钉住。
import 'dart:async';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/db_backed_provider.dart';
import 'package:fushi/src/media/media_item.dart';
import 'package:fushi/src/media/media_source.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/tag_filter_sheet.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';

import '../helpers/real_until.dart';
import '../helpers/test_platform_services.dart';

class _SelectCounter extends QueryInterceptor {
  final List<String> statements = <String>[];

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    statements.add(statement);
    return super.runSelect(executor, statement, args);
  }
}

EpubBooksCompanion _book(String key, {int importedAt = 1}) =>
    EpubBooksCompanion.insert(
      bookKey: key,
      title: key,
      epubPath: '/tmp/$key.epub',
      extractDir: StoredPath.external('/tmp/$key'),
      chapterCount: 1,
      chaptersJson: '[{"characters":100}]',
      importedAt: importedAt,
    );

ReaderPositionsCompanion _position(String uid, int offset, int at) =>
    ReaderPositionsCompanion(
      bookUid: Value<String>(uid),
      sectionIndex: const Value<int>(0),
      normCharOffset: const Value<int>(0),
      charOffset: Value<int>(offset),
      updatedAt: Value<int>(at),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final FutureProvider<List<MediaItem>> books = fushiBooksProvider(
    JapaneseLanguage.instance,
  );

  late _SelectCounter counter;
  late FushiDatabase db;
  late AppModel app;
  late ProviderContainer container;

  setUp(() async {
    counter = _SelectCounter();
    db = FushiDatabase.forTesting(
      NativeDatabase.memory().interceptWith(counter),
    );
    final PreferencesRepository prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    MediaSource.setDatabase(db);
    app = AppModel(testPlatformServices())
      ..wireDatabaseForTesting(db)
      ..wirePreferencesForTesting(prefs)
      ..forwardPreferenceChangesForTesting();
    container = ProviderContainer(
      overrides: <Override>[appProvider.overrideWith((Ref ref) => app)],
    );
  });

  tearDown(() async {
    container.dispose();
    MediaSource.clearDatabase(db);
    await db.close();
  });

  /// 内存库在本 isolate 里同步执行，写入通知与比戳都只隔事件队列：冲刷完还没重载 = 不会
  /// 重载。只用在「某事没发生」之前；等结果出来用 [until]。
  Future<void> settle() => pumpEventQueue(times: 100);

  Future<void> until(bool Function() test, String what) =>
      untilReal(test, what: what, interval: const Duration(milliseconds: 5));

  Future<void> untilLoaded(List<ProviderListenable<Object?>> all) => until(
    () => all.every(
      (ProviderListenable<Object?> p) =>
          (container.read(p)! as AsyncValue<Object?>).hasValue,
    ),
    '首次装载完成',
  );

  Future<void> listenAndLoad(List<ProviderListenable<Object?>> all) async {
    for (final ProviderListenable<Object?> p in all) {
      container.listen<Object?>(p, (_, _) {});
    }
    await untilLoaded(all);
    counter.statements.clear();
  }

  T value<T>(ProviderBase<AsyncValue<T>> provider) =>
      container.read(provider).requireValue;

  test('AppModel 通知（改偏好 / 主题 / 同步状态）不触发任何书架或标签查询', () async {
    await db.insertEpubBook(_book('a'));
    await listenAndLoad(<ProviderListenable<Object?>>[
      books,
      srtBooksProvider,
      srtBookMissingAudioUidsProvider,
      bookSourceConditionsProvider,
      bookLastReadAtProvider,
      completedEpubBookKeysProvider,
      epubBookUidByKeyProvider,
      allTagsProvider,
      bookTagMapProvider,
      srtBookTagMapProvider,
      collectionTagMapProvider,
      videoBookTagMapProvider,
      gameTagMapProvider,
      filteredBookIdsProvider,
      filteredSrtBookUidsProvider,
      filteredVideoBookUidsProvider,
      filteredGameIdsProvider,
      filteredCollectionIdsProvider,
    ]);
    final List<MediaItem> before = value(books);

    for (int i = 0; i < 3; i++) {
      app.notifyPreferencesChanged();
      await settle();
    }

    expect(counter.statements, isEmpty);
    expect(identical(value(books), before), isTrue);
  });

  group('书单', () {
    test('导入 / 删除 / 改作者都刷新；读完标记与书单无关，只比戳不重载', () async {
      await listenAndLoad(<ProviderListenable<Object?>>[books]);
      expect(value(books), isEmpty);

      await db.insertEpubBook(_book('a'));
      await until(() => value(books).length == 1, '导入后书单刷新');

      await db.updateEpubBookAuthor('a', '著者');
      await until(() => value(books).single.author == '著者', '改作者后书单刷新');
      await settle();

      final List<MediaItem> before = value(books);
      await db.setEpubBookCompleted('a', DateTime(2026));
      await settle();
      expect(identical(value(books), before), isTrue);

      await db.deleteEpubBook('a');
      await until(() => value(books).isEmpty, '删书后书单刷新');
    });

    test('每章字数重算后位数不变（JSON 总长相同）也刷新书架进度', () async {
      await db.insertEpubBook(_book('a'));
      final String uid = (await db.getEpubBook('a'))!.uid;
      await db.upsertReaderPosition(_position(uid, 10, 1));
      await listenAndLoad(<ProviderListenable<Object?>>[books]);
      expect(value(books).single.duration, 100);

      await db.updateEpubBookChaptersJson('a', '[{"characters":200}]');
      await until(() => value(books).single.duration == 200, '字数重算后书单刷新');
    });

    test('改自定义显示名后换一份新书单（首页按书单身份记忆化的派生才会重算）', () async {
      await db.insertEpubBook(_book('a'));
      await listenAndLoad(<ProviderListenable<Object?>>[books]);
      final List<MediaItem> before = value(books);

      await ReaderFushiSource.instance.setOverrideTitleFromMediaItem(
        item: before.single,
        title: '自定义名',
      );
      await until(() => !identical(value(books), before), '改名后书单换代');
      expect(
        ReaderFushiSource.instance.getDisplayTitleFromMediaItem(
          value(books).single,
        ),
        '自定义名',
      );
    });

    test('漫画章：标记已读即时刷新书单与时刻表；翻页写页码不重载', () async {
      await db.insertEpubBook(_book('a'));
      await listenAndLoad(<ProviderListenable<Object?>>[
        books,
        bookLastReadAtProvider,
      ]);
      final List<MediaItem> before = value(books);

      await db.saveMangaChapterState(
        bookUid: '在线',
        chapterKey: '/c/1',
        lastPage: 3,
      );
      await settle();
      expect(identical(value(books), before), isTrue);

      await db.markMangaChaptersRead(
        bookUid: '在线',
        chapterKeys: <String>['/c/1'],
      );
      await until(() => !identical(value(books), before), '标记已读后书单换代');
      await until(
        () => (value(bookLastReadAtProvider)['在线'] ?? 0) > 0,
        '标记已读后时刻表刷新',
      );
    });

    test('没人看着时落的阅读位置，下次打开读得到；挂着时翻页不重查', () async {
      await db.insertEpubBook(_book('a'));
      final String uid = (await db.getEpubBook('a'))!.uid;
      await db.upsertReaderPosition(_position(uid, 10, 1));
      final ProviderSubscription<Object?> shelf = container.listen<Object?>(
        books,
        (_, _) {},
      );
      final ProviderSubscription<Object?> recency = container.listen<Object?>(
        bookLastReadAtProvider,
        (_, _) {},
      );
      await untilLoaded(<ProviderListenable<Object?>>[
        books,
        bookLastReadAtProvider,
      ]);
      expect(value(books).single.position, 10);
      counter.statements.clear();

      await db.upsertReaderPosition(_position(uid, 20, 2));
      await settle();
      expect(
        counter.statements.where((String s) => s.contains('json_each')),
        isEmpty,
        reason: '翻页写位置时书架还挂着：由页面按节流失效，不逐页重查整架',
      );

      shelf.close();
      recency.close();
      await settle();
      await db.upsertReaderPosition(_position(uid, 40, 3));
      await settle();
      expect((await container.read(books.future)).single.position, 40);
      expect((await container.read(bookLastReadAtProvider.future))[uid], 3);
    });

    test('字幕书写入 / 删除都刷新', () async {
      await listenAndLoad(<ProviderListenable<Object?>>[srtBooksProvider]);
      await db.upsertSrtBook(
        SrtBooksCompanion.insert(
          uid: 'srt/a',
          title: 'A',
          srtPath: StoredPath.external('/tmp/a.srt'),
          importedAt: 1,
        ),
      );
      await until(
        () => value<List<SrtBook>>(srtBooksProvider).length == 1,
        '导入字幕书后刷新',
      );
      await db.deleteSrtBookByUid('srt/a');
      await until(
        () => value<List<SrtBook>>(srtBooksProvider).isEmpty,
        '删字幕书后刷新',
      );
    });

    test('bookKey → uid 换算表：导入 / 删除刷新，改列不换代', () async {
      await db.insertEpubBook(_book('a'));
      await listenAndLoad(<ProviderListenable<Object?>>[
        epubBookUidByKeyProvider,
      ]);
      final Map<String, String> before = value(epubBookUidByKeyProvider);
      expect(before.keys, <String>['a']);

      await db.updateEpubBookAuthor('a', 'x');
      await settle();
      expect(identical(value(epubBookUidByKeyProvider), before), isTrue);

      await db.insertEpubBook(_book('b'));
      await until(
        () => value(epubBookUidByKeyProvider).length == 2,
        '导入后换算表刷新',
      );
    });
  });

  group('标签', () {
    test('建 / 改名 / 打标 / 撤标 / 删标签，标签池、各映射与筛选结果都跟着变', () async {
      await listenAndLoad(<ProviderListenable<Object?>>[
        allTagsProvider,
        bookTagMapProvider,
        gameTagMapProvider,
        filteredBookIdsProvider,
      ]);
      final int tag = await db.createTag('旧名', 1);
      await until(() => value(allTagsProvider).length == 1, '建标签后标签池刷新');

      container.read(selectedTagIdsProvider.notifier).state = <int>{tag};
      await until(
        () => value(filteredBookIdsProvider)?.isEmpty ?? false,
        '选中标签后筛选结果出来',
      );
      await db.addTagToBook('a', tag);
      await until(
        () => value(filteredBookIdsProvider)?.contains('a') ?? false,
        '打标后筛选结果刷新',
      );
      await until(
        () => value(bookTagMapProvider)['a']?.single.name == '旧名',
        '打标后书的标签映射刷新',
      );
      await db.addTagToGame('g', tag);
      await until(
        () => value(gameTagMapProvider).containsKey('g'),
        '打标后游戏的标签映射刷新',
      );

      await db.updateTag(tag, name: '新名');
      await until(
        () => value(bookTagMapProvider)['a']?.single.name == '新名',
        '改名后标签映射刷新',
      );

      await db.removeTagFromBook('a', tag);
      await until(
        () => value(filteredBookIdsProvider)?.isEmpty ?? false,
        '撤标后筛选结果刷新',
      );
      await db.deleteTag(tag);
      await until(() => value(allTagsProvider).isEmpty, '删标签后标签池刷新');
      await until(() => value(gameTagMapProvider).isEmpty, '删标签后映射刷新');
    });
  });

  test('换库（恢复 / 切数据根）后读新库', () async {
    await db.insertEpubBook(_book('old'));
    await listenAndLoad(<ProviderListenable<Object?>>[books, allTagsProvider]);
    final FushiDatabase next = FushiDatabase.forTesting(
      NativeDatabase.memory(),
    );
    addTearDown(next.close);
    await next.insertEpubBook(_book('new'));
    await next.createTag('t', 1);
    await app.closeDatabase();
    app
      ..wireDatabaseForTesting(next)
      ..notifyPreferencesChanged();
    await until(
      () => value(books).map((MediaItem m) => m.title).join() == 'new',
      '换库后书单来自新库',
    );
    await until(() => value(allTagsProvider).length == 1, '换库后标签来自新库');
  });

  group('装载途中的写入', () {
    test('没有订阅者的 `.future` 不会因途中写入永远等不到结果', () async {
      final Completer<void> gate = Completer<void>();
      int loads = 0;
      final FutureProvider<int> provider = FutureProvider<int>((
        FutureProviderRef<int> ref,
      ) {
        return loadFromDatabase<int>(
          ref,
          db: db,
          tables: <ResultSetImplementation<dynamic, dynamic>, DbStamp?>{
            db.bookTags: null,
          },
          load: () async {
            loads++;
            if (loads == 1) await gate.future;
            return (await db.getAllTags()).length;
          },
        );
      });
      final Future<int> pending = container.read(provider.future);
      await settle();
      await db.createTag('a', 1);
      await db.createTag('b', 1);
      await settle();
      expect(loads, 1, reason: '装载途中只记账，不失效');
      gate.complete();
      expect(await pending.timeout(const Duration(seconds: 5)), 2);

      // 途中落的写入在出值后补一次；密集写入只折成一次重载。
      expect(await container.read(provider.future), 2);
      expect(loads, 2);
    });
  });
}
