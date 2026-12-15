import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/video/video_quality_menu.dart';
import 'package:fushi/src/sync/remote_video_client.dart'
    show kRemoteVideoQualityAuto, kRemoteVideoQualityOriginal;

/// 画质菜单的唯一数据源：侧栏渲染与控制通道 id 都从 [buildVideoQualityMenu] 来。
void main() {
  List<String> ids(VideoQualityMenu menu) =>
      menu.choices.map((VideoQualityChoice c) => c.id).toList();

  group('buildVideoQualityMenu', () {
    test('媒体服务器：版本组在上带小标题，自动 / 原画 / 各档；id 映射到切档下标', () {
      final VideoQualityMenu menu = buildVideoQualityMenu(
        const VideoQualityMenuInput(
          server: VideoQualityServerInput(
            presetLabels: <String>['1080p', '720p'],
            selectedIndex: kRemoteVideoQualityOriginal,
            offersOriginal: true,
            originalSubtitle: '20 Mbps',
          ),
          streamLabels: <String>['4K', '1080p 文件'],
          streamIndex: 1,
          // 服务端分支优先：同时有 HLS / YouTube 状态也不混进来。
          hlsLabels: <String>['x'],
          isYoutube: true,
        ),
      );
      expect(menu.sections, hasLength(2));
      expect(menu.sections.first.header, t.media_server_versions);
      expect(menu.sections.last.header, isNull);
      expect(ids(menu), <String>[
        'stream:0',
        'stream:1',
        'server:auto',
        'server:original',
        'server:0',
        'server:1',
      ]);
      expect(
        menu.choices
            .where((VideoQualityChoice c) => c.selected)
            .map((VideoQualityChoice c) => c.id),
        <String>['stream:1', 'server:original'],
      );

      final VideoQualityChoice auto = menu.choiceById('server:auto')!;
      expect(auto.kind, VideoQualityChoiceKind.server);
      expect(auto.index, kRemoteVideoQualityAuto);
      expect(auto.role, VideoQualityChoiceRole.auto);
      final VideoQualityChoice original = menu.choiceById('server:original')!;
      expect(original.index, kRemoteVideoQualityOriginal);
      expect(original.subtitle, '20 Mbps');
      expect(menu.choiceById('server:1')!.index, 1);
      expect(menu.choiceById('stream:0')!.kind, VideoQualityChoiceKind.stream);
      expect(menu.choiceById('hls:auto'), isNull);
    });

    test('媒体服务器不给原画时没有 server:original；只有一个版本时没有版本组', () {
      final VideoQualityMenu menu = buildVideoQualityMenu(
        const VideoQualityMenuInput(
          server: VideoQualityServerInput(
            presetLabels: <String>['720p'],
            selectedIndex: kRemoteVideoQualityAuto,
            offersOriginal: false,
          ),
        ),
      );
      expect(menu.sections, hasLength(1));
      expect(ids(menu), <String>['server:auto', 'server:0']);
      expect(menu.choiceById('server:auto')!.selected, isTrue);
    });

    test('扩展线路：线路一组，当前线路是 HLS master 时码率档另起一组', () {
      final VideoQualityMenu menu = buildVideoQualityMenu(
        const VideoQualityMenuInput(
          streamLabels: <String>['线路 A', '线路 B'],
          streamIndex: 0,
          hlsLabels: <String>['1080p', '480p'],
          hlsIndex: 1,
        ),
      );
      expect(menu.sections, hasLength(2));
      expect(ids(menu), <String>[
        'stream:0',
        'stream:1',
        'hls:auto',
        'hls:0',
        'hls:1',
      ]);
      expect(menu.choiceById('stream:0')!.role, VideoQualityChoiceRole.route);
      expect(menu.choiceById('hls:auto')!.index, -1);
      expect(menu.choiceById('hls:1')!.selected, isTrue);
      expect(menu.choiceById('hls:auto')!.selected, isFalse);
    });

    test('YouTube：解析中且还没档位 = 空菜单 + loading；解析出来后自动 + 各档', () {
      final VideoQualityMenu loading = buildVideoQualityMenu(
        const VideoQualityMenuInput(isYoutube: true, youtubeLoading: true),
      );
      expect(loading.sections, isEmpty);
      expect(loading.loading, isTrue);

      final VideoQualityMenu resolved = buildVideoQualityMenu(
        const VideoQualityMenuInput(
          isYoutube: true,
          youtubeLabels: <String>['1080p', '720p'],
          youtubeIndex: -1,
          // YouTube 分支优先于 HLS。
          hlsLabels: <String>['x'],
        ),
      );
      expect(ids(resolved), <String>['youtube:auto', 'youtube:0', 'youtube:1']);
      expect(resolved.choiceById('youtube:auto')!.selected, isTrue);
      expect(resolved.notice, isNull);
      expect(
        resolved.choices.every((VideoQualityChoice c) => c.enabled),
        isTrue,
      );
    });

    test('YouTube 分离音轨被拒：自动与各档全部禁用，并带说明', () {
      final VideoQualityMenu menu = buildVideoQualityMenu(
        const VideoQualityMenuInput(
          isYoutube: true,
          youtubeLabels: <String>['1080p'],
          youtubeIndex: 0,
          separatedAudioRefused: true,
        ),
      );
      expect(menu.notice, t.video_quality_separated_audio_refused);
      expect(menu.choices, hasLength(2));
      expect(menu.choices.any((VideoQualityChoice c) => c.enabled), isFalse);
    });

    test('HLS：自动 + 各档；没有档位时为空菜单（不 loading）', () {
      final VideoQualityMenu menu = buildVideoQualityMenu(
        const VideoQualityMenuInput(hlsLabels: <String>['720p']),
      );
      expect(ids(menu), <String>['hls:auto', 'hls:0']);
      expect(menu.choiceById('hls:auto')!.label, t.video_quality_auto);

      final VideoQualityMenu empty = buildVideoQualityMenu(
        const VideoQualityMenuInput(),
      );
      expect(empty.sections, isEmpty);
      expect(empty.loading, isFalse);
    });
  });
}
