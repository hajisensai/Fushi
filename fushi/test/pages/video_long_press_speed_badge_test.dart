// TODO-1154：长按倍速控制条跟随指针（B 站/YouTube 长按倍速气泡观感）。
//
// 旧行为：长按 2.0x 倍速提示走 volume_osd 的 _showOsd → 钉死画面左上角，不跟手。
// 修复：长按/拖动把指针 localPosition + 当前速度写入 _longPressSpeedBadge，视频 Stack
// 里挂一枚跟随徽章 [VideoLongPressSpeedBadge]，随指针移动、松手清空。
//
// widget 测试：直接断言徽章随 position 变化而跟随移动（真实手势在 headless 里驱动不了）。
// 源码守卫：锁住手势→notifier 的接线（start/move 写 localPosition、end 清空、Stack 挂层）。
import 'package:analyzer/dart/ast/ast.dart' show FunctionBody;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/video_long_press_speed_badge.dart';

import '../helpers/dart_decl_ast.dart';

void main() {
  group('VideoLongPressSpeedBadge（徽章跟随指针）', () {
    Widget wrap(Offset position, double speed) {
      return MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 800,
            height: 600,
            child: Stack(
              children: <Widget>[
                VideoLongPressSpeedBadge(
                  position: position,
                  speed: speed,
                  surfaceColor: Colors.black,
                  textColor: Colors.white,
                ),
              ],
            ),
          ),
        ),
      );
    }

    testWidgets('徽章渲染当前速度文案，随 position 等量跟随，且文字上移避让指针', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(wrap(const Offset(200, 300), 2.0));
      await tester.pump();

      expect(find.text('2.0x'), findsOneWidget);
      // 锚点盒随 Positioned(left/top) 精确落在 position（跟随的直接证据）。
      final Offset badgeA = tester.getCenter(
        find.byType(VideoLongPressSpeedBadge),
      );
      // 竖直上移避让：绘制出的文字中心在锚点上方（FractionalTranslation(-1.8) 作用到子树）。
      final Offset textA = tester.getCenter(find.text('2.0x'));
      expect(textA.dy, lessThan(300), reason: '徽章必须整体上移，避免被手指/光标遮挡');

      // 指针移动到新位置：徽章必须等量跟随（不再钉死原处）。
      await tester.pumpWidget(wrap(const Offset(520, 260), 2.5));
      await tester.pump();
      expect(find.text('2.5x'), findsOneWidget);
      final Offset badgeB = tester.getCenter(
        find.byType(VideoLongPressSpeedBadge),
      );
      // 中心随锚点等量平移：Δx=520-200=320，Δy=260-300=-40。
      expect(
        badgeB.dx - badgeA.dx,
        closeTo(320, 1.0),
        reason: '指针右移多少徽章跟随右移多少（证明跟手，而非固定 topLeft）',
      );
      expect(badgeB.dy - badgeA.dy, closeTo(-40, 1.0));
    });
  });

  group('源码守卫 (TODO-1154)', () {
    final DartSource page = DartSource.library(
      'lib/src/pages/implementations/video_fushi_page.dart',
    );

    test('长按起点和拖动更新跟随徽章，松手清空', () {
      void expectBadge(String handler, String speed) {
        final FunctionBody body = page.body(handler);
        expect(
          hasAssignment(
            body,
            '_longPressSpeedBadge.value',
            '(position: details.localPosition, speed: $speed)',
          ),
          isTrue,
          reason: handler,
        );
        expect(callsNamed(body, '_showOsd'), isEmpty, reason: handler);
      }

      expectBadge('_handleVideoLongPressStart', 'speed');
      expectBadge('_handleVideoLongPressMoveUpdate', 'snapped');
      expect(
        hasAssignment(
          page.body('_handleVideoLongPressEnd'),
          '_longPressSpeedBadge.value',
          'null',
        ),
        isTrue,
      );
    });

    test('视频 Stack 挂载跟随徽章层', () {
      expect(
        countExpressions(
          page.body('_buildVideoControlsInner'),
          '_buildLongPressSpeedBadgeOverlay()',
        ),
        1,
      );
    });
  });
}
