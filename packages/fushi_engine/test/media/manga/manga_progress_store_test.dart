// MangaProgressStore 的章会话（BUG-5655 的章级等价物）与「每种书一条写路径」：
//
// - 章节式漫画阅读器开着某一章时，互联按章 LWW 落进来的更新章状态：会话没翻过 → 提交
//   被挡下（关书 flush 不盖回），并收到落地广播；翻过 → 本机的移动胜出，戳严格更新；
// - 已经同位 → 只挪基线，读到末页这种篇幅变化照常写；
// - 单章作品那一章归书级进度仓：章会话 / 对端落地 / Kavita 采用都不收，作品页标已读 /
//   未读按形态转交书级进度仓（它的会话收到落地）。
import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:fushi_audio/fushi_audio_core.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/manga/manga_progress_store.dart';
import 'package:fushi_engine/sync/manga_chapter_progress_sync.dart';
import 'package:test/test.dart';

String _descriptor({required String seriesKey, required bool chaptered}) =>
    jsonEncode(<String, Object?>{
      'type': 'hibiki-online-manga',
      'version': 3,
      'runtime': 'interconnect',
      'extensionPackage': 'pkg',
      'sourceId': 'src',
      'series': <String, Object?>{
        'key': seriesKey,
        'title': 'T',
        'raw': <String, Object?>{if (chaptered) 'chaptered': true},
      },
      'chapters': <Object?>[
        <String, Object?>{'key': seriesKey, 'name': ''},
      ],
    });

Future<String> _insertManga(
  FushiDatabase db, {
  required String key,
  required bool chaptered,
}) async {
  await db
      .into(db.epubBooks)
      .insert(
        EpubBooksCompanion.insert(
          bookKey: key,
          uid: Value<String>('u-$key'),
          title: 'T $key',
          epubPath: 'manga.json',
          extractDir: StoredPath.external('/m/$key'),
          chapterCount: 2,
          chaptersJson: '[]',
          importedAt: 1,
          format: const Value<String>('manga'),
          sourceMetadata: Value<String?>(
            _descriptor(seriesKey: 'peer-$key', chaptered: chaptered),
          ),
        ),
      );
  return 'u-$key';
}

/// 翻页模式：库里的偏移列在阅读器坐标里恒 0。
int _paged(int stored) => 0;

Future<void> _landRemote(
  FushiDatabase db,
  String bookUid,
  String chapterKey, {
  required int page,
  required int stamp,
  int? readAt,
}) async {
  final List<String> written = await landMangaChapterStates(
    db,
    bookUid: bookUid,
    incoming: <String, RemoteMangaChapterState>{
      chapterKey: RemoteMangaChapterState(
        lastPage: page,
        lastFraction: 0,
        pageCount: 10,
        readAt: readAt,
        updatedAtMs: stamp,
      ),
    },
    nowMs: DateTime.now().millisecondsSinceEpoch,
  );
  expect(written, <String>[chapterKey]);
}

void main() {
  late FushiDatabase db;
  late MangaProgressStore store;

  setUp(() {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    store = MangaProgressStore(db);
  });

  tearDown(() => db.close());

  test('同一个库恒为同一个实例（落地广播给同进程的所有会话）', () {
    expect(identical(MangaProgressStore(db), store), isTrue);
  });

  group('章会话', () {
    late String uid;
    const String ch = '/chapter/1';
    late MangaChapterProgress opened;

    setUp(() async {
      uid = await _insertManga(db, key: 'series', chaptered: true);
      await _landRemote(db, uid, ch, page: 3, stamp: 1000);
      opened = (await store.chapter(bookUid: uid, chapterKey: ch))!;
    });

    test('开着时外部落地：没翻过 → 收到广播、提交被挡下，关书 flush 不盖回', () async {
      final List<MangaChapterProgress> seen = <MangaChapterProgress>[];
      final MangaChapterSession session = store.openChapterSession(
        bookUid: uid,
        chapterKey: ch,
        opened: opened,
        fractionOf: _paged,
        onExternalLanding: seen.add,
      );
      addTearDown(session.close);

      // 另一台设备读到第 7 页，互联按章 LWW 落到本机。
      await _landRemote(db, uid, ch, page: 7, stamp: opened.updatedAt + 1);
      await Future<void>.delayed(Duration.zero);
      expect(seen.map((MangaChapterProgress p) => p.page), <int>[7]);
      expect(
        session.reconcile(seen.single, page: 3, fraction: 0),
        ReaderSessionVerdict.keepCurrent,
      );

      // 页面没跟过去（例如还在装载），关书 flush 仍停在开章那页：外部落地是更新的事实。
      final MangaChapterCommitOutcome outcome = await session.commit(
        page: 3,
        fraction: 0,
      );
      expect(outcome, isA<MangaChapterKept>());
      expect(outcome.inPlace, isFalse);
      expect((await store.chapter(bookUid: uid, chapterKey: ch))?.page, 7);
    });

    test('开着时外部落地、本机也翻过：本机的移动胜出，戳严格新于外部戳', () async {
      final MangaChapterSession session = store.openChapterSession(
        bookUid: uid,
        chapterKey: ch,
        opened: opened,
        fractionOf: _paged,
      );
      addTearDown(session.close);
      final int external = DateTime.now().millisecondsSinceEpoch + 60000;
      await _landRemote(db, uid, ch, page: 7, stamp: external);

      final MangaChapterCommitOutcome outcome = await session.commit(
        page: 5,
        fraction: 0,
      );
      expect(outcome, isA<MangaChapterWritten>());
      final MangaChapterProgress now = (await store.chapter(
        bookUid: uid,
        chapterKey: ch,
      ))!;
      expect(now.page, 5);
      expect(now.updatedAt, greaterThan(external));
    });

    test('跟过去之后基线在外部那一行：之后翻页照常写；自己的写入不回调自己', () async {
      final List<MangaChapterProgress> seen = <MangaChapterProgress>[];
      final MangaChapterSession session = store.openChapterSession(
        bookUid: uid,
        chapterKey: ch,
        opened: opened,
        fractionOf: _paged,
        onExternalLanding: seen.add,
      );
      addTearDown(session.close);
      await _landRemote(db, uid, ch, page: 7, stamp: opened.updatedAt + 1);
      await Future<void>.delayed(Duration.zero);
      session.follow(seen.single);

      expect(
        await session.commit(page: 8, fraction: 0),
        isA<MangaChapterWritten>(),
      );
      await Future<void>.delayed(Duration.zero);
      expect(seen, hasLength(1), reason: '会话不跟自己的写入');
      expect((await store.chapter(bookUid: uid, chapterKey: ch))?.page, 8);
    });

    // BUG-5966：没有别的写者、开章不翻页就关：不写、不换戳（同一条裁决，fushi_core）。
    test('没有别的写者、没翻过：关章 flush 不写、戳原样', () async {
      final MangaChapterSession session = store.openChapterSession(
        bookUid: uid,
        chapterKey: ch,
        opened: opened,
        fractionOf: _paged,
      );
      addTearDown(session.close);
      final MangaChapterCommitOutcome outcome = await session.commit(
        page: opened.page,
        fraction: 0,
      );
      expect(outcome, isA<MangaChapterAligned>());
      expect(
        (await store.chapter(bookUid: uid, chapterKey: ch))?.updatedAt,
        opened.updatedAt,
      );
      expect(
        await session.commit(page: opened.page + 1, fraction: 0),
        isA<MangaChapterWritten>(),
      );
    });

    test('外部落地已是会话的位置：只挪基线；读到末页的读完标记照常写', () async {
      final MangaChapterSession session = store.openChapterSession(
        bookUid: uid,
        chapterKey: ch,
        opened: opened,
        fractionOf: _paged,
      );
      addTearDown(session.close);
      await _landRemote(db, uid, ch, page: 9, stamp: opened.updatedAt + 1);

      final MangaChapterCommitOutcome aligned = await session.commit(
        page: 9,
        fraction: 0,
      );
      expect(aligned, isA<MangaChapterAligned>());
      expect(aligned.inPlace, isTrue);

      final MangaChapterCommitOutcome finished = await session.commit(
        page: 9,
        fraction: 0,
        readAt: 1234,
      );
      expect(finished, isA<MangaChapterWritten>());
      expect((await store.chapter(bookUid: uid, chapterKey: ch))?.readAt, 1234);
    });
  });

  group('每种书一条写路径', () {
    test('单章作品：章会话提交、Kavita 采用抛 ContractError，对端按章落地不写', () async {
      final String uid = await _insertManga(db, key: 'vol', chaptered: false);
      const String ch = 'peer-vol';
      final MangaChapterSession session = store.openChapterSession(
        bookUid: uid,
        chapterKey: ch,
        opened: null,
        fractionOf: _paged,
      );
      addTearDown(session.close);
      await expectLater(
        session.commit(page: 1, fraction: 0),
        throwsA(isA<ContractError>()),
      );
      await expectLater(
        store.adoptChapters(
          bookUid: uid,
          writes: <MangaChapterStateWrite>[
            (
              chapterKey: ch,
              lastPage: 1,
              pageCount: null,
              readAt: null,
              clearRead: false,
            ),
          ],
        ),
        throwsA(isA<ContractError>()),
      );
      expect(
        await landMangaChapterStates(
          db,
          bookUid: uid,
          incoming: <String, RemoteMangaChapterState>{
            ch: const RemoteMangaChapterState(
              lastPage: 4,
              lastFraction: 0,
              pageCount: null,
              readAt: null,
              updatedAtMs: 5,
            ),
          },
          nowMs: DateTime.now().millisecondsSinceEpoch,
        ),
        isEmpty,
      );
      expect(await store.chapter(bookUid: uid, chapterKey: ch), isNull);
    });

    test('书已删：Kavita 采用 / 对账、作品页标记、章会话提交都回 MangaBookGone，不抛、不写、'
        '不广播', () async {
      final String uid = await _insertManga(db, key: 'gone', chaptered: true);
      const String ch = '/chapter/1';
      final List<MangaChapterLanding> landed = <MangaChapterLanding>[];
      final StreamSubscription<MangaChapterLanding> sub = store.landings.listen(
        landed.add,
      );
      addTearDown(sub.cancel);
      final MangaChapterSession session = store.openChapterSession(
        bookUid: uid,
        chapterKey: ch,
        opened: null,
        fractionOf: _paged,
      );
      addTearDown(session.close);
      await db.deleteEpubBook('gone');

      expect(
        await store.adoptChapters(
          bookUid: uid,
          writes: <MangaChapterStateWrite>[
            (
              chapterKey: ch,
              lastPage: 3,
              pageCount: 10,
              readAt: null,
              clearRead: false,
            ),
          ],
        ),
        isA<MangaBookGone>(),
      );
      expect(
        await store.markChaptersRead(
          bookUid: uid,
          chapterKeys: <String>[ch],
          read: true,
        ),
        isA<MangaBookGone>(),
      );
      final MangaChapterCommitOutcome committed = await session.commit(
        page: 2,
        fraction: 0,
      );
      expect(committed, isA<MangaBookGone>());
      expect(committed.inPlace, isFalse);
      await Future<void>.delayed(Duration.zero);
      expect(await db.getMangaChapterStates(uid), isEmpty);
      expect(landed, isEmpty);
    });

    test('在库的文字书交给章状态仓标记仍是违约（ContractError）', () async {
      await db
          .into(db.epubBooks)
          .insert(
            EpubBooksCompanion.insert(
              bookKey: 'text',
              uid: const Value<String>('u-text'),
              title: 'T text',
              epubPath: 'book.epub',
              extractDir: StoredPath.external('/b/text'),
              chapterCount: 1,
              chaptersJson: '[]',
              importedAt: 1,
            ),
          );
      await expectLater(
        store.markChaptersRead(
          bookUid: 'u-text',
          chapterKeys: <String>['x'],
          read: true,
        ),
        throwsA(isA<ContractError>()),
      );
      await expectLater(
        store.adoptChapters(
          bookUid: 'u-text',
          writes: <MangaChapterStateWrite>[
            (
              chapterKey: 'x',
              lastPage: 1,
              pageCount: null,
              readAt: null,
              clearRead: false,
            ),
          ],
        ),
        throwsA(isA<ContractError>()),
      );
    });

    test('作品页给单章作品标已读 / 未读：经书级进度仓（位置不动、它的会话收到落地）', () async {
      final String uid = await _insertManga(db, key: 'vol', chaptered: false);
      const String ch = 'peer-vol';
      final ReaderProgressStore positions = ReaderProgressStore(db);
      await positions.commit(
        LocalProgressWrite(
          bookUid: uid,
          sectionIndex: 4,
          normCharOffset: 0,
          charAnchor: const ReaderCharAnchor.exact(0),
        ),
      );
      final List<ReaderPosition> landed = <ReaderPosition>[];
      final StreamSubscription<ReaderProgressLanding> sub = positions.landings
          .listen((ReaderProgressLanding l) => landed.add(l.position));
      addTearDown(sub.cancel);

      await store.markChaptersRead(
        bookUid: uid,
        chapterKeys: <String>[ch, 'not-this-book'],
        read: true,
      );
      await Future<void>.delayed(Duration.zero);
      MangaChapterProgress state = (await store.chapter(
        bookUid: uid,
        chapterKey: ch,
      ))!;
      expect(state.page, 4);
      expect(state.readAt, isNotNull);
      expect(landed.map((ReaderPosition p) => p.sectionIndex), <int>[4]);
      expect(
        await store.chapter(bookUid: uid, chapterKey: 'not-this-book'),
        isNull,
      );

      await store.markChaptersRead(
        bookUid: uid,
        chapterKeys: <String>[ch],
        read: false,
      );
      await Future<void>.delayed(Duration.zero);
      state = (await store.chapter(bookUid: uid, chapterKey: ch))!;
      expect(state.page, 4);
      expect(state.readAt, isNull);
      expect(landed, hasLength(2));
    });

    test('作品页给章节式作品标已读：写章状态并广播给开着的那一章', () async {
      final String uid = await _insertManga(db, key: 'series', chaptered: true);
      const String ch = '/chapter/1';
      final List<MangaChapterProgress> seen = <MangaChapterProgress>[];
      final MangaChapterSession session = store.openChapterSession(
        bookUid: uid,
        chapterKey: ch,
        opened: null,
        fractionOf: _paged,
        onExternalLanding: seen.add,
      );
      addTearDown(session.close);
      await store.markChaptersRead(
        bookUid: uid,
        chapterKeys: <String>[ch, '/chapter/2'],
        read: true,
      );
      await Future<void>.delayed(Duration.zero);
      expect(seen, hasLength(1));
      expect(seen.single.readAt, isNotNull);
      // 没翻过的会话（停在章首）在关书 flush 时不撤掉这次标记的戳。
      expect(
        await session.commit(page: 0, fraction: 0),
        isA<MangaChapterAligned>(),
      );
    });
  });
}
