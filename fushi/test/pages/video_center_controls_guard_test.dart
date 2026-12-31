import 'package:analyzer/dart/ast/ast.dart';
// 视频画面中央控制行的形态守卫（shishamo 反馈「m3e 播放器中间这个太挡视野」）：
// 桌面主题（含桌面触屏模式）中央不挂任何键——底栏已有同一组 −10s / 播放暂停 /
// +10s；移动端只在暂停时画一个无底板的小播放图标，不再有 96dp 大圆块 + ±10s。

import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';

void main() {
  final DartSource page = DartSource.library(
    'lib/src/pages/implementations/video_fushi_page.dart',
  );
  final FunctionBody center = page.body('_m3eCenterControlsBar');
  test('desktop theme passes desktop: true, mobile theme desktop: false', () {
    for (final String platform in <String>['desktop', 'mobile']) {
      final FunctionBody theme = page.body('_${platform}ControlsTheme');
      final Expression primary = namedArgumentIn(theme, 'primaryButtonBar');
      expect(
        sameCode(
          primary.toSource(),
          'skin.centerControls(this, controller, desktop: ${platform == "desktop"})',
        ),
        isTrue,
        reason: platform,
      );
    }
  });

  test('desktop / mini density return an empty center row', () {
    final IfStatement gate = nodesOf<IfStatement>(center).singleWhere(
      (IfStatement branch) => sameCode(
        branch.expression.toSource(),
        'desktop || !_controlsDensity.showBottomButtonBar',
      ),
    );
    expect(
      hasStatement(gate.thenStatement, 'return const <Widget>[];'),
      isTrue,
    );
  });

  test('Apple chrome never puts anything in the center row', () {
    for (final String skin in <String>['M3e', 'Apple']) {
      final String method = page.declarationCode(
        'centerControls',
        owner: '_Video${skin}ChromeSkin',
      );
      final String target = skin == 'M3e'
          ? 's._m3eCenterControlsBar(controller, desktop: desktop)'
          : 'const <Widget>[]';
      expect(
        sameCode(
          method,
          'List<Widget> centerControls(_VideoFushiPageState s, VideoPlayerController controller, {required bool desktop}) => $target;',
        ),
        isTrue,
        reason: skin,
      );
    }
  });

  test('mobile center row is the paused-only hint, no big plate or ±10s', () {
    final String body = page.code(center);
    expect(body, contains('VideoCenterPausedHint('));
    expect(body, contains('if (controller.isPlaying) return'));
    expect(body, isNot(contains('VideoM3ePlayPauseButton(')));
    expect(body, isNot(contains('VideoM3eSeekButton(')));
    expect(body, isNot(contains('VideoM3ePlayButtonStyle.translucent')));
  });
}
