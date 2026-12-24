// 进度归属的不变量（PR #5796 复审）：用固定种子生成操作序列，断言
//
// 1. 别的设备写上去、本机没见过的进度，没经用户裁决不会被本机覆盖；
// 2. 本机独有的进度（服务器上没有、也不是两侧上次一致的那一页）不会被静默盖掉或删除。
//
// 判定由测试自己的账（[_Oracle]）做，不读实现里的任何基线。
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/kavita/kavita_book_binding.dart';
import 'package:fushi/src/media/kavita/kavita_book_service.dart';
import 'package:fushi/src/media/kavita/kavita_epub_sync.dart';
import 'package:fushi/src/media/kavita/kavita_manga_sync.dart';
import 'package:fushi/src/media/kavita/kavita_progress_refresher.dart';
import 'package:fushi/src/media/kavita/kavita_progress_resolver.dart';
import 'package:fushi/src/media/kavita/kavita_reachability.dart';
import 'package:fushi/src/media/kavita/kavita_server_config.dart';
import 'package:fushi/src/media/manga/kavita/kavita_library_adapter.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_entry.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/kavita/kavita_api.dart';
import 'package:fushi_engine/media/kavita/kavita_models.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

enum _Net { online, offline, losesReply }

/// 记账照上游 `ReaderService`：标已读 = 总页数，标未读 = 0，加页不动进度。
class _Kavita {
  _Kavita(this.pages);

  int pages;
  int raw = 0;
  int? modifiedAt;
  _Net net = _Net.online;

  /// 本机的写入落到服务器之前调用，参数是要写的原始页。
  void Function(int raw)? beforeDeviceWrite;

  /// 本机读到了服务器的进度。
  void Function()? deviceRead;

  /// 本机的写入落了、答复也送到了。
  void Function()? deviceWriteConfirmed;

  int _clock = DateTime.utc(2026, 12).millisecondsSinceEpoch;

  /// 换算成页下标（停在末页 = 总页数 - 1）。
  int get index => raw >= pages ? pages - 1 : raw;

  void write(int value) {
    raw = value;
    modifiedAt = _clock += 1000;
  }

  KavitaApi _api = _dead;
  static final KavitaApi _dead = KavitaApi(
    serverUrl: 'https://kavita.example.com',
    apiKey: 'K',
    client: MockClient((_) async => http.Response('', 500)),
  );
  KavitaApi get api => identical(_api, _dead) ? _api = _newApi() : _api;

  /// 应用重启：协议层实例换新，只在内存里的东西都没了。
  void restartApp() => _api = _dead;

  KavitaApi _newApi() => KavitaApi(
    serverUrl: 'https://kavita.example.com',
    apiKey: 'K',
    client: MockClient((http.Request r) async {
      if (net == _Net.offline) throw http.ClientException('offline');
      http.Response json(Object? body) => http.Response(jsonEncode(body), 200);
      switch (r.url.path) {
        case '/api/Plugin/authenticate':
          return json(<String, Object?>{'token': 'jwt'});
        case '/api/Reader/get-progress':
          deviceRead?.call();
          return json(<String, Object?>{
            'pageNum': raw,
            if (modifiedAt != null)
              'lastModifiedUtc': DateTime.fromMillisecondsSinceEpoch(
                modifiedAt!,
                isUtc: true,
              ).toIso8601String(),
          });
        case '/api/Reader/chapter-info':
          return json(<String, Object?>{
            'pages': pages,
            'seriesId': 42,
            'volumeId': 11,
            'libraryId': 1,
          });
        case '/api/Reader/progress':
          final Map<String, Object?> body =
              jsonDecode(r.body) as Map<String, Object?>;
          _deviceWrite(body['pageNum']! as int);
        case '/api/Reader/mark-multiple-read':
          _deviceWrite(pages);
        case '/api/Reader/mark-multiple-unread':
          _deviceWrite(0);
      }
      return http.Response('', 200);
    }),
  );

  void _deviceWrite(int value) {
    beforeDeviceWrite?.call(value);
    write(value);
    if (net == _Net.losesReply) throw http.ClientException('reply lost');
    deviceWriteConfirmed?.call();
  }
}

/// 测试自己的账。页一律是页下标。
class _Oracle {
  _Oracle(this.server) {
    server
      ..beforeDeviceWrite = _beforeDeviceWrite
      ..deviceRead = () {
        // 看到服务器与本机停在同一页：两侧一致。
        if (server.modifiedAt != null && server.index == local) {
          agreed = <int>{server.index};
          foreign = null;
        }
      }
      ..deviceWriteConfirmed = () {
        // 推完末页接着标已读是同一次读完：推的那一页与末页都算一致。
        agreed = <int>{if (server.raw == server.pages) ...agreed, server.index};
        foreign = null;
      };
  }

  final _Kavita server;
  final List<String> log = <String>[];

  /// 两侧上次一致的页（从没一致过 = 书首）。
  Set<int> agreed = <int>{0};

  /// 写入发生在 HTTP 桩里，抛出去会被实现当成推送失败吞掉：先记下，操作做完再报。
  String? _violation;

  void check() {
    if (_violation case final String v) fail('$v\n$this');
  }

  /// 本机此刻停着的页。
  int? local;

  /// 别的设备写上去、本机还没见过的原始页。
  int? foreign;

  /// 本会话里用户对着哪一页做过裁决（允许覆盖它）。
  int? ruled;

  /// 弹窗给看过、但没选就关掉的那一页：接着翻页才算裁决。
  int? dismissed;

  /// 用户在作品页亲手标已读 / 未读：就是裁决。
  bool marking = false;

  void _beforeDeviceWrite(int raw) {
    log.add('    device writes $raw over ${server.raw}/${server.pages}');
    // 同一页（停在末页接着标已读也是）：没有盖掉任何进度。
    final int page = raw >= server.pages ? server.pages - 1 : raw;
    if (marking) foreign = null; // 用户亲手标的，就是裁决。
    if (foreign == null || page == server.index) return;
    log.add('    ^ violation');
    _violation ??= '没问用户就盖掉了别的设备写的 $foreign（共 ${server.pages} 页）';
  }

  void foreignWrite(int raw) {
    server.write(raw);
    // 与一致页 / 刚裁决过的页同值的，不带新进度。
    foreign = agreed.contains(server.index) || raw == ruled ? null : raw;
  }

  void userRules() {
    ruled = server.raw;
    foreign = null;
  }

  void userTurned() {
    if (dismissed != null && dismissed == server.raw) userRules();
    dismissed = null;
  }

  /// 打开 / 对账之后：本地从 [before] 变成 [after]。
  void localReplaced(int? before, int? after, {required bool asked}) {
    local = after;
    if (after != before &&
        !asked &&
        before != null &&
        !agreed.contains(before)) {
      fail('没问用户就把本机独有的第 $before 页换成了 $after\n$this');
    }
    // 没变的不在这里认：两侧是否同页由本机读服务器那一刻（deviceRead）定。
    if (after != null && after != before && after == server.index) {
      agreed = <int>{after};
      foreign = null;
    }
  }

  void sessionEnded() => ruled = dismissed = null;

  @override
  String toString() => log.join('\n');
}

KavitaServerConfig _config() => KavitaServerConfig(
  id: 'srv',
  name: 'n',
  serverUrl: Uri.parse('https://kavita.example.com'),
  apiKey: 'K',
);

/// 一种书的接线：两种书走同一套操作。
abstract class _Device {
  _Device(this.server);

  final _Kavita server;
  KavitaReachability reach = KavitaReachability();
  bool get isOpen;
  Future<int?> local();
  Future<void> open(Future<KavitaSyncAction> Function() prompt);
  Future<void> turn(int page);
  Future<void> close();
  Future<void> mark({required bool read});

  /// 书不开着时的后台动作；返回本地副本是否还在。
  Future<bool> housekeep(Random random) async => true;
  int get localPages;
  void refreshList() {}
}

const String _uid = 'uid-manga';

class _Manga extends _Device {
  _Manga(super.server, this.db, this._pages) : _known = null;

  final FushiDatabase db;
  int _pages;
  int? _known;
  final InMemoryKavitaMangaSyncStampStore stamps =
      InMemoryKavitaMangaSyncStampStore();
  KavitaMangaSyncSession? session;

  static Future<_Manga> create(_Kavita server, FushiDatabase db) async {
    final _Manga device = _Manga(server, db, server.pages);
    await db.insertEpubBook(
      EpubBooksCompanion.insert(
        bookKey: 'kavita-series-42',
        uid: const Value<String>(_uid),
        title: 'Series',
        epubPath: '',
        extractDir: null,
        chapterCount: 1,
        chaptersJson: '[]',
        importedAt: 1,
        format: const Value<String>('manga'),
        sourceMetadata: Value<String?>(device._entry().encode()),
      ),
    );
    return device;
  }

  OnlineMangaLibraryEntry _entry() => OnlineMangaLibraryEntry(
    runtime: OnlineMangaRuntimeKind.kavita,
    extensionPackage: kKavitaMangaPackage,
    sourceId: 'srv',
    series: OnlineMangaSeries(
      key: '42',
      title: 'Series',
      raw: const <String, Object?>{'seriesId': 42, 'libraryId': 1},
    ),
    chapters: <OnlineMangaChapter>[
      OnlineMangaChapter(
        key: '201',
        name: 'c',
        raw: <String, Object?>{
          'chapterId': 201,
          'volumeId': 11,
          'pages': _pages,
        },
      ),
    ],
  );

  @override
  bool get isOpen => session != null;
  @override
  int get localPages => _pages;
  @override
  void refreshList() {
    _pages = server.pages;
    _known = server.index;
  }

  @override
  Future<int?> local() async => (await db.getMangaChapterState(
    bookUid: _uid,
    chapterKey: '201',
  ))?.lastPage;

  @override
  Future<void> open(Future<KavitaSyncAction> Function() prompt) async {
    final OnlineMangaLibraryEntry entry = _entry();
    session = await KavitaMangaSyncSession.attach(
      db: db,
      bookUid: _uid,
      entry: entry,
      chapter: entry.chapters.single,
      servers: <KavitaServerConfig>[_config()],
      apiFor: (_) => server.api,
      stamps: stamps,
      promptConflict: (_, _) => prompt(),
      reachability: reach,
      debounce: Duration.zero,
    );
    session!.onLateAdopt = (_) => true;
    await session!.lateReconcileDone;
  }

  @override
  Future<void> turn(int page) async {
    await db.saveMangaChapterState(
      bookUid: _uid,
      chapterKey: '201',
      lastPage: page,
      pageCount: _pages,
    );
    session!.onPageSaved('201', page);
  }

  @override
  Future<void> close() async {
    await session!.close();
    session = null;
  }

  @override
  Future<void> mark({required bool read}) async {
    bool confirmed = true;
    try {
      read
          ? await server.api.markChaptersRead(
              seriesId: 42,
              chapterIds: <int>[201],
            )
          : await server.api.markChaptersUnread(
              seriesId: 42,
              chapterIds: <int>[201],
            );
    } on Object {
      confirmed = false;
    }
    await alignKavitaMangaChapterMark(
      db: db,
      stamps: stamps,
      bookUid: _uid,
      chapterKey: '201',
      read: read,
      totalPages: _pages,
      serverConfirmed: confirmed,
      knownServerPage: _known,
    );
  }
}

class _Epub extends _Device {
  _Epub(super.server, this.db, this.tmp);

  final FushiDatabase db;
  final Directory tmp;
  KavitaEpubSyncSession? session;
  int _clock = 1;

  static Future<_Epub> create(
    _Kavita server,
    FushiDatabase db,
    Directory tmp,
  ) async {
    await db.insertEpubBook(
      EpubBooksCompanion.insert(
        bookKey: 'Book',
        title: 'Book',
        epubPath: '/x/Book.epub',
        extractDir: rootRegistry.toStored('/x/Book'),
        chapterCount: server.pages,
        chaptersJson: '["c"]',
        importedAt: 0,
        sourceMetadata: Value<String?>(
          const KavitaBookBinding(
            serverConfigId: 'srv',
            seriesId: 1,
            volumeId: 1,
            chapterId: 9,
            libraryId: 1,
            cachedOnly: true,
          ).encode(),
        ),
      ),
    );
    return _Epub(server, db, tmp);
  }

  Future<EpubBookRow> _row() async => (await db.getEpubBook('Book'))!;

  @override
  bool get isOpen => session != null;
  @override
  int get localPages => server.pages;

  @override
  Future<int?> local() async =>
      (await db.getReaderPosition((await _row()).uid))?.sectionIndex;

  @override
  Future<void> open(Future<KavitaSyncAction> Function() prompt) async {
    session = await KavitaEpubSyncSession.attach(
      db: db,
      row: await _row(),
      servers: <KavitaServerConfig>[_config()],
      apiFor: (_) => server.api,
      promptConflict: (_, _) => prompt(),
      reachability: reach,
      debounce: Duration.zero,
    );
  }

  @override
  Future<void> turn(int page) async {
    await db.upsertReaderPosition(
      ReaderPositionsCompanion(
        bookUid: Value<String>((await _row()).uid),
        sectionIndex: Value<int>(page),
        normCharOffset: const Value<int>(0),
        updatedAt: Value<int>(DateTime.now().millisecondsSinceEpoch + _clock++),
      ),
    );
    session!.onPositionSaved(page);
  }

  @override
  Future<void> close() async {
    await session!.close();
    session = null;
  }

  KavitaBookService _service() => KavitaBookService(
    db: db,
    tempRoot: tmp,
    deleteBook: (String key) async => await db.deleteEpubBook(key) > 0,
    hasCustomization: (String _) => false,
    compactDatabase: () async => 0,
    apiFor: (String _) => server.api,
  );

  @override
  Future<void> mark({required bool read}) async {
    try {
      read
          ? await server.api.markChaptersRead(seriesId: 1, chapterIds: <int>[9])
          : await server.api.markChaptersUnread(
              seriesId: 1,
              chapterIds: <int>[9],
            );
      await _service().alignLocalWithServerMark(
        serverConfigId: 'srv',
        chapterId: 9,
        read: read,
        totalPages: server.pages,
      );
    } on Object {
      return; // 系列页上标失败：本地不动。
    }
  }

  @override
  Future<bool> housekeep(Random random) async {
    if (random.nextInt(4) != 0) {
      await KavitaProgressRefresher().refresh(
        db: db,
        servers: <KavitaServerConfig>[_config()],
        apiFor: (_) => server.api,
        force: true,
      );
      return true;
    }
    await _service().clearCache();
    return await db.getEpubBook('Book') != null;
  }
}

Future<void> _run(_Device device, Random random, {required bool grows}) async {
  final _Kavita server = device.server;
  final _Oracle oracle = _Oracle(server);
  Future<void> idle() => pumpEventQueue(times: 30);

  for (int step = 0; step < 40; step++) {
    oracle.check();
    final int op = random.nextInt(100);
    if (op < 14) {
      server.net = _Net.values[random.nextInt(_Net.values.length)];
      oracle.log.add('net ${server.net.name}');
    } else if (op < 32) {
      // 偏向少数几页：同值相撞才是难的情形。
      final int raw = random.nextBool()
          ? <int>[0, 2, 3, device.localPages, server.pages][random.nextInt(5)]
          : random.nextInt(server.pages + 1);
      oracle.log.add('other device -> $raw/${server.pages}');
      oracle.foreignWrite(raw);
    } else if (op < 36 && grows) {
      if (server.pages < 14) server.pages += 2;
      oracle.log.add('server grows to ${server.pages}');
    } else if (device.isOpen && op < 72) {
      final int page = random.nextBool()
          ? <int>[2, 3, device.localPages - 1][random.nextInt(3)]
          : random.nextInt(device.localPages);
      if (page == await device.local()) continue;
      oracle.log.add('turn $page');
      oracle.userTurned();
      oracle.local = page;
      await device.turn(page);
      await idle();
      if (server.net == _Net.online && server.index == page) {
        oracle.localReplaced(page, page, asked: false);
      }
    } else if (device.isOpen) {
      oracle.log.add('close');
      await device.close();
      await idle();
      oracle.sessionEnded();
      if (random.nextInt(4) == 0) {
        oracle.log.add('restart');
        server.restartApp();
        device.reach = KavitaReachability();
      }
    } else if (op < 76) {
      final int? before = await device.local();
      bool asked = false;
      final int answer = random.nextInt(4);
      oracle.log.add('open (local $before, answer $answer)');
      await device.open(() async {
        asked = true;
        oracle.log.add('    asked about ${server.raw}/${server.pages}');
        switch (answer) {
          case 0:
            oracle.userRules();
            return KavitaSyncAction.adoptServer;
          case 1:
            oracle.userRules();
            return KavitaSyncAction.pushLocal;
          case 2:
            oracle.dismissed = server.raw;
            return KavitaSyncAction.none;
          default:
            throw StateError('dialog failed');
        }
      });
      await idle();
      oracle.localReplaced(before, await device.local(), asked: asked);
    } else if (op < 82) {
      final bool read = random.nextBool();
      oracle.log.add('user marks ${read ? 'read' : 'unread'}');
      oracle.marking = true;
      await device.mark(read: read);
      oracle.marking = false;
      oracle.local = await device.local();
      if (server.net == _Net.online) {
        // 服务器加过页时标已读的两侧末页不同，都是这次标记的结果。
        oracle.agreed = <int>{server.index, ?oracle.local};
        oracle.foreign = null;
      }
    } else if (op < 86) {
      oracle.log.add('list refreshed');
      device.refreshList();
    } else {
      oracle.log.add('housekeeping');
      final int? before = await device.local();
      final bool kept = await device.housekeep(random);
      await idle();
      if (!kept) {
        oracle.check();
        if (before != null &&
            !oracle.agreed.contains(before) &&
            before != server.index) {
          fail('本机独有的第 $before 页随缓存一起删了\n$oracle');
        }
        return;
      }
      oracle.localReplaced(before, await device.local(), asked: false);
    }
  }
  if (device.isOpen) await device.close();
  await idle();
  oracle.check();
}

void main() {
  const int seeds = 200;

  Future<void> sweep(
    Future<void> Function(FushiDatabase db, Random random) body,
  ) async {
    final List<String> broken = <String>[];
    for (int seed = 0; seed < seeds; seed++) {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      try {
        await body(db, Random(seed));
      } on TestFailure catch (e) {
        broken.add('seed $seed: ${e.message}');
      } finally {
        await db.close();
      }
    }
    expect(
      broken.length,
      0,
      reason:
          '${broken.length}/$seeds 条序列破坏不变量，最短的一条：\n${broken.isEmpty ? '' : (broken..sort((String a, String b) => a.length.compareTo(b.length))).first}',
    );
  }

  test('漫画：任意操作序列都不静默丢任何一侧的进度', () async {
    await sweep((FushiDatabase db, Random random) async {
      final _Manga device = await _Manga.create(_Kavita(6), db);
      await _run(device, random, grows: true);
    });
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('EPUB：任意操作序列（含后台对账、清理）都不静默丢任何一侧的进度', () async {
    final Directory tmp = Directory.systemTemp.createTempSync('kavita_inv_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    await sweep((FushiDatabase db, Random random) async {
      final _Epub device = await _Epub.create(_Kavita(6), db, tmp);
      await _run(device, random, grows: false);
    });
  }, timeout: const Timeout(Duration(minutes: 3)));

  group('复审给出的具体序列', () {
    late FushiDatabase db;
    setUp(() => db = FushiDatabase.forTesting(NativeDatabase.memory()));
    tearDown(() => db.close());

    test('断网时推送失败过的页，别的设备真读到了：重开要问，不能当成本机写的', () async {
      final _Kavita server = _Kavita(40)..write(5);
      final _Manga device = await _Manga.create(server, db);
      Future<KavitaSyncAction> none() async => KavitaSyncAction.none;
      await device.open(none);
      await pumpEventQueue();
      server.net = _Net.offline;
      for (final int page in <int>[18, 30, 10]) {
        await device.turn(page);
        await pumpEventQueue();
      }
      await device.close();
      server
        ..net = _Net.online
        ..write(18);
      device.reach = KavitaReachability();
      bool asked = false;
      await device.open(() async {
        asked = true;
        return KavitaSyncAction.none;
      });
      await pumpEventQueue();
      await device.close();
      expect(server.raw, 18);
      expect(asked, isTrue);
    });

    for (final int other in <int>[22, 20]) {
      test('服务器加到 25 页、别的设备读到第 $other 页，本机描述符还是 20 页：要问', () async {
        final _Kavita server = _Kavita(20);
        final _Manga device = await _Manga.create(server, db);
        await device.open(() async => KavitaSyncAction.none);
        await device.turn(19);
        await pumpEventQueue();
        await device.close();
        expect(server.raw, 20, reason: '读完已标已读');
        // 离线重读到第 10 页。
        server.net = _Net.offline;
        await device.open(() async => KavitaSyncAction.none);
        await device.turn(10);
        await pumpEventQueue();
        await device.close();
        server
          ..pages = 25
          ..net = _Net.online
          ..write(other);
        device.reach = KavitaReachability();
        bool asked = false;
        await device.open(() async {
          asked = true;
          return KavitaSyncAction.none;
        });
        await pumpEventQueue();
        await device.close();
        expect(server.raw, other);
        expect(asked, isTrue);
      });
    }
  });
}
