import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/backend/video_playback_backend.dart';
import 'package:fushi/src/media/video/backend/video_subtitle_source_provider.dart';
import 'package:fushi/src/media/video/session/video_episode_session.dart';
import 'package:fushi/src/sync/interconnect_sync_backend.dart';
import 'package:fushi/src/sync/remote_video_client.dart';
import 'package:fushi_engine/media/video/host_episode_index.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart'
    show
        RemoteVideoEmbeddedSubtitleTrack,
        RemoteVideoInfo,
        RemoteVideoSidecarSubtitle;

/// 一次字幕端点调用。
typedef _SubtitleCall = ({
  String id,
  String fileName,
  int? embeddedStreamIndex,
  HostEpisodeIndex episodeIndex,
});

/// 媒体服务器 / 在线源的替身：只记字幕下载调用。
class _PlainClient implements RemoteVideoClient {
  final List<_SubtitleCall> subtitleCalls = <_SubtitleCall>[];

  @override
  String get remoteLibrarySourceId => 'plain';

  @override
  Future<void> getRemoteVideoSubtitle(
    String id,
    File dest, {
    int? embeddedStreamIndex,
    HostEpisodeIndex episodeIndex = HostEpisodeIndex.single,
    void Function(double progress)? onProgress,
  }) async {
    subtitleCalls.add((
      id: id,
      fileName: dest.uri.pathSegments.last,
      embeddedStreamIndex: embeddedStreamIndex,
      episodeIndex: episodeIndex,
    ));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('unexpected ${invocation.memberName}');
}

/// 互联 host 的替身：只用于类型判定（host 定位 / 整集音频）。
class _HostClient implements InterconnectSyncBackend {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('unexpected ${invocation.memberName}');
}

const RemoteVideoInfo _a = RemoteVideoInfo(id: 'a', title: 'A');
const RemoteVideoInfo _b = RemoteVideoInfo(id: 'b', title: 'B');

RemoteVideoPlaybackBackend _remote(
  RemoteVideoClient client, {
  List<RemoteVideoInfo>? members,
}) => RemoteVideoPlaybackBackend(
  launchInfo: _b,
  client: client,
  ownsClient: false,
  handedOver: true,
  members: members,
);

EpisodeIdentity _identity(int listIndex, {HostEpisodeIndex? host}) =>
    EpisodeIdentity(
      listIndex: listIndex,
      progressKey: EpisodeProgressKey('book', listIndex),
      hostEpisodeIndex: host,
    );

/// 架构重构 H7 第三步 2/2（BUG-5839）：远端 host 字幕端点收成
/// [VideoSubtitleSourceProvider]。直接实例化远端后端，钉住原先散在播放页远端字幕例程
/// 里的「客户端 + 条目 id + host 集序号 + 临时档名」。
void main() {
  late Directory temp;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('fushi_subtitle_sources_');
  });

  tearDown(() async {
    if (await temp.exists()) await temp.delete(recursive: true);
  });

  VideoSubtitleSourceProvider sourcesOf(RemoteVideoPlaybackBackend remote) =>
      VideoSubtitleSourceProvider(remote, sessionDirectory: () async => temp);

  group('临时档名', () {
    test('host 文件名是认得的字幕格式：取主干、保留扩展名', () {
      expect(
        remoteSubtitleTempFileName('v1', 'dir/日本語 ep1.ass'),
        'fushi_remote__ep1.ass',
      );
    });

    test('没有文件名 / 扩展名认不得：按条目落 .srt', () {
      expect(remoteSubtitleTempFileName('a/b', null), 'fushi_remote_a_b.srt');
      expect(remoteSubtitleTempFileName('v1', 'x.bin'), 'fushi_remote_v1.srt');
    });
  });

  group('内嵌轨抽取 / 默认字幕下载', () {
    test('按这一集的条目与 host 集序号抽，临时档名带落地标签', () async {
      final _PlainClient client = _PlainClient();
      final VideoSubtitleSourceProvider sources = sourcesOf(_remote(client));
      final File file = await sources.extractEmbeddedTrack(
        _identity(2, host: const HostEpisodeIndex(2)),
        streamIndex: 3,
        tag: '_sec3',
      );
      expect(file.path.startsWith(temp.path), isTrue);
      expect(client.subtitleCalls.single, (
        id: 'b',
        fileName: 'fushi_remote_embedded_3.srt',
        embeddedStreamIndex: 3,
        episodeIndex: const HostEpisodeIndex(2),
      ));
    });

    test('合集连播：条目跟着这一程的成员走，host 集序号缺省为 single', () async {
      final _PlainClient client = _PlainClient();
      final VideoSubtitleSourceProvider sources = sourcesOf(
        _remote(client, members: const <RemoteVideoInfo>[_a, _b]),
      );
      await sources.downloadDefaultSubtitle(
        _identity(0),
        fileName: 'ep.vtt',
        sidecars: const <RemoteVideoSidecarSubtitle>[],
      );
      expect(client.subtitleCalls.single, (
        id: 'a',
        fileName: 'fushi_remote_ep.vtt',
        embeddedStreamIndex: null,
        episodeIndex: HostEpisodeIndex.single,
      ));
    });
  });

  group('互联 host 端点', () {
    test('互联 host：定位 = 后端 + 这一集的条目 id + host 集序号', () {
      final _HostClient host = _HostClient();
      final VideoSubtitleSourceProvider sources = sourcesOf(
        _remote(host, members: const <RemoteVideoInfo>[_a, _b]),
      );
      final InterconnectHostVideoTarget? target = sources.hostTarget(
        _identity(0),
      );
      expect(target, isNotNull);
      final (InterconnectSyncBackend backend, String id, HostEpisodeIndex ep) =
          target!;
      expect(backend, same(host));
      expect(id, 'a', reason: '合集换成员后定位跟着这一程的成员');
      expect(ep, HostEpisodeIndex.single);
    });

    test('互联 host 的整集音频按（条目, 集, 音轨）缓存', () {
      final VideoSubtitleSourceProvider sources = sourcesOf(
        _remote(_HostClient()),
      );
      final VideoSubtitleWholeAudioFetch? fetch = sources.hostWholeEpisodeAudio(
        _identity(1, host: const HostEpisodeIndex(1)),
        durationMs: 1000,
        audioStreamIndex: 2,
        audioStreamCount: 3,
      );
      expect(fetch?.key, 'b|1|2');
      expect(
        sources.hostWholeEpisodeAudio(
          _identity(1),
          durationMs: 0,
          audioStreamIndex: null,
          audioStreamCount: 1,
        ),
        isNull,
        reason: '时长未知不裁',
      );
    });

    test('非互联远端没有 host 端点，图形轨整轨由播放器按流地址抽', () {
      final VideoSubtitleSourceProvider sources = sourcesOf(
        _remote(_PlainClient()),
      );
      expect(sources.hostTarget(_identity(0)), isNull);
      expect(
        sources.hostWholeEpisodeAudio(
          _identity(0),
          durationMs: 1000,
          audioStreamIndex: null,
          audioStreamCount: 1,
        ),
        isNull,
      );
      expect(sources.fetchesGraphicTracksFromHost, isFalse);
      expect(
        sources.graphicTrackTiming(
          _identity(0),
          const RemoteVideoEmbeddedSubtitleTrack(
            streamIndex: 4,
            codec: 'hdmv_pgs_subtitle',
          ),
          containerOrdinal: 1,
        ),
        isNull,
      );
    });

    test('在线流整集音频副本的身份：来源 id + 这一集的条目', () {
      final ({
        String sourceId,
        String videoId,
        String title,
        RemoteVideoClient client,
      })
      id = sourcesOf(
        _remote(_PlainClient()),
      ).streamWholeAudioIdentity(_identity(0));
      expect((id.sourceId, id.videoId, id.title), ('plain', 'b', 'B'));
    });
  });

  test('远端后端给出的就是它自己的字幕来源端点（同一只）', () {
    final RemoteVideoPlaybackBackend remote = _remote(_PlainClient());
    expect(remote.subtitleSources, same(remote.subtitleSources));
  });
}
