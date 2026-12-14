import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/backend/video_playback_backend.dart';
import 'package:fushi/src/media/video/backend/video_subtitle_store.dart';
import 'package:fushi/src/media/video/disc/remote_disc_menu_source.dart';
import 'package:fushi/src/media/video/session/video_episode_session.dart';
import 'package:fushi/src/media/video/web_video_session.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/sync/remote_video_client.dart';
import 'package:fushi_audio/fushi_audio.dart' show AudioCue;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/video_playback_settings_store.dart';
import 'package:fushi_engine/media/video/video_subtitle_inherit.dart'
    show RemoteSubtitleChoiceDescriptor;
import 'package:fushi_engine/media/video/video_subtitle_source.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart'
    show RemoteVideoInfo, VideoPlaybackSyncState;

/// 记下每一次落点调用；没登记的调用一律抛（「这种后端不该碰这个落点」）。
final List<String> _calls = <String>[];

class _Library implements VideoBookRepository {
  @override
  Future<void> saveSubtitleSelection({
    required String bookUid,
    required StoredSubtitleSource? subtitleSource,
    required List<AudioCue> cues,
  }) async =>
      _calls.add('save $bookUid ${subtitleSource?.encode()} ${cues.length}');

  @override
  Future<void> updateSubtitleSource(
    String bookUid,
    StoredSubtitleSource? subtitleSource,
  ) async => _calls.add('update $bookUid ${subtitleSource?.encode()}');

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('unexpected ${invocation.memberName}');
}

class _Prefs implements PreferencesRepository {
  final Map<String, List<String>> files = <String, List<String>>{};

  final Map<String, RemoteSubtitleChoiceDescriptor?> descriptors =
      <String, RemoteSubtitleChoiceDescriptor?>{};

  @override
  Future<void> setRemoteSubtitleDescriptor(
    String bookUid,
    int episodeIndex,
    RemoteSubtitleChoiceDescriptor? descriptor,
  ) async => descriptors['$bookUid#$episodeIndex'] = descriptor;

  @override
  Future<void> setRemoteSubtitleSource(
    String bookUid,
    int episodeIndex,
    String? source,
  ) async => _calls.add('pref $bookUid#$episodeIndex $source');

  @override
  List<String> remoteSubtitleFiles(String bookUid, {int episodeIndex = 0}) =>
      files['$bookUid#$episodeIndex'] ?? const <String>[];

  @override
  Future<void> setRemoteSubtitleFiles(
    String bookUid,
    int episodeIndex,
    List<String> paths,
  ) async => files['$bookUid#$episodeIndex'] = paths;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('unexpected ${invocation.memberName}');
}

/// 带同步上报能力的远端客户端。
class _SyncClient implements RemoteVideoClient, RemoteVideoPlaybackSync {
  final List<VideoPlaybackSyncState> pushed = <VideoPlaybackSyncState>[];

  @override
  Future<void> putRemoteVideoPlayback(
    String id,
    VideoPlaybackSyncState state,
  ) async {
    _calls.add('push $id');
    pushed.add(state);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('unexpected ${invocation.memberName}');
}

class _FakeWebSession implements WebVideoSession {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('unexpected ${invocation.memberName}');
}

class _FakeDisc implements RemoteDiscMenuSource {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('unexpected ${invocation.memberName}');
}

late FushiDatabase _db;
late VideoPlaybackSettingsStore _settings;

VideoSubtitleStoreDeps _deps(_Prefs prefs, {bool singleVideo = true}) =>
    VideoSubtitleStoreDeps(
      library: _Library(),
      playbackSettings: _settings,
      prefs: prefs,
      singleVideo: singleVideo,
    );

Future<StoredSubtitleSource?> _secondary(String uid) async =>
    (await _settings.row(uid))?.secondarySubtitle;

RemoteVideoPlaybackBackend _remote(RemoteVideoClient client) =>
    RemoteVideoPlaybackBackend(
      launchInfo: const RemoteVideoInfo(id: 'r', title: 'R'),
      client: client,
      ownsClient: false,
      handedOver: true,
    );

const EpisodeProgressKey _key = EpisodeProgressKey('book', 2);
final List<AudioCue> _cues = <AudioCue>[
  AudioCue()
    ..bookKey = _key.uid
    ..chapterHref = ''
    ..sentenceIndex = 0
    ..textFragmentId = ''
    ..text = 'a'
    ..startMs = 0
    ..endMs = 1
    ..audioFileIndex = 0,
];

void main() {
  setUp(() {
    _calls.clear();
    _db = FushiDatabase.forTesting(NativeDatabase.memory());
    _settings = VideoPlaybackSettingsStore(_db);
  });
  tearDown(() => _db.close());

  test('每种后端回答字幕存哪：本机库书 / 网页档写库，远端写偏好，原盘只在内存', () {
    final _Prefs prefs = _Prefs();
    expect(
      const LocalVideoPlaybackBackend().subtitleStore(_deps(prefs)),
      isA<LibraryVideoSubtitleStore>(),
    );
    expect(
      WebVideoPlaybackBackend(_FakeWebSession()).subtitleStore(_deps(prefs)),
      isA<LibraryVideoSubtitleStore>(),
    );
    expect(
      _remote(_SyncClient()).subtitleStore(_deps(prefs)),
      isA<RemoteVideoSubtitleStore>(),
    );
    expect(
      RemoteDiscVideoPlaybackBackend(_FakeDisc()).subtitleStore(_deps(prefs)),
      isA<InMemoryVideoSubtitleStore>(),
    );
  });

  group('本机库书', () {
    test('单视频保存 cue，合集换源清旧 cue，都与指针原子写', () async {
      await LibraryVideoSubtitleStore(
        _deps(_Prefs()),
      ).savePrimary(_key, const SubtitleTrackEmbedded(1), cues: _cues);
      await LibraryVideoSubtitleStore(
        _deps(_Prefs(), singleVideo: false),
      ).savePrimary(_key, const SubtitleTrackEmbedded(1), cues: _cues);
      expect(_calls, <String>[
        'save book embedded:1 1',
        'save book embedded:1 0',
      ]);
    });

    test('合集批量指派后删除、关闭或换轨，重开不再命中旧台词', () async {
      final VideoBookRepository repo = VideoBookRepository(_db);
      await _db.upsertVideoBook(
        VideoBooksCompanion(
          bookUid: Value(_key.uid),
          title: const Value('Episode'),
          videoPath: Value(rootRegistry.toStored('/episode.mkv')),
        ),
      );
      final LibraryVideoSubtitleStore store = LibraryVideoSubtitleStore(
        VideoSubtitleStoreDeps(
          library: repo,
          playbackSettings: _settings,
          prefs: _Prefs(),
          singleVideo: false,
        ),
      );
      for (final SubtitleTrackRef? next in <SubtitleTrackRef?>[
        null,
        const SubtitleTrackOff(),
        const SubtitleTrackEmbedded(1),
      ]) {
        await repo.saveSubtitleSelection(
          bookUid: _key.uid,
          subtitleSource: storedSubtitleSourceOf('/episode.srt'),
          cues: _cues,
        );
        expect(await repo.loadCues(_key.uid), hasLength(1));
        await store.savePrimary(_key, next);
        final VideoBookRepository reopened = VideoBookRepository(_db);
        final VideoBookRow row = (await reopened.getByBookUid(_key.uid))!;
        expect(localSubtitleSourceText(row.subtitleSource), next?.persisted);
        expect(await reopened.loadCues(_key.uid), isEmpty);
      }
    });

    test('图形轨（replaceStoredCues）合集里的一集也清库里的 cue（BUG-3103）', () async {
      await LibraryVideoSubtitleStore(
        _deps(_Prefs(), singleVideo: false),
      ).savePrimary(
        _key,
        const SubtitleTrackEmbedded(3),
        replaceStoredCues: true,
      );
      expect(_calls, <String>['save book embedded:3 0']);
    });

    test('关闭写 off: 哨兵，删档后清回 null（无偏好）', () async {
      final LibraryVideoSubtitleStore store = LibraryVideoSubtitleStore(
        _deps(_Prefs()),
      );
      await store.savePrimary(_key, const SubtitleTrackOff());
      await store.savePrimary(_key, null);
      expect(_calls, <String>['save book off: 0', 'save book null 0']);
    });

    test('副字幕写逐条播放设置的带戳值，不上报；本机档不登记', () async {
      final _Prefs prefs = _Prefs();
      final LibraryVideoSubtitleStore store = LibraryVideoSubtitleStore(
        _deps(prefs),
      );
      await store.saveSecondary(_key, const SubtitleTrackOff());
      await store.rememberLocalFile(_key, '/x/a.srt', add: true);
      expect(await store.restoreLocalFiles(_key), isEmpty);
      expect(prefs.files, isEmpty);
      expect(await _secondary('book'), StoredSubtitleSource.off);
      expect(_calls, isEmpty);
    });
  });

  group('远端', () {
    test('主字幕按集写偏好（含 off: 与清回 null），不碰库行', () async {
      final VideoSubtitleStore store = _remote(
        _SyncClient(),
      ).subtitleStore(_deps(_Prefs()));
      await store.savePrimary(
        _key,
        const SubtitleTrackHostSidecar('a.srt'),
        cues: _cues,
      );
      await store.savePrimary(_key, const SubtitleTrackOff());
      await store.savePrimary(_key, null);
      expect(_calls, <String>[
        'pref book#2 hostsidecar:a.srt',
        'pref book#2 off:',
        'pref book#2 null',
      ]);
    });

    test('副字幕写带戳值并上报 host；清除只带戳', () async {
      final _SyncClient client = _SyncClient();
      final VideoSubtitleStore store = _remote(
        client,
      ).subtitleStore(_deps(_Prefs()));
      await store.saveSecondary(_key, const SubtitleTrackEmbedded(2));
      await pumpEventQueue();
      expect(await _secondary('book'), StoredSubtitleSource.embedded(2));
      final int firstAt = (await _settings.row('book'))!.secondarySubtitleAt;
      await store.saveSecondary(_key, null);
      await pumpEventQueue();
      expect(await _secondary('book'), isNull);
      expect(_calls, <String>['push book', 'push book']);
      expect(client.pushed.first.secondarySubtitleSource, 'embedded:2');
      expect(client.pushed.first.secondarySubtitleAt, firstAt);
      expect(firstAt, greaterThan(0));
      expect(client.pushed.last.secondarySubtitleSource, isNull);
      expect(
        client.pushed.last.secondarySubtitleAt,
        (await _settings.row('book'))!.secondarySubtitleAt,
        reason: '清除也带戳，对端 LWW 采纳「已关」',
      );
    });

    test('本机字幕档按集登记 / 移除', () async {
      final _Prefs prefs = _Prefs();
      final VideoSubtitleStore store = _remote(
        _SyncClient(),
      ).subtitleStore(_deps(prefs));
      await store.rememberLocalFile(_key, '/x/a.srt', add: true);
      await store.rememberLocalFile(_key, '/x/b.srt', add: true);
      expect(prefs.files['book#2'], <String>['/x/b.srt', '/x/a.srt']);
      await store.rememberLocalFile(_key, '/x/a.srt', add: false);
      expect(prefs.files['book#2'], <String>['/x/b.srt']);
      // 盘上不存在的档恢复时滤掉。
      expect(await store.restoreLocalFiles(_key), isEmpty);
    });
  });

  test('原盘会话什么都不记（任何落点被碰到即抛）', () async {
    const InMemoryVideoSubtitleStore store = InMemoryVideoSubtitleStore();
    await store.savePrimary(_key, const SubtitleTrackEmbedded(0), cues: _cues);
    await store.saveSecondary(_key, const SubtitleTrackOff());
    await store.rememberLocalFile(_key, '/x/a.srt', add: true);
    expect(await store.restoreLocalFiles(_key), isEmpty);
    expect(_calls, isEmpty);
    expect(await _settings.row('book'), isNull);
  });
}
