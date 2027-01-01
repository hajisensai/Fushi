// 进度同步服务的时机：开书前先单本对、来晚的照样落地；记下归属当场对一次；关掉之后不再挡开书。
import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/sync/media_server_books/jellyfin_account_apis.dart';
import 'package:fushi/src/sync/media_server_books/media_server_book_link.dart';
import 'package:fushi/src/sync/media_server_books/media_server_book_position.dart';
import 'package:fushi/src/sync/media_server_books/media_server_book_progress_sync.dart';
import 'package:fushi/src/sync/media_server_books/media_server_book_sync_service.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';

import '../../helpers/memory_prefs.dart';

class _Server implements MediaServerBookGateway {
  MediaServerBookState state = const MediaServerBookState(
    itemId: 'item',
    ticks: 60 * 10000,
    played: false,
    playedAtMs: 1700000000000,
  );
  final List<MediaServerBookWrite> writes = <MediaServerBookWrite>[];

  /// 非空时读请求等它。
  Completer<void>? gate;
  Exception? failure;

  @override
  Future<Map<String, MediaServerBookState>> readStates(List<String> ids) async {
    await gate?.future;
    if (failure case final Exception e) throw e;
    return <String, MediaServerBookState>{
      for (final String id in ids) id: state,
    };
  }

  @override
  Future<MediaServerBookState> write(MediaServerBookWrite write) async {
    writes.add(write);
    return state;
  }

  @override
  Future<List<RemoteAudioTrack>?> audioTracks(String itemId) async =>
      const <RemoteAudioTrack>[];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FushiDatabase db;
  late _Server server;
  late MediaServerBookSyncService service;
  late ReaderProgressStore store;
  late String uid;
  late MediaServerBookLink link;
  late List<MediaServerBookSyncNotice> notices;

  setUp(() async {
    db = await openLoadedMemoryDb();
    final PreferencesRepository prefs = await openMemoryPrefs(db: db);
    server = _Server();
    notices = <MediaServerBookSyncNotice>[];
    store = ReaderProgressStore(db);
    await db.insertEpubBook(
      EpubBooksCompanion.insert(
        bookKey: 'm',
        title: 'm',
        epubPath: '/m',
        extractDir: rootRegistry.toStored('/m'),
        chapterCount: 100,
        chaptersJson: '[]',
        importedAt: 1,
        format: const Value<String>('manga'),
      ),
    );
    uid = (await db.resolveEpubBookUid('m'))!;
    link = MediaServerBookLink(
      host: MediaServerLinkHost.book,
      hostUid: uid,
      provider: MediaServerBookLink.providerJellyfin,
      accountId: 'acc',
      itemId: 'item',
      unit: MediaServerPositionUnit.page,
      createdAt: 1,
    );
    service = MediaServerBookSyncService(
      db: db,
      prefs: prefs.core,
      jellyfin: JellyfinAccountApis(prefs.core),
      isPlaying: (_) => false,
      seekPlaying: (_, __) async => false,
      onNotice: notices.add,
      gatewayFor: (_) => server,
    )..start();
    addTearDown(service.close);
    await pumpEventQueue();
  });

  Future<void> claim() => MediaServerBookLinkRepository(
    db,
  ).claim(link, accountAvailable: (_) => true);

  test('开书读存档：先把服务器的位置取回来', () async {
    await claim();
    final ReaderPosition? at = await store.readForOpening(uid);
    expect(at?.sectionIndex, 60);
    expect(server.writes, isEmpty);
  });

  test('服务器太慢：不挡开书；来晚的照样落地，阅读器收得到', () async {
    await claim();
    server.gate = Completer<void>();
    final Future<ReaderProgressLanding> landing = store.landings.first;
    final Stopwatch waited = Stopwatch()..start();
    expect(await store.readForOpening(uid), isNull);
    expect(
      waited.elapsed,
      lessThan(kMediaServerBookOpenTimeout + const Duration(seconds: 3)),
    );
    server.gate!.complete();
    expect((await landing).position.sectionIndex, 60);
  });

  test('记下归属当场对一次：没读过的书也立刻有服务器的位置', () async {
    await claim();
    final Future<ReaderProgressLanding> landing = store.landings.first;
    service.refreshClaimed(link);
    expect((await landing).position.sectionIndex, 60);
  });

  test('登录失效只提示一次', () async {
    await claim();
    server.failure = const MediaServerSignInRejected('401');
    await service.sweep();
    await service.sweep();
    expect(notices.single, isA<MediaServerBookSignInExpired>());
  });

  test('服务关掉之后开书不再问它', () async {
    await claim();
    await service.close();
    expect(store.refreshBeforeOpening, isNull);
    expect(await store.readForOpening(uid), isNull);
  });
}
