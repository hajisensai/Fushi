import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_engine/media/torrent/torrent_episode_scope.dart';
import 'package:fushi_engine/media/torrent/video_resource_provider.dart'
    show VideoResourceCandidate;
import 'package:fushi_engine/sync/downloads/download_failures.dart';

import 'package:fushi/src/ops/ctl_video_discovery_routes.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/ops/op_describe_kit.dart';

/// 拍板台 q0otHl9KCO：视频发现（搜作品 → 搜资源 → 入队）迁到 [VideoDiscoveryOps] 单一声明，
/// 资源带挑选信息、按集数身份过滤，入队可撤销、受下载中心合规门。

class _NoRef implements WidgetRef {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('构建路由表时不应访问 ref：${invocation.memberName}');
}

class _Release extends VideoResourceCandidate {
  _Release(String title)
    : super(
        providerId: 'nyaa',
        providerInstanceId: 'nyaa',
        remoteId: title,
        title: title,
        providerPriority: 0,
        infoHash: 'abcdef0123456789abcdef0123456789abcdef01',
        sizeBytes: 1024,
        seeders: 12,
        leechers: 3,
        completed: 40,
        resolution: '1080p',
        releaseGroup: 'G',
        trusted: true,
      );
}

void main() {
  final List<FushiOp> ops = buildVideoDiscoveryOps(
    OpDescribeKit(OpContext(ref: _NoRef(), focusMainWindow: () async {})),
  );

  FushiOp op(OpSpec spec) => ops.singleWhere((FushiOp o) => o.decl == spec);

  test('三条操作都从 VideoDiscoveryOps 派生，id / 路径沿用迁移前', () {
    expect(ops.map((FushiOp o) => o.id), <String>[
      'video.discovery.search',
      'video.discovery.resources',
      'video.discovery.acquire',
    ]);
    expect(
      op(
        VideoDiscoveryOps.resources,
      ).route.match('/api/admin/video/discovery/works/vw3/resources'),
      <String, String>{'id': 'vw3'},
    );
    expect(
      op(VideoDiscoveryOps.acquire).route.pattern,
      '/api/admin/video/discovery/acquire',
    );
  });

  test('入队：写操作、可撤销、长任务带进度，下载域异常走唯一映射表', () {
    final FushiOp acquire = op(VideoDiscoveryOps.acquire);
    expect(acquire.risk, OpRisk.write);
    expect(acquire.undo, isNotNull);
    expect(acquire.taskStatus, isNotNull);
    expect(
      acquire.taskIdFrom(<String, Object?>{'jobId': 'job-1', 'title': 'X'}),
      'job-1',
    );
    for (final FushiOp o in ops) {
      expect(mapsDownloadFailures(o.route), isTrue, reason: o.id);
    }
  });

  group('资源过滤：判据只认 TorrentEpisodeScope', () {
    TorrentEpisodeScope scope(String title) =>
        torrentEpisodeScopeOfTitle(title);

    test('pack：batch 只留区间 / 整季包，single 只留单集与无集数', () {
      expect(
        videoResourceMatchesScope(scope('[G] Show 01-12'), pack: 'batch'),
        isTrue,
      );
      expect(
        videoResourceMatchesScope(
          scope('[G] Show S1 [BDRip 1080p x265 OPUS]'),
          pack: 'batch',
        ),
        isTrue,
      );
      expect(
        videoResourceMatchesScope(scope('[G] Show - 05'), pack: 'batch'),
        isFalse,
      );
      expect(
        videoResourceMatchesScope(scope('[G] Show - 05'), pack: 'single'),
        isTrue,
      );
      expect(
        videoResourceMatchesScope(scope('[G] Show 01-12'), pack: 'single'),
        isFalse,
      );
      expect(videoResourceMatchesScope(scope('[G] Show 01-12')), isTrue);
    });

    test('episode：区间按覆盖、单集按相等，判不出的保守保留', () {
      expect(
        videoResourceMatchesScope(scope('[G] Show 01-12'), episode: 7),
        isTrue,
      );
      expect(
        videoResourceMatchesScope(scope('[G] Show 01-12'), episode: 13),
        isFalse,
      );
      expect(
        videoResourceMatchesScope(scope('[G] Show - 05'), episode: 6),
        isFalse,
      );
      expect(
        videoResourceMatchesScope(scope('[G] Great Movie Film'), episode: 3),
        isTrue,
      );
    });
  });

  test('资源 JSON 带挑选所需的全部信息', () {
    const String title = '[G] Show 01-12 [1080p]';
    final Map<String, Object?> json = videoResourceJson(
      _Release(title),
      scope: torrentEpisodeScopeOfTitle(title),
      burnedInSubtitles: false,
      dubOnly: false,
    );
    expect(
      json,
      containsPair('infoHash', 'abcdef0123456789abcdef0123456789abcdef01'),
    );
    expect(json, containsPair('seeders', 12));
    expect(json, containsPair('leechers', 3));
    expect(json, containsPair('completed', 40));
    expect(json, containsPair('group', 'G'));
    expect(json, containsPair('trusted', true));
    expect(json, containsPair('remake', false));
    expect(json, containsPair('pack', true));
    expect(json['episodes'], <String, Object?>{
      'kind': 'range',
      'from': 1,
      'to': 12,
    });
  });
}
