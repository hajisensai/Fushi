import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/ast_receiver.dart';
import '../helpers/dart_decl_ast.dart';

/// 视频页顶部浮层（OSD + 制卡结果卡）的定位守卫。
///
/// media_kit 跑不了 headless，全屏视频 + OSD 无法在 widget 测试里真实驱动，故把
/// 不变量钉在 `volume_osd.part.dart` 的接线点：
///
/// * TODO-1254：制卡提示锚在左上角，不居中遮挡画面（TODO-971 曾改成居中，用户报
///   「卡片已覆盖到『…』提示挡在屏幕正中」）。
/// * 用户 2026-11-22：上边距此前恒为「顶栏高 + 8」，顶栏收起后照样空着那段。改成随
///   顶栏显隐过渡（`_followTopChrome` → `noticeTopOffset`，与底部 toast 避让 chrome
///   同一个纯函数），顶栏收起时贴到安全区顶端。
/// * 制卡结果不再挤在 OSD 单槽里：经 `_showMineOsd` 进 [MineNoticeController] 队列，
///   由 `FushiMineNoticeStack` 画在 OSD 下方（处理中原地变结果、连续几张叠起来）。
void main() {
  final DartSource page = DartSource.library(
    'lib/src/pages/implementations/video_fushi_page.dart',
  );
  test('制卡结果经 _showMineOsd 进制卡队列，先过「制卡提示」开关', () {
    final FunctionBody land = page.body('_landVideoMine');
    expect(
      callsNamed(land, '_showMineOsd').whereType<MethodInvocation>().any((
        MethodInvocation call,
      ) {
        final NodeList<Argument> args = call.argumentList.arguments;
        return args.length >= 2 &&
            args.first.toSource() == 'described.message' &&
            args[1].toSource() == 'described.status';
      }),
      isTrue,
    );
    final FunctionBody body = page.body('_showMineOsd');
    final Statement check = singleStatement(
      body,
      'if (!MineNotices.shown(status)) return;',
    );
    final MethodInvocation show = callsNamed(body, 'show')
        .whereType<MethodInvocation>()
        .singleWhere(
          (MethodInvocation call) =>
              receiverOf(call)?.toSource() == '_mineNotices',
        );
    expect(check.end, lessThan(show.offset));
  });

  test('OSD 与制卡队列锚定左上角，不居中（TODO-1254）', () {
    final String body = page.bodyCode('_buildOsdOverlay');
    expect(body.contains('alignment: Alignment.topLeft'), isTrue);
    expect(body.contains('Alignment.center'), isFalse);
    expect(body.contains('FushiMineNoticeStack('), isTrue);
    expect(body.contains('anchor: MineNoticeStackAnchor.top'), isTrue);
    expect(
      page.bodyCode('_buildOsdCard').contains('Alignment.center'),
      isFalse,
    );
  });

  test('顶部浮层上边距随顶栏显隐过渡，不再恒避顶栏（用户 2026-11-22）', () {
    final String overlay = page.bodyCode('_buildOsdOverlay');
    expect(overlay.contains('_followTopChrome('), isTrue);
    expect(
      page.units.any(
        (CompilationUnit unit) => namedArgumentNodes(unit, 'top').any(
          (Expression value) =>
              sameCode(value.toSource(), '_videoButtonBarHeight + 8'),
        ),
      ),
      isFalse,
      reason: '写死的「顶栏高 + 8」顶栏收起后照样空着，不许回来',
    );
    final String follow = page.bodyCode('_followTopChrome');
    expect(follow.contains('_videoControlsVisible'), isTrue);
    expect(follow.contains('_videoControlsTransitionDuration'), isTrue);
    expect(follow, contains('VideoTopChromeFollower('));
    expect(follow, contains('holdControls: _holdTopChrome'));
    final String hold = page.bodyCode('_holdTopChrome');
    expect(hold, contains('_topChromeHolds.add(owner)'));
    expect(hold, contains('_topChromeHolds.remove(owner)'));
    expect(hold, contains('_pokeControlsVisible()'));
    expect(
      page.bodyCode('_syncControlsHold'),
      contains('_topChromeHolds.isNotEmpty'),
    );
    final String inset = page.bodyCode('_videoTopChromeInset');
    expect(inset.contains('noticeTopOffset('), isTrue);
    expect(inset.contains('presence: presence'), isTrue);
    // 角标与字幕转文字进度卡同一口径。
    for (final String sig in <String>[
      '_buildLoopCueBadgeOverlay',
      '_buildMineQueueBadgeOverlay',
    ]) {
      expect(
        callsNamed(page.body(sig), '_followTopChrome'),
        isNotEmpty,
        reason: sig,
      );
    }
  });
}
