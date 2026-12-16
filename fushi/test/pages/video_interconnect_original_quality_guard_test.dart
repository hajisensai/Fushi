import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_guard.dart';
import 'video_fushi_page_source_corpus.dart';

/// 反馈 uaBRMzK_WM：画质菜单要有「原画」，选了就永不转码、自适应不接管。
///
/// 播放页在 headless test 里跑不起 media_kit（见
/// video_remote_default_subtitle_failure_guard_test），接线用源码守卫钉住；选档与
/// 取流语义本身由 `test/sync/interconnect_auto_quality_link_test.dart`（真 host +
/// 真 client）覆盖。
void main() {
  late String src;
  setUpAll(() => src = maskComments(readVideoFushiSource()));

  String methodBody(String signature) {
    final int start = src.indexOf(signature);
    expect(start, greaterThan(-1), reason: '缺少 $signature');
    final int end = src.indexOf('\n  }\n', start);
    expect(end, greaterThan(start));
    return src.substring(start, end);
  }

  // 「来源声明支持才列原画、原画行的下标是 kRemoteVideoQualityOriginal」由
  // buildVideoQualityMenu 决定，行为在 test/media/video/video_quality_menu_test.dart；
  // 这里钉页面把来源的声明喂进菜单，侧栏渲染的正是这份菜单。
  test('服务端档位面板在来源声明支持时列出「原画」行', () {
    // 菜单按入口捕获的那一集出（episode_session_threading），签名带本集状态。
    final String snapshot = methodBody(
      'VideoQualityMenu _qualityMenuSnapshot(VideoEpisodeState episode)',
    );
    expect(snapshot, contains('offersOriginal: server.offersOriginalQuality,'));
    final String panel = methodBody('Widget _buildQualitySidePanelBody(');
    expect(panel, contains('_qualityMenuSnapshot(_episode)'));
  });

  test('选「原画」写进 client，且被当作显式选档（自适应停）', () {
    final String sw = methodBody(
      'Future<void> _switchMediaServerQuality(int index)',
    );
    expect(sw, contains('kRemoteVideoQualityOriginal'));
    expect(sw, contains('if (target != kRemoteVideoQualityAuto) {'));
    // 旧写法 `index < 0 ? -1 : index` 会把原画哨兵抹成自动。
    expect(sw.contains('final int target = index < 0 ? -1 : index;'), isFalse);
  });

  test('自适应只在「自动」时接管：判据是 == 自动，而不是 < 0', () {
    final String restart = methodBody('void _restartAdaptiveQuality()');
    expect(
      restart,
      contains('client.qualityPresetIndex != kRemoteVideoQualityAuto'),
    );
    final String tick = methodBody('void _tickAdaptiveQuality()');
    expect(
      tick,
      contains('client.qualityPresetIndex != kRemoteVideoQualityAuto'),
    );
    expect(tick.contains('client.qualityPresetIndex >= 0'), isFalse);
  });

  test('自适应升到原画时 OSD 报「原画」而不是「自动」', () {
    final String apply = methodBody('Future<void> _applyAdaptiveQuality(');
    expect(apply, contains('kRemoteVideoQualityOriginal'));
    expect(apply, contains('_mediaServerQualityLabel('));
  });

  test('自适应换档是可回滚事务：失败时共享档位回到原值（BUG-4460）', () {
    final String apply = methodBody('Future<void> _applyAdaptiveQuality(');
    expect(apply, contains('runAdaptiveQualitySwitch('));
    // 旧写法：先把目标档写进共享状态再重载，重载失败也不回退。
    expect(
      apply.contains('client.adaptiveQualityIndex = decision.targetIndex'),
      isFalse,
    );
  });
}
