import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/dart_decl_ast.dart';

/// BUG-190 source guard（TODO-080/092）：字幕在 Fushi 一律走可点
/// [VideoSubtitleOverlay]（cue 同步 + 逐字查词），libmpv / media_kit 不该自己渲染
/// 任何字幕。本守卫锁定三处调用点不变量——它们都无法在无头 libmpv 下驱动真实
/// player，故用源码扫描守住「禁用内置渲染」的不变量（纯函数 map 本身由
/// video_mpv_config_test.dart 覆盖）：
///
/// 1. [VideoFushiPage] 的窗口侧与全屏路由侧两个 `Video(...)` 都把
///    `subtitleViewConfiguration` 设成 `SubtitleViewConfiguration(visible: false)`，
///    彻底关掉 media_kit 内置 `SubtitleView`（否则不可点字幕叠在 overlay 上 →
///    点字幕穿透 / 随机透明 / 横竖屏残留黑底）。
/// 2. [VideoPlayerController.load] 在 `setSubtitleTrack(no())` 之后注入
///    `buildSubtitleSuppressionProperties()`（sub-auto=no + sub-visibility=no），
///    根除「字幕轨异步就绪后被 mpv 自动重选」竞态。
/// 3. 图形 PGS 轨例外（[VideoPlayerController.selectEmbeddedGraphicTrack]）才重开
///    可见性（buildGraphicSubtitleVisibilityProperties），保住 BUG-122。
void main() {
  final DartSource page = DartSource.library(
    'lib/src/pages/implementations/video_fushi_page.dart',
  );
  final DartSource controller = DartSource.library(
    'lib/src/media/video/video_player_controller.dart',
  );

  test('both Video widgets set subtitleViewConfiguration visible:false', () {
    for (final String method in <String>[
      '_buildVideoBody',
      '_pushNeutralizedVideoFullscreen',
    ]) {
      final Expression view = callsNamed(page.body(method), 'Video').single;
      expect(
        sameCode(
          namedArgumentOf(view, 'subtitleViewConfiguration')!.toSource(),
          'const SubtitleViewConfiguration(visible: false)',
        ),
        isTrue,
        reason: '$method 必须禁止 media_kit 内置字幕，避免不可点的字幕叠在 overlay 上',
      );
    }
  });

  test('load() injects buildSubtitleSuppressionProperties after no()', () {
    final FunctionBody body = controller.body(
      'load',
      owner: 'VideoPlayerController',
    );
    final Expression disable = callsNamed(body, 'setSubtitleTrack').singleWhere(
      (Expression call) => countExpressions(call, 'SubtitleTrack.no()') == 1,
    );
    expect(
      callsNamed(body, 'applySubtitleMpvPropertiesToPlayer').any(
        (Expression call) =>
            call.offset > disable.end &&
            sameCode(
              call.toSource(),
              'applySubtitleMpvPropertiesToPlayer(player, buildSubtitleSuppressionProperties())',
            ),
      ),
      isTrue,
      reason: 'load 必须在清掉选中轨后注入 sub-auto=no + sub-visibility=no（BUG-190）',
    );
  });

  test('graphic PGS track reopens visibility (BUG-122 exception)', () {
    expect(
      countExpressions(
        controller.body('selectEmbeddedGraphicTrack'),
        'applySubtitleMpvPropertiesToPlayer(player, buildGraphicSubtitleVisibilityProperties())',
      ),
      1,
      reason: '图形 PGS 轨是字幕抑制的例外，选轨后必须重开 sub-visibility',
    );
  });
}
