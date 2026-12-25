// 回归（PR #2565 审查）：Kavita EPUB 的缓存 / 下载两态曾经只是一个标记——缓存副本
// 从不清理（`cachedBookKeys()` 没有调用方），「移除下载」只把标记翻回去、文件与书架
// 条目都还在。这里钉住真正的两态：缓存有上限按最近使用淘汰、可一键清理；移除下载
// 真删本地书；删之前未同步的进度先推，推不出去就保留。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart'
    show ApplyInterceptor, QueryExecutor, QueryInterceptor, Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/kavita/kavita_book_binding.dart';
import 'package:fushi/src/media/kavita/kavita_book_service.dart';
import 'package:fushi/src/media/kavita/kavita_epub_sync.dart';
import 'package:fushi/src/media/kavita/kavita_open_books.dart';
import 'package:fushi/src/media/kavita/kavita_progress_resolver.dart';
import 'package:fushi/src/media/kavita/kavita_progress_sync.dart';
import 'package:fushi/src/media/kavita/kavita_reachability.dart';
import 'package:fushi/src/media/kavita/kavita_server_config.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/kavita/kavita_api.dart';
import 'package:fushi_engine/media/kavita/kavita_models.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../../helpers/kavita_progress_dto.dart';

const int _now = 1000000;

KavitaBookBinding _binding(
  int chapterId, {
  bool cachedOnly = true,
  int? lastOpenedAt,
  int? lastPushedPage,
  int? lastPushedAt,
}) => KavitaBookBinding(
  serverConfigId: 'srv',
  seriesId: 477,
  volumeId: 4146,
  chapterId: chapterId,
  libraryId: 5,
  cachedOnly: cachedOnly,
  lastOpenedAt: lastOpenedAt,
  lastPushedPage: lastPushedPage,
  lastPushedAt: lastPushedAt,
);

/// 假 Kavita：记录推上来的页号；[offline] 时除鉴权外一律断网。
class _Server {
  _Server({
    this.offline = false,
    this.serverPage = 0,
    this.serverModifiedAt,
    this.infoPages,
  });

  /// `Reader/chapter-info` 报的页数；null = 答了但给不出（0 页）。
  int? infoPages;
  int infoStatus = 200;

  bool offline;
  int serverPage;
  int? serverModifiedAt;
  final List<int> pushedPages = <int>[];

  /// 非 null 时推进度请求先完成 [pushStarted]，再等它放行（模拟推送卡在网络上）。
  Completer<void>? gate;
  final Completer<void> pushStarted = Completer<void>();

  /// 同一台服务器始终是同一个协议层实例（生产里由 `KavitaApiRegistry` 保证）。
  KavitaApi api() => _api ??= _newApi();
  KavitaApi? _api;

  KavitaApi _newApi() => KavitaApi(
    serverUrl: 'https://kavita.example.com',
    apiKey: 'K',
    client: MockClient((http.Request r) async {
      if (r.url.path == '/api/Plugin/authenticate') {
        return http.Response('{"token":"jwt"}', 200);
      }
      if (offline) throw http.ClientException('offline');
      if (r.url.path == '/api/Reader/get-progress') {
        return http.Response(
          jsonEncode(
            kavitaProgressDto(
              chapterId: 1,
              pageNum: serverPage,
              modifiedAt: switch (serverModifiedAt) {
                final int at => DateTime.fromMillisecondsSinceEpoch(
                  at,
                  isUtc: true,
                ),
                null => null,
              },
            ),
          ),
          200,
        );
      }
      if (r.url.path == '/api/Reader/chapter-info') {
        return http.Response(
          jsonEncode(<String, Object?>{'pages': infoPages ?? 0}),
          infoStatus,
        );
      }
      if (r.url.path == '/api/Reader/progress') {
        if (!pushStarted.isCompleted) pushStarted.complete();
        final Completer<void>? g = gate;
        if (g != null) await g.future;
        serverPage =
            (jsonDecode(r.body) as Map<String, Object?>)['pageNum']! as int;
        serverModifiedAt = 600000;
        pushedPages.add(serverPage);
      }
      return http.Response('', 200);
    }),
  );
}

/// 数 SELECT：全书架 Kavita 扫描（`LIKE` 标记）与总查询数（HBK-AUDIT-041）。
class _SelectCounter extends QueryInterceptor {
  int selects = 0;
  int shelfScans = 0;

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    selects++;
    if (statement.contains('LIKE')) shelfScans++;
    return super.runSelect(executor, statement, args);
  }
}

void main() {
  late FushiDatabase db;
  late Directory tmp;
  late List<String> deleted;
  late int compactions;

  setUp(() {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    tmp = Directory.systemTemp.createTempSync('kavita_book_cache_');
    deleted = <String>[];
    compactions = 0;
  });
  tearDown(() async {
    await db.close();
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  /// 删书桩：真删 DB 行（与删书原语同一个事务入口），并记下删了谁。
  Future<bool> deleteBook(String bookKey) async {
    deleted.add(bookKey);
    return await db.deleteEpubBook(bookKey) > 0;
  }

  KavitaBookService service({
    _Server? server,
    int cacheLimit = kKavitaCachedBookLimit,
    Duration pushTimeout = const Duration(seconds: 2),
    void Function()? onApi,
  }) => KavitaBookService(
    db: db,
    tempRoot: tmp,
    deleteBook: deleteBook,
    hasCustomization: (String _) => false,
    compactDatabase: () async => compactions++,
    apiFor: server == null
        ? null
        : (String _) {
            onApi?.call();
            return server.api();
          },
    cacheLimit: cacheLimit,
    pushTimeout: pushTimeout,
    nowMs: () => _now,
  );

  Future<EpubBookRow> insertBook(
    String key,
    KavitaBookBinding binding, {
    int? localSection,
    int importedAt = 0,
  }) async {
    await db.insertEpubBook(
      EpubBooksCompanion.insert(
        bookKey: key,
        title: key,
        epubPath: '/x/$key.epub',
        extractDir: rootRegistry.toStored('/x/$key'),
        chapterCount: 12,
        chaptersJson: '["c"]',
        importedAt: importedAt,
        sourceMetadata: Value<String?>(binding.encode()),
      ),
    );
    final EpubBookRow row = (await db.getEpubBook(key))!;
    if (localSection != null) {
      await db.upsertReaderPosition(
        ReaderPositionsCompanion(
          bookUid: Value(row.uid),
          sectionIndex: Value(localSection),
          normCharOffset: const Value(0),
          updatedAt: const Value(10),
        ),
      );
    }
    return row;
  }

  /// 经 Kavita 页「阅读」已在本地的一章（只走查找 + 记使用，不下载）。
  Future<String> openExisting(KavitaBookService svc, int chapterId) =>
      svc.openOrImport(
        serverConfigId: 'srv',
        api: _Server().api(),
        series: const KavitaSeries(
          id: 477,
          name: 'n',
          libraryId: 5,
          format: KavitaFormat.epub,
          pages: 12,
          pagesRead: 0,
        ),
        chapter: KavitaChapter.fromJson(<String, Object?>{
          'id': chapterId,
          'volumeId': 4146,
          'pages': 12,
        }),
      );

  // 回归（合并 0bca48cbb6 审查）：删书原语连带删书签 / 单书 CSS / 有声书配对等
  // 只在本机的用户数据；自动淘汰曾在用户打开第 9 本时把它们静默删掉。
  group('user data is never auto-evicted', () {
    Future<void> addBookmark(EpubBookRow row) => db
        .into(db.bookmarks)
        .insert(
          BookmarksCompanion.insert(
            bookUid: row.uid,
            sectionIndex: 1,
            normCharOffset: 0,
            label: 'mark',
            createdAt: 1,
          ),
        );

    test('copies with bookmarks / custom css / audiobook are kept and do not '
        'count toward the limit', () async {
      final EpubBookRow marked = await insertBook(
        'Marked',
        _binding(1, lastOpenedAt: 1),
      );
      await addBookmark(marked);
      final EpubBookRow styled = await insertBook(
        'Styled',
        _binding(2, lastOpenedAt: 2),
      );
      await db
          .into(db.bookCustomCss)
          .insert(
            BookCustomCssCompanion.insert(
              bookUid: styled.uid,
              relativePath: 'style.css',
              updatedAt: 1,
              content: const Value('p{}'),
            ),
          );
      await insertBook('Narrated', _binding(3, lastOpenedAt: 3));
      await db
          .into(db.audiobooks)
          .insert(
            AudiobooksCompanion.insert(
              bookKey: 'Narrated',
              alignmentFormat: 'srt',
              alignmentPath: rootRegistry.toStored('/x/a.srt'),
            ),
          );
      await insertBook('Plain1', _binding(4, lastOpenedAt: 4));
      await insertBook('Plain2', _binding(5, lastOpenedAt: 5));

      final KavitaCacheCleanup result = await service(
        cacheLimit: 1,
      ).trimCache();
      expect(deleted, <String>['Plain1'], reason: '只淘汰没有用户数据的缓存副本');
      expect(result.removed, 1);
      for (final String key in <String>['Marked', 'Styled', 'Narrated']) {
        expect(await db.getEpubBook(key), isNotNull, reason: key);
      }
      expect(
        await (db.select(
          db.bookmarks,
        )..where((t) => t.bookUid.equals(marked.uid))).get(),
        hasLength(1),
        reason: '书签不能随自动淘汰消失',
      );
      expect(await service().cachedBookKeys(), <String>['Plain2']);
    });

    test('clearCache leaves copies with user data alone', () async {
      final EpubBookRow marked = await insertBook('Marked', _binding(1));
      await addBookmark(marked);
      await insertBook('Plain', _binding(2));
      final KavitaCacheCleanup result = await service().clearCache();
      expect(result.removed, 1);
      expect(deleted, <String>['Plain']);
      expect(await db.getEpubBook('Marked'), isNotNull);
    });
  });

  // 回归（合并 0bca48cbb6 审查）：淘汰在锁内拍一次快照后逐本删，每本推进度最长等
  // 8 秒；期间用户打开 / 下载的书仍按旧快照被删。
  group('eviction vs. concurrent open / pin', () {
    Future<_Server> blockedVictim() async {
      final _Server server = _Server()..gate = Completer<void>();
      // Victim 有未同步进度（本地第 7 章，基线第 2 章）→ 删前要推，推送被卡住。
      await insertBook(
        'Victim',
        _binding(1, lastOpenedAt: 1, lastPushedPage: 2),
        localSection: 7,
      );
      await insertBook('Newer', _binding(2, lastOpenedAt: 500));
      return server;
    }

    KavitaBookService slowService(_Server server) => service(
      server: server,
      cacheLimit: 1,
      pushTimeout: const Duration(seconds: 30),
    );

    test('a copy opened while its progress is pushed is not deleted', () async {
      final _Server server = await blockedVictim();
      final KavitaBookService svc = slowService(server);
      final Future<KavitaCacheCleanup> trimming = svc.trimCache();
      await server.pushStarted.future;
      // 淘汰卡在推 Victim 的进度上；用户此时经 Kavita 页打开 Victim。
      expect(await openExisting(svc, 1), 'Victim');
      server.gate!.complete();
      await trimming;
      expect(await db.getEpubBook('Victim'), isNotNull, reason: '正在打开的书不能被删');
      expect(deleted, <String>['Newer'], reason: '按最新使用重新排位，删的是另一本');
    });

    test('a copy pinned while its progress is pushed is not deleted', () async {
      final _Server server = await blockedVictim();
      final KavitaBookService svc = slowService(server);
      final Future<KavitaCacheCleanup> trimming = svc.trimCache();
      await server.pushStarted.future;
      expect(await svc.pin('Victim'), isTrue);
      server.gate!.complete();
      final KavitaCacheCleanup result = await trimming;
      expect(await db.getEpubBook('Victim'), isNotNull, reason: '已下载的书不能被删');
      expect((await svc.bindings.bindingFor('Victim'))!.cachedOnly, isFalse);
      expect(result.removed, 0);
      expect(deleted, isEmpty);
    });

    test('正开着的书不推也不删', () async {
      final _Server server = _Server();
      await insertBook(
        'Victim',
        _binding(1, lastPushedPage: 2),
        localSection: 7,
      );
      // 停在基线上、没有要推的书，开着时同样不能删。
      await insertBook('Idle', _binding(2));
      for (final String key in <String>['Victim', 'Idle']) {
        KavitaOpenBooks.opened(key);
        addTearDown(() => KavitaOpenBooks.closed(key));
      }
      final KavitaCacheCleanup result = await service(
        server: server,
      ).clearCache();
      expect(server.pushedPages, isEmpty);
      expect(deleted, isEmpty);
      expect(result.keptUnsynced, 2);
    });

    test('推进度途中才打开的书不删', () async {
      final _Server server = await blockedVictim();
      final Future<KavitaCacheCleanup> trimming = slowService(
        server,
      ).trimCache();
      await server.pushStarted.future;
      KavitaOpenBooks.opened('Victim');
      addTearDown(() => KavitaOpenBooks.closed('Victim'));
      server.gate!.complete();
      await trimming;
      expect(deleted, isNot(contains('Victim')));
    });

    test('清理刚查完就打开的书：清理不抢写入，阅读中的翻页照常上传', () async {
      final _Server server = _Server();
      await insertBook(
        'Victim',
        _binding(1, lastPushedPage: 2),
        localSection: 7,
      );
      late final KavitaProgressSync reading;
      await service(
        server: server,
        onApi: () {
          KavitaOpenBooks.opened('Victim');
          addTearDown(() => KavitaOpenBooks.closed('Victim'));
          reading = KavitaProgressSync(
            api: server.api(),
            target: const KavitaProgressTarget(
              seriesId: 477,
              volumeId: 4146,
              chapterId: 1,
              libraryId: 5,
              totalPages: 12,
            ),
            ownership: KavitaProgressSync.takeOwnership(server.api(), 1),
          );
        },
      ).clearCache();
      addTearDown(reading.dispose);
      reading.reportPage(9);
      expect(await reading.flush(), isTrue);
      expect(server.pushedPages, <int>[9]);
      expect(deleted, isEmpty);
    });

    test('opening another copy is not blocked by a slow push', () async {
      final _Server server = await blockedVictim();
      final KavitaBookService svc = slowService(server);
      final Future<KavitaCacheCleanup> trimming = svc.trimCache();
      await server.pushStarted.future;
      // 推送仍卡着（gate 未放行）时打开别的书照样立即返回。
      expect(await openExisting(svc, 2), 'Newer');
      server.gate!.complete();
      await trimming;
    });

    // HBK-AUDIT-041 的候选快照：淘汰进行中别的书被固定，可清理集合少了一本，开头拍的
    // 快照已过时；必须按最新状态重排，不能照旧快照多删一本。
    test(
      'pinning a kept copy mid-trim re-plans; no extra copy is evicted',
      () async {
        final _Server server = _Server()..gate = Completer<void>();
        // 排位（新 → 旧）：Keep 600、Newer 500、Victim 10（阅读位置时间）、Mid 5。
        await insertBook(
          'Victim',
          _binding(1, lastOpenedAt: 1, lastPushedPage: 2),
          localSection: 7,
        );
        await insertBook('Newer', _binding(2, lastOpenedAt: 500));
        await insertBook('Mid', _binding(3, lastOpenedAt: 5));
        await insertBook('Keep', _binding(4, lastOpenedAt: 600));
        final KavitaBookService svc = service(
          server: server,
          cacheLimit: 2,
          pushTimeout: const Duration(seconds: 30),
        );
        final Future<KavitaCacheCleanup> trimming = svc.trimCache();
        await server.pushStarted.future;
        // 快照里该删 Victim 与 Mid；Victim 推进度时用户把 Newer 固定成下载。
        expect(await svc.pin('Newer'), isTrue);
        server.gate!.complete();
        final KavitaCacheCleanup result = await trimming;
        expect(deleted, <String>['Victim']);
        expect(result.removed, 1);
        expect(
          await db.getEpubBook('Mid'),
          isNotNull,
          reason: '固定 Newer 后缓存副本只剩 Keep / Mid，不超限，Mid 不该再删',
        );
      },
    );
  });

  group('trimCache', () {
    test(
      'keeps the most recently used cached copies, evicts the rest',
      () async {
        for (int i = 1; i <= 5; i++) {
          await insertBook('C$i', _binding(i, lastOpenedAt: i * 100));
        }
        await insertBook('Pinned', _binding(99, cachedOnly: false));
        final KavitaCacheCleanup result = await service(
          cacheLimit: 2,
        ).trimCache();
        expect(result.removed, 3);
        expect(deleted.toSet(), <String>{'C1', 'C2', 'C3'});
        expect(
          compactions,
          1,
          reason: 'BUG-4996：淘汰 3 本只回收一次数据库空间（以前每本一次整库 VACUUM）',
        );
        expect(
          await service().cachedBookKeys(),
          unorderedEquals(<String>['C4', 'C5']),
        );
        expect(
          await db.getEpubBook('Pinned'),
          isNotNull,
          reason: '显式下载的副本不计入上限、也不被淘汰',
        );
      },
    );

    test('the just-opened copy is never evicted even if oldest', () async {
      await insertBook('Old', _binding(1, lastOpenedAt: 1));
      await insertBook('Mid', _binding(2, lastOpenedAt: 200));
      await insertBook('New', _binding(3, lastOpenedAt: 300));
      await service(cacheLimit: 2).trimCache(keep: 'Old');
      expect(deleted, <String>['Mid']);
    });

    test('reading position recency counts as use', () async {
      await insertBook('A', _binding(1, lastOpenedAt: 5));
      // B 打开得更早，但最近读过（位置更新于 10 > 5）。
      await insertBook('B', _binding(2, lastOpenedAt: 1), localSection: 0);
      await service(cacheLimit: 1).trimCache();
      expect(deleted, <String>['A']);
    });

    test('under the limit nothing is touched', () async {
      await insertBook('C1', _binding(1));
      final KavitaCacheCleanup result = await service().trimCache();
      expect(result.removed, 0);
      expect(deleted, isEmpty);
      expect(compactions, 0, reason: '没删书不回收');
    });

    test('opening an existing copy stamps lastOpenedAt', () async {
      await insertBook('Have', _binding(43011, lastOpenedAt: 1));
      final String key = await service().openOrImport(
        serverConfigId: 'srv',
        api: _Server().api(),
        series: const KavitaSeries(
          id: 477,
          name: 'n',
          libraryId: 5,
          format: KavitaFormat.epub,
          pages: 12,
          pagesRead: 0,
        ),
        chapter: KavitaChapter.fromJson(<String, Object?>{
          'id': 43011,
          'volumeId': 4146,
          'pages': 12,
        }),
      );
      expect(key, 'Have');
      expect((await service().bindings.bindingFor('Have'))!.lastOpenedAt, _now);
    });
  });

  // HBK-AUDIT-041：淘汰循环以前每删一本都在「选目标」与「锁内复核」各扫一次整个
  // Kavita 书架，并逐本查阅读位置与 6 张用户数据表——清 M 本、N 本缓存时约 O(M·N)
  // 次查询。现在只拍一次候选快照（批量查询，查询数与书数无关），逐本只复核目标自己。
  group('HBK-AUDIT-041 eviction query cost', () {
    Future<_SelectCounter> countingDb() async {
      await db.close();
      final _SelectCounter counter = _SelectCounter();
      db = FushiDatabase.forTesting(
        NativeDatabase.memory().interceptWith(counter),
      );
      return counter;
    }

    Future<({int selects, int shelfScans})> trimCost(int cached) async {
      final _SelectCounter counter = await countingDb();
      for (int i = 1; i <= cached; i++) {
        await insertBook('C$i', _binding(i, lastOpenedAt: i));
      }
      counter
        ..selects = 0
        ..shelfScans = 0;
      final KavitaCacheCleanup result = await service(
        cacheLimit: 2,
      ).trimCache();
      final ({int selects, int shelfScans}) cost = (
        selects: counter.selects,
        shelfScans: counter.shelfScans,
      );
      expect(result.removed, cached - 2);
      expect(
        await service().cachedBookKeys(),
        unorderedEquals(<String>['C${cached - 1}', 'C$cached']),
      );
      return cost;
    }

    test('one shelf snapshot per trim; per-victim work is constant', () async {
      final ({int selects, int shelfScans}) small = await trimCost(10);
      final ({int selects, int shelfScans}) large = await trimCost(40);
      // ignore: avoid_print
      print('HBK-AUDIT-041 trim cost: 10 books $small, 40 books $large');
      expect(large.shelfScans, 1, reason: '整个淘汰只扫一次书架');
      expect(small.shelfScans, 1);
      // 多淘汰 30 本，查询增量必须与「多删的本数」线性相称（每本只复核自己：推进度
      // 前读位置、锁内重读行与位置、6 张用户数据表、删书桩），而不是 O(M·N)——旧实现
      // 每本要把整个书架连同每本的位置与 6 张表各查两遍。
      final double perVictim = (large.selects - small.selects) / 30;
      expect(perVictim, lessThanOrEqualTo(16), reason: '每多淘汰一本的查询数是常数');
    });
  });

  group('clearCache', () {
    test('removes every cached copy and leaves downloads alone', () async {
      await insertBook('C1', _binding(1));
      await insertBook('C2', _binding(2, lastPushedPage: 4), localSection: 4);
      await insertBook('D', _binding(3, cachedOnly: false));
      final KavitaCacheCleanup result = await service().clearCache();
      expect(result.removed, 2);
      expect(deleted.toSet(), <String>{'C1', 'C2'});
      expect(compactions, 1, reason: 'BUG-4996：一键清理整轮只回收一次');
      expect(await db.getEpubBook('D'), isNotNull);
    });

    test(
      'unsynced progress without a reachable server is kept, not lost',
      () async {
        await insertBook('C1', _binding(1, lastPushedPage: 2), localSection: 7);
        final KavitaCacheCleanup offline = await service(
          server: _Server(offline: true),
        ).clearCache();
        expect(offline.removed, 0);
        expect(offline.keptUnsynced, 1);
        final KavitaCacheCleanup noServer = await service().clearCache();
        expect(noServer.keptUnsynced, 1);
        expect(deleted, isEmpty);
        expect(await db.getEpubBook('C1'), isNotNull);
      },
    );

    test(
      'unsynced progress is pushed first, then the copy is removed',
      () async {
        final _Server server = _Server();
        await insertBook('C1', _binding(1, lastPushedPage: 2), localSection: 7);
        final KavitaCacheCleanup result = await service(
          server: server,
        ).clearCache();
        expect(server.pushedPages, <int>[7]);
        expect(result.removed, 1);
        expect(deleted, <String>['C1']);
      },
    );

    test('冲突（两侧都离开了上次一致的那一章）：不推也不删，计进保留数', () async {
      // 上次同步在 100；服务器 500 时被别处推进到第 9 章，本地停在第 7 章。
      final _Server server = _Server(serverPage: 9, serverModifiedAt: 500000);
      await insertBook(
        'C1',
        _binding(1, lastPushedPage: 2, lastPushedAt: 100),
        localSection: 7,
      );
      final KavitaCacheCleanup result = await service(
        server: server,
      ).clearCache();
      expect(server.pushedPages, isEmpty, reason: '不覆盖更新的服务器进度');
      expect(result.removed, 0);
      expect(result.keptUnsynced, 1);
      expect(deleted, isEmpty, reason: '删掉等于替用户选了服务器那份');
    });
  });

  test('服务器在上次同步后两分钟内被推进：有页级基线就不看时钟，清理不把本地页推上去', () async {
    final _Server server = _Server(serverPage: 9, serverModifiedAt: 60 * 1000);
    await insertBook(
      'C1',
      _binding(1, lastPushedPage: 2, lastPushedAt: 100),
      localSection: 7,
    );
    final KavitaCacheCleanup result = await service(
      server: server,
    ).clearCache();
    expect(server.pushedPages, isEmpty);
    expect(result.keptUnsynced, 1);
    expect(deleted, isEmpty);
  });

  group('无法确认本地没有独有进度：保留', () {
    test('自动淘汰遇到冲突的书也不删', () async {
      final _Server server = _Server(serverPage: 9, serverModifiedAt: 500000);
      await insertBook(
        'C1',
        _binding(1, lastPushedPage: 2, lastPushedAt: 100, lastOpenedAt: 1),
        localSection: 7,
      );
      await insertBook('C2', _binding(2, lastOpenedAt: 500));
      final KavitaCacheCleanup result = await service(
        server: server,
        cacheLimit: 1,
      ).trimCache();
      expect(result.keptUnsynced, 1);
      expect(deleted, isEmpty);
    });

    test('移除下载遇到冲突：降回缓存副本', () async {
      final _Server server = _Server(serverPage: 9, serverModifiedAt: 500000);
      await insertBook(
        'D',
        _binding(3, cachedOnly: false, lastPushedPage: 2, lastPushedAt: 100),
        localSection: 7,
      );
      expect(
        await service(server: server).removeDownload('D'),
        KavitaLocalRemoval.keptUnsynced,
      );
      expect(deleted, isEmpty);
      expect((await service().bindings.bindingFor('D'))!.cachedOnly, isTrue);
    });

    test('从没对过账、服务器已有别的进度：不推也不删', () async {
      final _Server server = _Server(serverPage: 9, serverModifiedAt: 500000);
      await insertBook('C1', _binding(1), localSection: 7);
      final KavitaCacheCleanup result = await service(
        server: server,
      ).clearCache();
      expect(server.pushedPages, isEmpty);
      expect(result.keptUnsynced, 1);
      expect(deleted, isEmpty);
    });

    for (final KavitaSyncAction answer in <KavitaSyncAction>[
      KavitaSyncAction.pushLocal,
      KavitaSyncAction.adoptServer,
    ]) {
      test('旧记录（有同步时刻、没有一致的页）：先保留；打开时问，选 ${answer.name} 后就能清', () async {
        // 旧版本给没裁决的冲突记下了同步时刻：按时刻看两侧都「没动过」。
        final _Server server = _Server(serverPage: 9, serverModifiedAt: 10);
        final EpubBookRow row = await insertBook(
          'C1',
          _binding(1, lastPushedAt: 1000),
          localSection: 7,
        );
        final KavitaCacheCleanup before = await service(
          server: server,
        ).clearCache();
        expect(server.pushedPages, isEmpty);
        expect(before.keptUnsynced, 1);
        expect(deleted, isEmpty);

        bool asked = false;
        final KavitaEpubSyncSession session =
            (await KavitaEpubSyncSession.attach(
              db: db,
              row: row,
              servers: <KavitaServerConfig>[
                KavitaServerConfig(
                  id: 'srv',
                  name: 'n',
                  serverUrl: Uri.parse('https://kavita.example.com'),
                  apiKey: 'K',
                ),
              ],
              apiFor: (KavitaServerConfig _) => server.api(),
              promptConflict: (KavitaProgress _, ReaderPositionRow? _) async {
                asked = true;
                return answer;
              },
              reachability: KavitaReachability(),
              nowMs: () => _now,
            ))!;
        await session.close();
        await pumpEventQueue();
        expect(asked, isTrue);
        final KavitaCacheCleanup after = await service(
          server: server,
        ).clearCache();
        expect(after.removed, 1);
        expect(deleted, <String>['C1']);
      });
    }

    test('旧记录但两侧其实停在同一章：服务器已包含，照常清', () async {
      final _Server server = _Server(serverPage: 7, serverModifiedAt: 10);
      await insertBook('C1', _binding(1, lastPushedAt: 1000), localSection: 7);
      expect((await service(server: server).clearCache()).removed, 1);
    });
  });

  test('读完后标过已读（服务器页 = 总页数）再重读：不是分叉，推上去就能清', () async {
    final _Server server = _Server(
      serverPage: 12,
      serverModifiedAt: 500000,
      infoPages: 12,
    );
    await insertBook(
      'C1',
      _binding(1, lastPushedPage: 11, lastPushedAt: 100),
      localSection: 3,
    );
    final KavitaCacheCleanup result = await service(
      server: server,
    ).clearCache();
    expect(server.pushedPages, <int>[3]);
    expect(result.removed, 1);
  });

  group('服务器章数与本机副本对不上', () {
    for (final int? modifiedAt in <int?>[null, 50]) {
      test('清理不推错位的章号，也不擅自删'
          '（服务器${modifiedAt == null ? '没有' : '有'}进度记录）', () async {
        final _Server server = _Server(
          serverPage: modifiedAt == null ? 0 : 2,
          serverModifiedAt: modifiedAt,
          infoPages: 13,
        );
        await insertBook(
          'C1',
          _binding(1, lastPushedPage: 2, lastPushedAt: 100),
          localSection: 7,
        );
        final KavitaCacheCleanup result = await service(
          server: server,
        ).clearCache();
        expect(server.pushedPages, isEmpty);
        expect(result.removed, 0);
        expect(result.keptUnsyncable, 1);
        expect(result.keptUnsynced, 0, reason: '打开这本书也同步不了，不能那样提示');
        expect(deleted, isEmpty);

        // 用户确认放弃这份进度：照样不推，删得掉。
        final KavitaCacheCleanup discarded = await service(
          server: server,
        ).discardUnsyncable(result.unsyncable);
        expect(server.pushedPages, isEmpty);
        expect(discarded.removed, 1);
        expect(deleted, <String>['C1']);
      });
    }

    test('确认后只处理弹框列出的那批：这期间才变得对不上的书不动', () async {
      final _Server server = _Server(infoPages: 13);
      await insertBook('C1', _binding(1, lastPushedPage: 2), localSection: 7);
      final KavitaCacheCleanup asked = await service(
        server: server,
      ).clearCache();
      expect(asked.unsyncable, <String>['C1']);
      await insertBook('C2', _binding(2, lastPushedPage: 2), localSection: 8);
      final KavitaCacheCleanup discarded = await service(
        server: server,
      ).discardUnsyncable(asked.unsyncable);
      expect(discarded.removed, 1);
      expect(deleted, <String>['C1']);
    });

    for (final int status in <int>[500, 404]) {
      test('章数没问到（$status）不等于未知：不推也不删', () async {
        final _Server server = _Server()..infoStatus = status;
        await insertBook('C1', _binding(1, lastPushedPage: 2), localSection: 7);
        final KavitaCacheCleanup result = await service(
          server: server,
        ).clearCache();
        expect(server.pushedPages, isEmpty);
        expect(result.keptUnsynced, 1);
        expect(deleted, isEmpty);
      });
    }

    test('移除下载：先原样留着，用户确认放弃进度后才删', () async {
      final _Server server = _Server(infoPages: 13);
      await insertBook(
        'D',
        _binding(3, cachedOnly: false, lastPushedPage: 2),
        localSection: 7,
      );
      expect(
        await service(server: server).removeDownload('D'),
        KavitaLocalRemoval.keptUnsyncable,
      );
      expect(deleted, isEmpty);
      expect((await service().bindings.bindingFor('D'))!.cachedOnly, isFalse);
      expect(
        await service(
          server: server,
        ).removeDownload('D', discardUnsyncable: true),
        KavitaLocalRemoval.removed,
      );
      expect(server.pushedPages, isEmpty);
    });

    test('确认放弃只对章数对不上的书生效：离线、分叉的照样保留', () async {
      await insertBook('C1', _binding(1, lastPushedPage: 2), localSection: 7);
      final KavitaCacheCleanup offline = await service(
        server: _Server(offline: true, infoPages: 13),
      ).discardUnsyncable(<String>['C1']);
      expect(offline.keptUnsynced, 1);
      final KavitaCacheCleanup diverged = await service(
        server: _Server(serverPage: 9, serverModifiedAt: 500000, infoPages: 12),
      ).discardUnsyncable(<String>['C1']);
      expect(diverged.keptUnsynced, 1);
      expect(deleted, isEmpty);
    });
  });

  group('removeDownload', () {
    test('really deletes the local book (not just flipping a flag)', () async {
      await insertBook('D', _binding(3, cachedOnly: false));
      final KavitaLocalRemoval outcome = await service().removeDownload('D');
      expect(outcome, KavitaLocalRemoval.removed);
      expect(deleted, <String>['D']);
      expect(compactions, 1);
      expect(await db.getEpubBook('D'), isNull);
    });

    test('unsynced and offline: kept, downgraded to a cached copy', () async {
      await insertBook(
        'D',
        _binding(3, cachedOnly: false, lastPushedPage: 1),
        localSection: 5,
      );
      final KavitaLocalRemoval outcome = await service(
        server: _Server(offline: true),
      ).removeDownload('D');
      expect(outcome, KavitaLocalRemoval.keptUnsynced);
      expect(deleted, isEmpty);
      expect((await service().bindings.bindingFor('D'))!.cachedOnly, isTrue);
    });

    // 回归：确认框曾只说「进度留在服务器」，书签等本机数据却随书删掉。
    test('hasLocalUserData reports what removal would delete', () async {
      final EpubBookRow marked = await insertBook(
        'Marked',
        _binding(1, cachedOnly: false),
      );
      await db
          .into(db.bookmarks)
          .insert(
            BookmarksCompanion.insert(
              bookUid: marked.uid,
              sectionIndex: 1,
              normCharOffset: 0,
              label: 'mark',
              createdAt: 1,
            ),
          );
      await insertBook('Bare', _binding(2, cachedOnly: false));

      expect(await service().hasLocalUserData('Marked'), isTrue);
      expect(await service().hasLocalUserData('Bare'), isFalse);
      expect(await service().hasLocalUserData('Missing'), isFalse);
    });

    test('non-Kavita books are refused', () async {
      await db.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: 'Plain',
          title: 'Plain',
          epubPath: '/x/p.epub',
          extractDir: rootRegistry.toStored('/x/p'),
          chapterCount: 1,
          chaptersJson: '["c"]',
          importedAt: 0,
        ),
      );
      expect(
        await service().removeDownload('Plain'),
        KavitaLocalRemoval.failed,
      );
      expect(await db.getEpubBook('Plain'), isNotNull);
    });
  });
}
