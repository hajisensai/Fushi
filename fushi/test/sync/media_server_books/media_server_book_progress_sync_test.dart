// 书类进度同步引擎（假服务器 + 内存库）：单侧动取那一侧、两侧都动取较新、断网后补传
// 最新位置、不倒退、播放中不拉、旧服务器只拉、登出休眠、条目缺失不影响别的书。
import 'dart:io' show SocketException;

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/media_server_books/media_server_book_link.dart';
import 'package:fushi/src/sync/media_server_books/media_server_book_position.dart';
import 'package:fushi/src/sync/media_server_books/media_server_book_progress_sync.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';

const int _t0 = 1700000000000;

class _Server implements MediaServerBookGateway {
  final Map<String, MediaServerBookState> states =
      <String, MediaServerBookState>{};
  final List<MediaServerBookWrite> writes = <MediaServerBookWrite>[];
  List<RemoteAudioTrack>? tracks = const <RemoteAudioTrack>[];
  bool offline = false;
  bool signInRevoked = false;
  bool readOnly = false;
  int reads = 0;
  int requests = 0;

  /// 在写请求发出前插一脚（模拟判定之后本机又读了几页）。
  Future<void> Function()? beforeRead;

  void put(String id, int ticks, int at, {bool played = false}) =>
      states[id] = MediaServerBookState(
        itemId: id,
        ticks: ticks,
        played: played,
        playedAtMs: at,
      );

  void _net() {
    requests++;
    if (offline) throw const SocketException('offline');
    if (signInRevoked) throw const MediaServerSignInRejected('401');
  }

  @override
  Future<Map<String, MediaServerBookState>> readStates(List<String> ids) async {
    _net();
    reads++;
    return <String, MediaServerBookState>{
      for (final String id in ids) id: ?states[id],
    };
  }

  @override
  Future<MediaServerBookState> write(MediaServerBookWrite write) async {
    _net();
    if (readOnly) throw const MediaServerProgressWriteUnsupported();
    writes.add(write);
    final MediaServerBookState old = states[write.itemId]!;
    return states[write.itemId] = MediaServerBookState(
      itemId: write.itemId,
      ticks: write.ticks,
      played: old.played || write.markPlayed,
      playedAtMs: write.playedAtMs ?? old.playedAtMs,
    );
  }

  @override
  Future<List<RemoteAudioTrack>?> audioTracks(String itemId) async {
    _net();
    return tracks;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FushiDatabase db;
  late _Server server;
  late MediaServerBookProgressSync sync;
  late MediaServerBookLinkRepository links;
  late List<Object> errors;
  bool signedIn = true;
  bool playing = false;
  late List<(String, int)> seeks;
  int now = _t0;

  MediaServerBookProgressSync newSync() => MediaServerBookProgressSync(
    db: db,
    gatewayFor: (MediaServerBookLink link) => signedIn ? server : null,
    isPlaying: (String key) => playing,
    seekPlaying: (String key, int ms) async {
      seeks.add((key, ms));
      return playing;
    },
    onError: (Object e, StackTrace s) => errors.add(e),
    nowMs: () => now,
  );

  setUp(() {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    server = _Server();
    links = MediaServerBookLinkRepository(db);
    errors = <Object>[];
    signedIn = true;
    playing = false;
    seeks = <(String, int)>[];
    now = _t0;
    sync = newSync();
  });
  tearDown(() => db.close());

  Future<String> addBook(
    String key, {
    String format = 'manga',
    int count = 100,
    String chapters = '[]',
    MediaServerPositionUnit unit = MediaServerPositionUnit.page,
  }) async {
    await db.insertEpubBook(
      EpubBooksCompanion.insert(
        bookKey: key,
        title: key,
        epubPath: '/$key',
        extractDir: rootRegistry.toStored('/$key'),
        chapterCount: count,
        chaptersJson: chapters,
        importedAt: 1,
        format: Value<String>(format),
      ),
    );
    final String uid = (await db.resolveEpubBookUid(key))!;
    await links.claim(
      MediaServerBookLink(
        host: MediaServerLinkHost.book,
        hostUid: uid,
        provider: MediaServerBookLink.providerJellyfin,
        accountId: 'acc',
        itemId: 'item-$key',
        unit: unit,
        createdAt: 1,
      ),
      accountAvailable: (_) => true,
    );
    server.put('item-$key', 0, 0);
    return uid;
  }

  Future<void> read(String uid, int page, int at) =>
      ReaderProgressStore(db).commit(
        LocalProgressWrite(
          bookUid: uid,
          sectionIndex: page,
          normCharOffset: 0,
          charAnchor: const ReaderCharAnchor.exact(0),
          atMs: at,
        ),
      );

  Future<int?> pageOf(String uid) async =>
      (await db.getBookPosition(uid))?.sectionIndex;

  /// 绕过进度仓直接改库里那一行（单卷漫画的位置是它那一章的状态）：恢复备份 / 重置的样子。
  Future<void> rewriteRow(
    String uid, {
    required int page,
    required int at,
    int fraction = 0,
  }) async {
    final int rows =
        await (db.update(
          db.mangaChapterStates,
        )..where(($MangaChapterStatesTable t) => t.bookUid.equals(uid))).write(
          MangaChapterStatesCompanion(
            lastPage: Value<int>(page),
            lastFraction: Value<int>(fraction),
            updatedAt: Value<int>(at),
          ),
        );
    expect(rows, 1);
  }

  Future<MediaServerBookSyncReport> cycle() => sync.reconcile();

  group('页式书', () {
    test('只有本机读过 → 推上去；再来一轮什么都不写', () async {
      final String uid = await addBook('m');
      await read(uid, 12, _t0 - 5000);
      expect(await sync.dirtyKeys(), <String>{'epub:$uid'});
      expect((await cycle()).pushed, 1);
      expect(server.states['item-m']!.ticks, 12 * 10000);
      expect(await sync.dirtyKeys(), isEmpty);
      final int reads = server.reads;
      expect((await cycle()).pushed, 0);
      expect(server.writes, hasLength(1));
      expect(server.reads, reads + 1, reason: '没动的书不再单独请求');
    });

    test('只有服务器读过 → 拉下来', () async {
      final String uid = await addBook('m');
      server.put('item-m', 40 * 10000, _t0 - 1000);
      expect((await cycle()).adopted, 1);
      expect(await pageOf(uid), 40);
      expect((await cycle()).pushed, 0, reason: '拉下来的不再推回去');
    });

    test('对齐之后服务器翻页（时刻不变）→ 认得出来，往回翻也照拉', () async {
      final String uid = await addBook('m');
      await read(uid, 12, _t0 - 5000);
      await cycle();
      final int at = server.states['item-m']!.playedAtMs;
      server.put('item-m', 5 * 10000, at);
      expect((await cycle()).adopted, 1);
      expect(await pageOf(uid), 5);
    });

    test('两侧都动过 → 取较新的一方，两个方向都验', () async {
      final String uid = await addBook('m');
      await read(uid, 12, _t0 - 9000);
      await cycle();
      await read(uid, 20, _t0 - 5000);
      server.put('item-m', 30 * 10000, _t0 - 2000);
      expect((await cycle()).adopted, 1);
      expect(await pageOf(uid), 30);

      await read(uid, 33, _t0 - 500);
      server.put('item-m', 31 * 10000, _t0 - 1500);
      expect((await cycle()).pushed, 1);
      expect(server.states['item-m']!.ticks, 33 * 10000);
      expect(await pageOf(uid), 33);
    });

    test('断网期间读的：待推状态跨重启仍在，恢复后只补传最新位置', () async {
      final String uid = await addBook('m');
      server.offline = true;
      await read(uid, 3, _t0 - 5000);
      expect((await cycle()).pending, isTrue);
      await read(uid, 9, _t0 - 4000);
      expect((await cycle()).pending, isTrue);
      expect(errors, isNotEmpty);

      sync = newSync();
      server.offline = false;
      expect(await sync.dirtyKeys(), <String>{'epub:$uid'});
      expect((await cycle()).pushed, 1);
      expect(server.writes.map((MediaServerBookWrite w) => w.ticks), <int>[
        9 * 10000,
      ]);
    });

    test('服务器没有位置时绝不清掉本机的', () async {
      final String uid = await addBook('m');
      await read(uid, 12, _t0 - 5000);
      await cycle();
      server.put('item-m', 0, _t0 - 100);
      await cycle();
      expect(await pageOf(uid), 12);
    });

    test('读到最后一页 → 标已读', () async {
      final String uid = await addBook('m', count: 10);
      await read(uid, 9, _t0 - 5000);
      await cycle();
      expect(server.states['item-m']!.played, isTrue);
    });

    Future<DateTime?> completedAt(String key) async =>
        (await db.getEpubBook(key))?.completedAt;

    test('服务器上「标为已播放」→ 只补读完标记，位置留在原处，也不把旧位置推回去', () async {
      final String uid = await addBook('m');
      await read(uid, 41, _t0 - 5000);
      await cycle();
      server.writes.clear();
      server.put('item-m', 0, _t0 - 10, played: true);
      await cycle();
      expect(await pageOf(uid), 41);
      expect(await completedAt('m'), isNotNull);
      expect(server.writes, isEmpty);
      // 本机取消读完标记之后，服务器那边没再动过就不再标回来。
      await db.setEpubBookCompleted('m', null);
      await cycle();
      expect(await completedAt('m'), isNull);
      // 接着读（重读）照常推。
      now = _t0 + 60000;
      await read(uid, 42, _t0 + 1000);
      expect((await cycle()).pushed, 1);
      expect(server.states['item-m']!.ticks, 42 * 10000);
      expect(await pageOf(uid), 42);
    });

    test('没读过的书在服务器上已读 → 只标读完，本机仍没有位置', () async {
      final String uid = await addBook('m', count: 10);
      server.put('item-m', 0, _t0 - 10, played: true);
      await cycle();
      expect(await pageOf(uid), isNull);
      expect(await completedAt('m'), isNotNull);
      expect(server.writes, isEmpty);
    });

    test('标记之后本机才读的是重读 → 位置照常推，不标读完', () async {
      final String uid = await addBook('m');
      server.put('item-m', 0, _t0 - 90000, played: true);
      await read(uid, 41, _t0 - 10);
      expect((await cycle()).pushed, 1);
      expect(await pageOf(uid), 41);
      expect(await completedAt('m'), isNull);
    });

    test('从没对过、本机停在开头（开书时服务器没答上来）→ 一律采用服务器的位置', () async {
      final String uid = await addBook('m');
      server.put('item-m', 60 * 10000, _t0 - 9000);
      await read(uid, 0, _t0 - 10);
      final MediaServerBookSyncReport report = await cycle();
      expect(server.writes, isEmpty, reason: '不能把服务器的 60 页清成开头');
      expect(report.adopted, 1);
      expect(await pageOf(uid), 60);
    });

    test('从没对过、断网读到比服务器远 → 推上去，服务器的旧位置不盖本机的', () async {
      final String uid = await addBook('m');
      server.put('item-m', 10 * 10000, _t0 - 90000);
      await read(uid, 50, _t0 - 10);
      expect((await cycle()).pushed, 1);
      expect(await pageOf(uid), 50);
      expect(server.states['item-m']!.ticks, 50 * 10000);
    });

    test('对过之后用户翻回开头 → 照常推', () async {
      final String uid = await addBook('m');
      server.put('item-m', 60 * 10000, _t0 - 9000);
      await cycle();
      await read(uid, 0, _t0 - 10);
      expect((await cycle()).pushed, 1);
      expect(await pageOf(uid), 0);
    });

    test('恢复了旧备份（本机的戳比上次对齐还旧）→ 基线作废，不把旧位置推上去', () async {
      final String uid = await addBook('m');
      await read(uid, 60, _t0 - 5000);
      await cycle();
      await rewriteRow(uid, page: 41, at: _t0 - 90000);
      expect(await pageOf(uid), 41);
      await cycle();
      expect(server.states['item-m']!.ticks, 60 * 10000);
      expect(await pageOf(uid), 60);
    });

    test('恢复的备份里这本书还没读过 → 服务器的位置取回来', () async {
      final String uid = await addBook('m');
      await read(uid, 60, _t0 - 5000);
      await cycle();
      await (db.delete(
        db.mangaChapterStates,
      )..where(($MangaChapterStatesTable t) => t.bookUid.equals(uid))).go();
      expect(await pageOf(uid), isNull);
      await cycle();
      expect(await pageOf(uid), 60);
    });

    test('本机重置成未读 → 照常推开头，不把服务器的旧位置捡回来', () async {
      final String uid = await addBook('m');
      await read(uid, 60, _t0 - 5000);
      await cycle();
      await rewriteRow(uid, page: 0, fraction: -1, at: _t0 - 10);
      await cycle();
      expect(await pageOf(uid), 0);
      expect(
        server.states['item-m']!.ticks,
        lessThan(10000),
        reason: '还在第一页（0 会被服务器当成没读过）',
      );
    });

    test('写回的时刻晚于服务器原有的那条', () async {
      final String uid = await addBook('m');
      server.put('item-m', 10000, _t0 - 1000);
      await cycle();
      await read(uid, 7, _t0 - 900);
      await cycle();
      expect(server.writes.single.playedAtMs, greaterThan(_t0 - 1000));
    });
  });

  test('EPUB：服务器比例落到对应的章', () async {
    final String uid = await addBook(
      'e',
      format: 'epub',
      count: 2,
      chapters: '[{"characters":1000},{"characters":3000}]',
      unit: MediaServerPositionUnit.fraction,
    );
    server.put('item-e', 5000000, _t0 - 10);
    await cycle();
    final BookPosition at = (await db.getBookPosition(uid))!;
    expect(at.sectionIndex, 1);
    expect(at.normCharOffset, closeTo(3333, 2));
  });

  test('旧服务器不收进度 → 只拉不推，不反复重试', () async {
    final String uid = await addBook('m');
    server.readOnly = true;
    await read(uid, 12, _t0 - 5000);
    final MediaServerBookSyncReport first = await cycle();
    expect(first.pushed, 0);
    expect(first.pending, isFalse);
    expect(await sync.dirtyKeys(), isEmpty);
    server.put('item-m', 50 * 10000, _t0 - 100);
    expect((await cycle()).adopted, 1);
    expect(await pageOf(uid), 50);
  });

  test('登出 → 休眠；同一账号重登 → 补传；条目没了不拖住别的书', () async {
    final String uid = await addBook('m');
    final String gone = await addBook('gone');
    server.states.remove('item-gone');
    signedIn = false;
    await read(uid, 12, _t0 - 5000);
    await read(gone, 3, _t0 - 5000);
    expect(await sync.dirtyKeys(), isEmpty);
    expect((await cycle()).pushed, 0);
    signedIn = true;
    final MediaServerBookSyncReport report = await cycle();
    expect(report.pushed, 1);
    expect(report.pending, isFalse);
    expect(await sync.dirtyKeys(), isEmpty, reason: '缺的那条不反复报');
  });

  test('登录凭据被拒 → 只报一次，停到接口实例换掉（重新登录）再补传', () async {
    final String uid = await addBook('m');
    await read(uid, 12, _t0 - 5000);
    server.signInRevoked = true;
    final MediaServerBookSyncReport first = await cycle();
    expect(first.signInRejected, <String>['acc']);
    expect(first.pending, isFalse, reason: '再试多少次都一样');
    final int requests = server.requests;
    expect((await cycle()).signInRejected, isEmpty);
    expect(await sync.dirtyKeys(), isEmpty);
    expect((server.requests, errors.length), (requests, 1));

    server = _Server()..states.addAll(server.states);
    expect(await sync.dirtyKeys(), <String>{'epub:$uid'});
    expect((await cycle()).pushed, 1);
    expect(server.states['item-m']!.ticks, 12 * 10000);
  });

  test('条目在服务器上找不到了 → 报一次书名，重启后不再报；回来了接着同步', () async {
    final String uid = await addBook('m');
    await read(uid, 12, _t0 - 5000);
    await cycle();
    final MediaServerBookState held = server.states.remove('item-m')!;
    expect((await cycle()).goneTitles, <String>['m']);
    expect((await cycle()).goneTitles, isEmpty);
    sync = newSync();
    expect((await cycle()).goneTitles, isEmpty);

    await read(uid, 20, _t0 - 1000);
    server.states['item-m'] = held;
    expect((await cycle()).pushed, 1);
    expect(server.states['item-m']!.ticks, 20 * 10000);
    server.states.remove('item-m');
    expect((await cycle()).goneTitles, <String>['m'], reason: '又没了是新的一次');
  });

  group('有声书', () {
    const List<RemoteAudioTrack> tracks = <RemoteAudioTrack>[
      RemoteAudioTrack(ino: 't1', startOffsetMs: 0, durationMs: 60000),
      RemoteAudioTrack(ino: 't2', startOffsetMs: 60000, durationMs: 90000),
    ];

    Future<String> addAudiobook() async {
      final SrtBook book = SrtBook()
        ..uid = 'srt1'
        ..title = 'A'
        ..srtPath = '/a.srt'
        ..importedAt = 1
        ..bookKey = 'body';
      await SrtBookRepository(db).save(book);
      await links.claim(
        const MediaServerBookLink(
          host: MediaServerLinkHost.audiobook,
          hostUid: 'srt1',
          provider: MediaServerBookLink.providerJellyfin,
          accountId: 'acc',
          itemId: 'folder',
          unit: MediaServerPositionUnit.audio,
          createdAt: 1,
        ),
        accountAvailable: (_) => true,
      );
      server
        ..tracks = tracks
        ..put('t1', 0, 0)
        ..put('t2', 0, 0);
      return SrtBookRepository(db).stateKeyOf('srt1');
    }

    test('问一次音轨表并记住；推到所在的那个文件，拉回整本时间轴', () async {
      final String key = await addAudiobook();
      final AudiobookStateStore store = AudiobookStateStore(db);
      await store.recordLocalPosition(key, 70000);
      now = DateTime.now().millisecondsSinceEpoch + 1000;
      expect((await cycle()).pushed, 1);
      expect(server.states['t2']!.ticks, 10000 * 10000);
      expect(
        (await links.get(MediaServerLinkHost.audiobook, 'srt1'))!.tracks,
        hasLength(2),
      );

      server.put('t1', 30000 * 10000, now);
      expect((await cycle()).adopted, 1);
      expect((await store.position(key)).positionMs, 30000);
    });

    test('文件夹里的文件改了名（条目 id 变了）→ 认出来，接着同步', () async {
      final String key = await addAudiobook();
      final AudiobookStateStore store = AudiobookStateStore(db);
      await store.recordLocalPosition(key, 70000);
      now = DateTime.now().millisecondsSinceEpoch + 1000;
      await cycle();
      server
        ..states.clear()
        ..tracks = const <RemoteAudioTrack>[
          RemoteAudioTrack(ino: 'n1', startOffsetMs: 0, durationMs: 60000),
          RemoteAudioTrack(ino: 'n2', startOffsetMs: 60000, durationMs: 90000),
        ]
        ..put('n1', 0, 0)
        ..put('n2', 20000 * 10000, now + 1000);
      now += 2000;
      final MediaServerBookSyncReport report = await cycle();
      expect(report.adopted, 1);
      expect(report.goneTitles, isEmpty);
      expect((await store.position(key)).positionMs, 80000);
    });

    test('文件换成了别的（时长对不上）/ 文件夹没了 → 报找不到', () async {
      await addAudiobook();
      await cycle();
      server
        ..states.clear()
        ..tracks = const <RemoteAudioTrack>[
          RemoteAudioTrack(ino: 'n1', startOffsetMs: 0, durationMs: 50000),
          RemoteAudioTrack(ino: 'n2', startOffsetMs: 50000, durationMs: 90000),
        ]
        ..put('n1', 0, 0)
        ..put('n2', 0, 0);
      expect((await cycle()).goneTitles, <String>['A']);
      server.tracks = null;
      expect((await cycle()).goneTitles, isEmpty);
    });

    test('正在播：不拉，留到下一轮；停了再拉', () async {
      final String key = await addAudiobook();
      server.put('t2', 5000 * 10000, _t0 - 10);
      playing = true;
      final MediaServerBookSyncReport held = await cycle();
      expect(held.adopted, 0);
      expect(held.pending, isTrue);
      playing = false;
      expect((await cycle()).adopted, 1);
      expect((await AudiobookStateStore(db).position(key)).positionMs, 65000);
    });

    group('起播时服务器没答上来', () {
      late String key;
      late AudiobookStateStore store;

      Future<void> hear(int ms) => store.recordLocalPosition(key, ms);

      /// 对齐在 20 秒处；之后别的设备听到 2 分钟，服务器此刻连不上，本机起播。
      Future<void> openOffline() async {
        key = await addAudiobook();
        store = AudiobookStateStore(db);
        await hear(20000);
        now = DateTime.now().millisecondsSinceEpoch + 1000;
        await cycle();
        server.writes.clear();
        // 服务器那条的时刻只在打开时写：比本机起播后自动存的档早。
        server
          ..put('t2', 60000 * 10000, now - 1000)
          ..offline = true;
        await sync.noteOpening('srt1');
        expect((await cycle()).pending, isTrue);
        playing = true;
      }

      test('随后才到：正在播的跳过去，旧位置不推', () async {
        await openOffline();
        await hear(25000);
        server.offline = false;
        now += 5000;
        expect((await cycle()).adopted, 1);
        expect(seeks, <(String, int)>[(key, 120000)]);
        expect(server.writes, isEmpty);
        expect((await store.position(key)).positionMs, 120000);
      });

      test('还在装载、跳不过去：不推旧位置，下一轮再跳', () async {
        await openOffline();
        server.offline = false;
        sync = MediaServerBookProgressSync(
          db: db,
          gatewayFor: (_) => server,
          isPlaying: (_) => true,
          seekPlaying: (_, int ms) async {
            seeks.add((key, ms));
            return seeks.length > 1;
          },
          onError: (Object e, StackTrace _) => errors.add(e),
          nowMs: () => now,
        );
        await sync.noteOpening('srt1');
        await hear(21000);
        expect((await cycle()).pending, isTrue);
        expect(server.writes, isEmpty);
        expect((await cycle()).adopted, 1);
      });

      test('用户已经自己挪到别处：按此刻的位置判，不拽走', () async {
        await openOffline();
        await hear(140000);
        server.offline = false;
        now += 5000;
        final MediaServerBookSyncReport report = await cycle();
        expect(seeks, isEmpty);
        expect(report.pushed, 1);
      });

      for (final bool still in <bool>[true, false]) {
        test('从没对过、断网从头听到比服务器远（${still ? '还在播' : '已停'}）→ 推上去，不拽回旧位置', () async {
          key = await addAudiobook();
          store = AudiobookStateStore(db);
          server.put('t1', 10000 * 10000, _t0 - 90000);
          await sync.noteOpening('srt1');
          playing = still;
          await hear(140000);
          now = DateTime.now().millisecondsSinceEpoch + 1000;
          final MediaServerBookSyncReport report = await cycle();
          expect((report.adopted, report.pushed), (0, 1));
          expect(seeks, isEmpty);
          expect((await store.position(key)).positionMs, 140000);
          expect(server.states['t2']!.ticks, 80000 * 10000);
        });
      }

      test('服务器上早已听完、断网从头重听了一阵 → 按新旧判，不跳到末尾', () async {
        key = await addAudiobook();
        store = AudiobookStateStore(db);
        server
          ..put('t1', 0, _t0 - 90000, played: true)
          ..put('t2', 0, _t0 - 90000, played: true);
        await sync.noteOpening('srt1');
        playing = true;
        await hear(100000);
        now = DateTime.now().millisecondsSinceEpoch + 1000;
        expect((await cycle()).pushed, 1);
        expect(seeks, isEmpty);
        expect((await store.position(key)).positionMs, 100000);
      });

      test('从没对过又从开头起播：放了一阵也照样跳到服务器的位置', () async {
        key = await addAudiobook();
        store = AudiobookStateStore(db);
        server.put('t2', 60000 * 10000, _t0 - 10);
        await sync.noteOpening('srt1');
        playing = true;
        await hear(100000);
        now = DateTime.now().millisecondsSinceEpoch + 1000;
        expect((await cycle()).adopted, 1);
        expect(seeks.single.$2, 120000);
        expect(server.writes, isEmpty);
      });
    });
  });

  group('归属', () {
    MediaServerBookLink link(String account, String item) =>
        MediaServerBookLink(
          host: MediaServerLinkHost.book,
          hostUid: 'u',
          provider: MediaServerBookLink.providerJellyfin,
          accountId: account,
          itemId: item,
          unit: MediaServerPositionUnit.page,
          createdAt: 1,
        );

    test('原账号还在 → 不改绑；登出了 → 接过去；同条目重登记不丢基线', () async {
      expect(
        await links.claim(link('a', '1'), accountAvailable: (_) => true),
        isTrue,
      );
      expect(
        await links.claim(link('b', '2'), accountAvailable: (_) => true),
        isFalse,
      );
      final MediaServerBookLink held = (await links.get(
        MediaServerLinkHost.book,
        'u',
      ))!;
      await links.markSynced(held, localAt: 5, serverMark: 'm');
      expect(
        await links.claim(link('a', '1'), accountAvailable: (_) => false),
        isFalse,
      );
      expect((await links.all()).single.syncedLocalAt, 5);
      expect(
        await links.claim(link('b', '2'), accountAvailable: (_) => false),
        isTrue,
      );
      final MediaServerBookLink now = (await links.all()).single;
      expect((now.accountId, now.syncedLocalAt), ('b', null));
      await links.markSynced(held, localAt: 9, serverMark: 'old');
      expect(
        (await links.all()).single.syncedLocalAt,
        isNull,
        reason: '旧归属迟到的结果不落在新归属上',
      );
    });

    test('删书同时删归属', () async {
      final String uid = await addBook('m');
      expect(await links.get(MediaServerLinkHost.book, uid), isNotNull);
      await db.deleteEpubBook('m');
      expect(await links.all(), isEmpty);
    });
  });
}
