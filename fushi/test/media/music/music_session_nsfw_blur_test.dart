// 「模糊 NSFW 封面」开关变化时，音乐会话要立刻重发当前媒体卡（HBK-AUDIT-217）：
// 暂停时没有进度 tick，只靠 tick 重发的话，锁屏会一直挂着开关变化前发布的原图。
import 'dart:async';
import 'dart:io';

import 'package:fushi/src/media/music/server/interconnect_music_client.dart'
    show InterconnectMusicHosts;
import 'package:fushi_engine/media/music/server/music_server.dart'
    show fushiHostMusicTrackPath;

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/audiobook_session.dart';
import 'package:fushi/src/media/music/music_embedded_cover_files.dart';
import 'package:fushi/src/media/music/music_history.dart';
import 'package:fushi/src/media/music/music_output_backend.dart';
import 'package:fushi/src/media/music/music_player_engine.dart';
import 'package:fushi/src/media/music/music_session.dart';
import 'package:fushi/src/media/music/music_signal_path.dart';
import 'package:fushi/src/models/audio_controller.dart';
import 'package:fushi/src/utils/misc/fushi_audio_handler.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/privacy/media_nsfw.dart';
import 'package:fushi_engine/privacy/media_lock.dart';
import 'package:path/path.dart' as p;

import '../../helpers/listenable_wait.dart';

const StatCalendar _kCal = StatCalendar(
  dayResetHour: 0,
  weekStartDay: DateTime.monday,
);

class _Hosts extends InterconnectMusicHosts {
  _Hosts() : super(() => throw StateError('unexpected network request'));
  bool authorized = true;
  @override
  bool isUnlocked(String hostId) => authorized;
  @override
  bool isTransient(String hostId, String trackUid) => true;

  /// 整库到期后还留着的合集（host 定的）。
  Set<String> held = <String>{};
  ({String? track, String? albumId})? told;

  @override
  bool canPlay(String hostId, String trackUid) =>
      authorized || held.contains(trackUid);

  @override
  void playbackChanged({
    ({String hostId, String trackUid})? track,
    String? albumId,
    String? playlistId,
    required bool Function() playing,
  }) => told = (track: track?.trackUid, albumId: albumId);
}

class _Backend implements MusicOutputBackend {
  final StreamController<MusicBackendEvent> controller =
      StreamController<MusicBackendEvent>.broadcast(sync: true);

  @override
  Stream<MusicBackendEvent> get events => controller.stream;

  @override
  Future<void> applySettings(MusicOutputSettings settings) async {}

  @override
  Future<void> openPair(
    MusicPlayItem current,
    MusicPlayItem? next, {
    required bool play,
    MusicTransition transition = MusicTransition.gapless,
    Duration startAt = Duration.zero,
  }) async {}

  @override
  Future<void> replaceNext(
    MusicPlayItem? next, {
    MusicTransition transition = MusicTransition.gapless,
  }) async {}

  @override
  Future<void> play() async {}

  @override
  Future<void> pause() async {}

  @override
  Future<void> seek(Duration position) async {}

  @override
  Future<void> setAbLoop(Duration? a, Duration? b) async {}

  @override
  Future<void> stop() async {}

  @override
  Future<void> dispose() async {}

  @override
  Future<MusicSignalPathSnapshot?> readSignalPath() async => null;

  @override
  Future<List<MusicAudioDevice>> listAudioDevices() async =>
      const <MusicAudioDevice>[];
}

/// 不走 `AudioService.init`（测试里没有平台实现，它会起 flutter_cache_manager 抛异步
/// 错）：直接给一个本地 [FushiAudioHandler]，与 init 失败时的退路同形。
class _Audio extends AudioController {
  final FushiAudioHandler handler = FushiAudioHandler(
    onPlayIntent: (_) {},
    onSeek: (_) {},
    onRewind: () {},
    onFastForward: () {},
  );

  @override
  FushiAudioHandler? get audioHandler => handler;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const MethodChannel audioSessionChannel = MethodChannel(
    'com.ryanheise.audio_session',
  );

  late FushiDatabase db;
  late _Audio audio;
  late Directory tmp;
  late File cover;
  late ValueNotifier<bool> blur;
  late StreamController<MediaNsfwSnapshot> nsfw;
  late MusicSession session;
  late StreamController<MediaLockSnapshot> locks;
  late Directory embeddedDir;
  late Completer<Uint8List?> embedded;

  setUp(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(audioSessionChannel, (_) async => null);
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    audio = _Audio();
    tmp = await Directory.systemTemp.createTemp('music_nsfw_blur');
    cover = await File('${tmp.path}/r18.jpg').writeAsBytes(<int>[1, 2, 3]);
    blur = ValueNotifier<bool>(false);
    nsfw = StreamController<MediaNsfwSnapshot>.broadcast();
    locks = StreamController<MediaLockSnapshot>.broadcast();
    embeddedDir = Directory(p.join(tmp.path, 'embedded'));
    embedded = Completer<Uint8List?>();
    session = MusicSession(
      embeddedCovers: MusicEmbeddedCoverFiles(
        directory: () async => embeddedDir,
        readCover: (String _) => embedded.future,
      ),
      engine: MusicPlayerEngine(backendFactory: _Backend.new),
      audio: audio,
      hasSystemMediaSession: false,
      audiobook: AudiobookSession(
        audioHandler: () => null,
        showFloatingLyric: () => false,
        showMediaNotification: () => false,
        floatingLyricVisibleLines: () => 1,
        floatingLyricStyle: () => const FloatingLyricStyle(
          fontSize: 16,
          textColor: 0,
          bgColor: 0,
          buttonTextColor: 0,
          buttonBgColor: 0,
          highlightColor: 0,
          activeColor: 0,
        ),
        floatingLyricClickLookup: () => false,
        onFloatingLyricLookup: (_, __, ___) {},
        controlStreams: const AudioControlStreams(
          playIntentStream: Stream<MediaPlayIntent>.empty(),
          seekStream: Stream<Duration>.empty(),
          skipNextStream: Stream<void>.empty(),
          skipPreviousStream: Stream<void>.empty(),
          toggleFloatingLyricStream: Stream<void>.empty(),
        ),
        database: () => null,
        statCalendar: () => _kCal,
        studyIdleTimeout: () => const Duration(minutes: 10),
      ),
      database: () => db,
      showMediaNotification: () => true,
      watchLocks: (FushiDatabase _) => locks.stream,
      watchNsfw: (FushiDatabase _) => nsfw.stream,
      blurNsfwCovers: blur,
    );
  });

  tearDown(() async {
    session.dispose();
    await nsfw.close();
    await locks.close();
    blur.dispose();
    await db.close();
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(audioSessionChannel, null);
  });

  test('互联临时授权不受本机首次加载锁状态影响，授权收回即停播清队列', () async {
    final InterconnectMusicHosts? saved = InterconnectMusicHosts.instance;
    addTearDown(() {
      InterconnectMusicHosts.instance = saved;
    });
    final _Hosts hosts = _Hosts();
    InterconnectMusicHosts.instance = hosts;
    await session.engine.playQueue(<MusicPlayItem>[
      MusicPlayItem(
        trackUid: 't',
        path: fushiHostMusicTrackPath('host', 't'),
        title: 't',
        durationMs: 60000,
      ),
    ]);
    locks.add(MediaLockSnapshot.none);
    await pumpEventQueue();
    expect(session.engine.current?.trackUid, 't');
    expect(audio.handler.mediaItem.value, isNull);
    await session.playEventWorkIdle;
    expect(await session.recentTracks(), isEmpty);
    hosts.authorized = false;
    InterconnectMusicHosts.accessRevision.value++;
    await pumpEventQueue();
    expect(session.engine.current, isNull);
    expect(session.engine.queue, isEmpty);
  });

  test('互联授权到期：正在听的合集接着放、能切歌，合集外的出队；停止就告诉 host', () async {
    final InterconnectMusicHosts? saved = InterconnectMusicHosts.instance;
    addTearDown(() {
      InterconnectMusicHosts.instance = saved;
    });
    final _Hosts hosts = _Hosts();
    InterconnectMusicHosts.instance = hosts;
    await session.engine.playQueue(
      <MusicPlayItem>[
        for (final String uid in <String>['t1', 't2', 'other'])
          MusicPlayItem(
            trackUid: uid,
            path: fushiHostMusicTrackPath('host', uid),
            title: uid,
            durationMs: 60000,
          ),
      ],
      source: const MusicPlaySource(
        kind: MusicPlaySourceKind.serverAlbum,
        id: 'host/alb',
      ),
    );
    await pumpEventQueue();
    expect(hosts.told, (track: 't1', albumId: 'alb'));

    hosts
      ..authorized = false
      ..held = <String>{'t1', 't2'};
    InterconnectMusicHosts.accessRevision.value++;
    await pumpEventQueue();
    expect(session.engine.current?.trackUid, 't1');
    expect(session.engine.queue.map((MusicPlayItem i) => i.trackUid), <String>[
      't1',
      't2',
    ]);
    await session.engine.skipNext();
    await pumpEventQueue();
    expect(session.engine.current?.trackUid, 't2');
    expect(hosts.told, (track: 't2', albumId: 'alb'));
    // 跨期播的照样不留痕。
    await session.playEventWorkIdle;
    expect(await session.recentTracks(), isEmpty);

    await session.engine.stop();
    await pumpEventQueue();
    expect(hosts.told, (track: null, albumId: null));
  });

  test('上锁状态未读完或专辑上锁时不发布系统媒体卡', () async {
    await session.engine.playQueue(<MusicPlayItem>[
      MusicPlayItem(
        trackUid: 't',
        path: '/m/t.flac',
        title: 't',
        albumUid: 'a1',
        durationMs: 60000,
      ),
    ]);
    expect(audio.handler.mediaItem.value, isNull);
    locks.add(MediaLockSnapshot.none);
    await pumpEventQueue();
    expect(audio.handler.mediaItem.value?.title, 't');
    await db.setMediaLocked(TagHostKind.musicAlbum, 'a1', true);
    locks.add(await MediaLockSnapshot.load(db));
    await pumpEventQueue();
    expect(audio.handler.mediaItem.value, isNull);
  });

  test('暂停中打开 / 关闭「模糊 NSFW 封面」：媒体卡立刻去掉 / 补回 NSFW 专辑的封面', () async {
    await db.setMediaNsfw(TagHostKind.musicAlbum, 'r18', true);
    final MediaNsfwSnapshot snap = await MediaNsfwSnapshot.load(db);
    await session.engine.playQueue(<MusicPlayItem>[
      MusicPlayItem(
        trackUid: 't',
        path: '/m/t.flac',
        title: 't',
        albumUid: 'r18',
        coverPath: cover.path,
        durationMs: 60000,
      ),
    ]);
    // 第一次推卡时才开始订阅快照；送一份快照进去（它也会触发一次重发）。
    locks.add(MediaLockSnapshot.none);
    await pumpEventQueue();
    nsfw.add(snap);
    await pumpEventQueue();
    await session.engine.pause();
    final FushiAudioHandler handler = audio.handler;
    expect(
      handler.mediaItem.value?.artUri,
      Uri.file(cover.path),
      reason: '开关关着：照常给图',
    );

    blur.value = true;
    expect(
      handler.mediaItem.value?.artUri,
      isNull,
      reason: '暂停中没有进度 tick，也要立刻撤掉原图',
    );

    blur.value = false;
    expect(handler.mediaItem.value?.artUri, Uri.file(cover.path));
  });

  test('只有内嵌封面的歌：提取成文件后媒体卡补上图，会话通知其余界面；标 NSFW 即撤掉', () async {
    final File audioFile = await File(
      '${tmp.path}/song.flac',
    ).writeAsBytes(<int>[9]);
    await db.setMediaNsfw(TagHostKind.musicAlbum, 'r18', true);
    final MusicPlayItem item = MusicPlayItem(
      trackUid: 't',
      path: audioFile.path,
      title: 't',
      albumUid: 'r18',
      embeddedCoverPath: audioFile.path,
      durationMs: 60000,
    );
    await session.engine.playQueue(<MusicPlayItem>[item]);
    locks.add(MediaLockSnapshot.none);
    nsfw.add(MediaNsfwSnapshot.none);
    await pumpEventQueue();
    expect(audio.handler.mediaItem.value?.title, 't');
    expect(audio.handler.mediaItem.value?.artUri, isNull);
    int notified = 0;
    session.addListener(() => notified++);
    embedded.complete(Uint8List.fromList(<int>[0xff, 0xd8, 0xff, 0xe0]));
    // 提取写盘是真实 IO；写好后会话先补媒体卡、再通知。
    await untilListenable(
      session,
      () => audio.handler.mediaItem.value?.artUri != null,
      what: '媒体卡补上内嵌封面',
    );

    final Uri? art = audio.handler.mediaItem.value?.artUri;
    expect(art, isNotNull, reason: '锁屏卡也要有内嵌封面');
    final File file = File.fromUri(art!);
    expect(file.parent.path, embeddedDir.path);
    expect(file.readAsBytesSync(), <int>[0xff, 0xd8, 0xff, 0xe0]);
    expect(session.surfaceCover(item), file.path);
    expect(notified, greaterThan(0), reason: '小组件 / 实时活动 / 伴屏靠它重取');

    // 清掉缓存（存储页「清理」）：再问一次会重新写出来。
    embeddedDir.deleteSync(recursive: true);
    expect(session.surfaceCover(item), isNull);
    await untilListenable(
      session,
      () => session.surfaceCover(item) != null,
      what: '内嵌封面重新写出来',
    );
    expect(session.surfaceCover(item), file.path);

    blur.value = true;
    nsfw.add(await MediaNsfwSnapshot.load(db));
    await pumpEventQueue();
    expect(session.surfaceCover(item), isNull);
    expect(audio.handler.mediaItem.value?.artUri, isNull);
  });

  test('小组件的「最近播放」跳过上锁曲目，内嵌封面照样给出', () async {
    final File audioFile = await File(
      '${tmp.path}/song.flac',
    ).writeAsBytes(<int>[9]);
    embedded.complete(Uint8List.fromList(<int>[0xff, 0xd8, 0xff, 0xe0]));
    Future<void> played(String uid, int at) async {
      final int id = await db.startMusicPlayEvent(
        trackUid: uid,
        startedAt: at,
        snapshot: musicPlayEventSnapshotOf(
          MusicPlayItem(
            trackUid: uid,
            path: audioFile.path,
            title: uid,
            albumUid: 'album-$uid',
          ),
        ),
      );
      await db.finishMusicPlayEvent(id, listenedMs: 60000, completed: true);
    }

    await db
        .into(db.musicTracks)
        .insert(
          MusicTracksCompanion.insert(
            trackUid: 'open',
            path: rootRegistry.toStored(audioFile.path),
            title: 'open',
            hasEmbeddedCover: const Value<bool>(true),
            fileMtimeAt: 1,
            fileSize: 1,
            addedAt: 1,
          ),
        );
    await played('open', 1000);
    await played('locked', 2000);
    await db.setMediaLocked(TagHostKind.musicAlbum, 'album-locked', true);

    final MusicSurfaceRecent? recent = await session.recentForSurfaces();
    expect(recent?.item.trackUid, 'open');
    expect(recent?.cover, startsWith(embeddedDir.path));
  });
}
