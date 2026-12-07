/// 互联章级漫画进度（拍板 design-ic-manga-chapter-progress）：按章 LWW 判定、wire 编解码、host 合并。
library;

import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/local_library_host_service.dart';
import 'package:fushi_engine/sync/manga_chapter_progress_sync.dart';
import 'package:fushi_engine/sync/register/register_semantics.dart';
import 'package:test/test.dart';
import '../support/host_test_assembly.dart';

const int _now = 1800000000000;

RemoteMangaChapterState _s({
  int page = 0,
  int fraction = -1,
  int? pages,
  int? readAt,
  required int at,
  int? viewedAt,
}) => RemoteMangaChapterState(
  lastPage: page,
  lastFraction: fraction,
  pageCount: pages,
  readAt: readAt,
  updatedAtMs: at,
  viewedAt: viewedAt,
);

void main() {
  group('MangaChapterRegister（registerLwwReplaces）', () {
    test('本端没有这一章 → 收下', () {
      expect(
        registerLwwReplaces(
          kMangaChapterRegister,
          current: null,
          incoming: _s(page: 3, at: 1),
          nowMs: _now,
        ),
        isTrue,
      );
    });

    test('较新者胜，较旧者不盖', () {
      final RemoteMangaChapterState older = _s(page: 9, at: _now - 2000);
      final RemoteMangaChapterState newer = _s(page: 2, at: _now - 1000);
      expect(
        registerLwwReplaces(
          kMangaChapterRegister,
          current: older,
          incoming: newer,
          nowMs: _now,
        ),
        isTrue,
      );
      expect(
        registerLwwReplaces(
          kMangaChapterRegister,
          current: newer,
          incoming: older,
          nowMs: _now,
        ),
        isFalse,
      );
    });

    test('标为未读（readAt 置空、戳更新）盖掉旧的已读', () {
      expect(
        registerLwwReplaces(
          kMangaChapterRegister,
          current: _s(
            page: 20,
            pages: 21,
            readAt: _now - 5000,
            at: _now - 5000,
          ),
          incoming: _s(page: 20, pages: 21, at: _now - 10),
          nowMs: _now,
        ),
        isTrue,
      );
    });

    test('同戳不同内容：两个方向结论互斥（不会来回推），完全相同则都不写', () {
      final RemoteMangaChapterState a = _s(page: 4, at: _now - 100);
      final RemoteMangaChapterState b = _s(page: 4, readAt: 1, at: _now - 100);
      final bool ab = registerLwwReplaces(
        kMangaChapterRegister,
        current: a,
        incoming: b,
        nowMs: _now,
      );
      final bool ba = registerLwwReplaces(
        kMangaChapterRegister,
        current: b,
        incoming: a,
        nowMs: _now,
      );
      expect(ab, isNot(ba));
      expect(ab, isTrue, reason: '同戳时已读者胜');
      expect(
        registerLwwReplaces(
          kMangaChapterRegister,
          current: a,
          incoming: a,
          nowMs: _now,
        ),
        isFalse,
      );
    });

    test('超出未来余量的毒戳按 0 比较：持有毒戳的一端落败', () {
      final RemoteMangaChapterState poisoned = _s(
        page: 99,
        at: _now + kSyncFutureStampToleranceMs + 86400000,
      );
      final RemoteMangaChapterState sane = _s(page: 5, at: _now - 1000);
      expect(
        registerLwwReplaces(
          kMangaChapterRegister,
          current: sane,
          incoming: poisoned,
          nowMs: _now,
        ),
        isFalse,
      );
      expect(
        registerLwwReplaces(
          kMangaChapterRegister,
          current: poisoned,
          incoming: sane,
          nowMs: _now,
        ),
        isTrue,
      );
      expect(
        registerWithCappedStamp(
          kMangaChapterRegister,
          poisoned,
          nowMs: _now,
        ).updatedAtMs,
        _now + kSyncFutureStampToleranceMs,
      );
      // 阅读时刻同样截：毒戳不能把书永远钉在最近阅读最前面。
      final RemoteMangaChapterState capped = cappedMangaChapterState(
        _s(at: _now, viewedAt: _now + kSyncFutureStampToleranceMs + 86400000),
        nowMs: _now,
      );
      expect(capped.updatedAtMs, _now);
      expect(capped.viewedAt, _now + kSyncFutureStampToleranceMs);
      expect(cappedMangaChapterState(_s(at: 5), nowMs: _now).viewedAt, isNull);
    });
  });

  test('planRegisterMapLww（章级）：逐章分到 pull / push，相同的两边都不出现', () {
    final RegisterMapLwwPlan<RemoteMangaChapterState> plan = planRegisterMapLww(
      kMangaChapterRegister,
      local: <String, RemoteMangaChapterState>{
        'c1': _s(page: 1, at: 100),
        'c2': _s(page: 7, at: 300),
        'c4': _s(page: 2, at: 50),
      },
      remote: <String, RemoteMangaChapterState>{
        'c1': _s(page: 6, at: 200),
        'c2': _s(page: 3, at: 250),
        'c3': _s(page: 9, readAt: 400, at: 400),
        'c4': _s(page: 2, at: 50),
      },
      nowMs: _now,
    );
    expect(plan.pull.keys.toSet(), <String>{'c1', 'c3'});
    expect(plan.push.keys.toSet(), <String>{'c2'});
    expect(plan.pull['c1'], _s(page: 6, at: 200));
  });

  test('wire 编解码往返；缺 updatedAt 整份拒收', () {
    final Map<String, RemoteMangaChapterState> states =
        <String, RemoteMangaChapterState>{
          'https://src/ch/1': _s(page: 3, fraction: 250, pages: 20, at: 9),
          '第2話': _s(page: 19, pages: 20, readAt: 8, at: 10, viewedAt: 10),
        };
    expect(decodeMangaChapterStates(encodeMangaChapterStates(states)), states);
    // 旧版对端不带 viewedAt：照收，阅读时刻为 null（落地时不抹掉本机的）。
    expect(
      decodeMangaChapterStates(<String, Object?>{
        'states': <String, Object?>{
          'c': <String, Object?>{'lastPage': 1, 'updatedAt': 3},
        },
      })['c']!.viewedAt,
      isNull,
    );
    expect(
      () => decodeMangaChapterStates(<String, Object?>{
        'states': <String, Object?>{
          'c': <String, Object?>{'lastPage': 1},
        },
      }),
      throwsFormatException,
    );
  });

  group('LocalLibraryHostService 章级进度', () {
    late FushiDatabase db;
    late Directory root;
    late LocalLibraryHostService svc;

    setUp(() async {
      root = Directory.systemTemp.createTempSync('host_manga_chapters');
      db = FushiDatabase.forTesting(NativeDatabase.memory());
      svc = partialLibraryHost(
        database: () => db,
        dictionaryResourceRoot: root,
        refreshDictionaryCache: () async {},
        runExclusive: (Future<void> Function() body) => body(),
      );
      await db.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: 'mihon-series',
          title: 'Series',
          epubPath: '',
          extractDir: rootRegistry.toStored('/tmp/mihon-series'),
          chapterCount: 0,
          chaptersJson: '[]',
          importedAt: 1,
          format: const Value<String>('manga'),
          // 章节式在线漫画（BookProgressShape.of → MangaChapteredProgress）：章状态只有
          // 章节式作品才经 MangaProgressStore.landWhere 落，没有描述符的漫画是本地单卷。
          sourceMetadata: Value<String?>(
            jsonEncode(<String, Object?>{
              'type': 'hibiki-online-manga',
              'version': 3,
              'runtime': 'mihon',
              'extensionPackage': 'pkg',
              'sourceId': 'src',
              'series': <String, Object?>{'key': '/series', 'title': 'Series'},
              'chapters': <Object?>[
                <String, Object?>{'key': 'c1', 'name': '1'},
                <String, Object?>{'key': 'c2', 'name': '2'},
              ],
            }),
          ),
        ),
      );
      await db.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: 'novel',
          title: 'Novel',
          epubPath: '/tmp/novel.epub',
          extractDir: rootRegistry.toStored('/tmp/novel'),
          chapterCount: 1,
          chaptersJson: '["c"]',
          importedAt: 1,
        ),
      );
    });

    tearDown(() async {
      await db.close();
      root.deleteSync(recursive: true);
    });

    test('不在库 / 不是漫画 → null（端点 404，不写孤儿行）', () async {
      expect(await svc.manga.readMangaChapterProgress('missing'), isNull);
      expect(await svc.manga.readMangaChapterProgress('novel'), isNull);
      expect(
        await svc.manga.mergeMangaChapterProgress(
          'missing',
          <String, RemoteMangaChapterState>{'c': _s(at: 1)},
        ),
        isNull,
      );
    });

    test('按章 LWW 合并，updatedAt 逐字保留，回合并后的全部章', () async {
      final int now = DateTime.now().millisecondsSinceEpoch;
      expect(await svc.manga.readMangaChapterProgress('mihon-series'), isEmpty);
      await svc.manga.mergeMangaChapterProgress(
        'mihon-series',
        <String, RemoteMangaChapterState>{
          'c1': _s(page: 4, at: now - 3000),
          'c2': _s(page: 10, pages: 11, readAt: now - 2000, at: now - 2000),
        },
      );
      final Map<String, RemoteMangaChapterState>? merged = await svc.manga
          .mergeMangaChapterProgress(
            'mihon-series',
            <String, RemoteMangaChapterState>{
              // 更旧：不盖。
              'c1': _s(page: 1, at: now - 9000),
              // 更新的「标为未读」：盖掉已读。
              'c2': _s(page: 10, pages: 11, at: now - 100),
            },
          );
      expect(merged, <String, RemoteMangaChapterState>{
        'c1': _s(page: 4, at: now - 3000),
        'c2': _s(page: 10, pages: 11, at: now - 100),
      });
      final MangaChapterStateRow row = (await db.getMangaChapterState(
        bookUid: (await db.getEpubBook('mihon-series'))!.uid,
        chapterKey: 'c2',
      ))!;
      expect(row.readAt, isNull);
      expect(row.updatedAt, now - 100);
    });

    test('对端阅读时刻与本端取大落地，不参与 LWW', () async {
      final int now = DateTime.now().millisecondsSinceEpoch;
      final String uid = (await db.getEpubBook('mihon-series'))!.uid;
      await svc.manga.mergeMangaChapterProgress(
        'mihon-series',
        <String, RemoteMangaChapterState>{
          'c1': _s(page: 4, at: now - 3000, viewedAt: now - 3000),
        },
      );
      // 对端在 Kavita 对账里刷新了这一章（更新，但没有更晚的阅读）：阅读时刻留本端的。
      await svc.manga.mergeMangaChapterProgress(
        'mihon-series',
        <String, RemoteMangaChapterState>{
          'c1': _s(page: 6, at: now - 1000, viewedAt: now - 5000),
        },
      );
      MangaChapterStateRow row = (await db.getMangaChapterState(
        bookUid: uid,
        chapterKey: 'c1',
      ))!;
      expect(row.lastPage, 6);
      expect(row.viewedAt, now - 3000);
      // 对端看过这一章：阅读时刻跟上。
      await svc.manga.mergeMangaChapterProgress(
        'mihon-series',
        <String, RemoteMangaChapterState>{
          'c1': _s(page: 7, at: now - 500, viewedAt: now - 500),
        },
      );
      row = (await db.getMangaChapterState(bookUid: uid, chapterKey: 'c1'))!;
      expect(row.viewedAt, now - 500);
      expect((await db.getBookLastReadAt())[uid], now - 500);
    });
  });
}
