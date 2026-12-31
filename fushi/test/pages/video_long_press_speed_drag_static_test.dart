import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/pages/implementations/video_fushi_page.dart';

import '../helpers/dart_decl_ast.dart';

/// 长按倍速可顺滑横向拖动连续调速（TODO-338）的守卫。
///
/// **根因**：长按倍速原本是二段式——[_handleVideoLongPressStart] 设固定加速速
/// （`_asbConfig.longPressSpeed`，如 2x），[_handleVideoLongPressEnd] 松手恢复原速；
/// 手势只绑 `onLongPressStart` / `onLongPressEnd`，**没有 `onLongPressMoveUpdate`**，
/// 故长按后横向拖动期间倍速纹丝不动，只能在松手那一刻看到结果。
///
/// **修法**：加 `onLongPressMoveUpdate` → [_handleVideoLongPressMoveUpdate]，以长按
/// 固定加速速为基准，把相对长按起点的横向位移（右正左负）按
/// [VideoFushiPage.longPressDragSpeedPerPixel] 线性映射、clamp 到 0.5..4.0、snap 到
/// 0.1x 步进，连续 setSpeed（不持久），松手恢复原速。
///
/// media_kit/libmpv 在测试宿主不可用，无法纯单测真实拖动手势，故守两层：
/// 1. 纯函数 [VideoFushiPage.longPressDragSpeedFor] 的映射 / clamp / snap 逻辑；
/// 2. 源码守卫：手势绑了 onLongPressMoveUpdate、handler 以基准速连续调速、松手清基准。
///
void main() {
  group('longPressDragSpeedFor — 横向位移→倍速映射', () {
    const double base = 2.0; // 长按固定加速速。

    test('零位移 → 维持基准速', () {
      expect(VideoFushiPage.longPressDragSpeedFor(base, 0), 2.0);
    });

    test('向右拖加速、向左拖减速（200px ≈ 1.0x）', () {
      // 右 200px → 2.0 + 1.0 = 3.0x。
      expect(VideoFushiPage.longPressDragSpeedFor(base, 200), 3.0);
      // 左 200px → 2.0 - 1.0 = 1.0x。
      expect(VideoFushiPage.longPressDragSpeedFor(base, -200), 1.0);
    });

    test('snap 到 0.1x 步进（避免每像素抖动）', () {
      // 右 36px → 2.0 + 0.18 = 2.18 → snap 2.2（向上）。
      expect(VideoFushiPage.longPressDragSpeedFor(base, 36), 2.2);
      // 右 24px → 2.0 + 0.12 = 2.12 → snap 2.1（向下）。
      expect(VideoFushiPage.longPressDragSpeedFor(base, 24), 2.1);
    });

    test('clamp 到 0.5..4.0（拖过界不溢出）', () {
      expect(
        VideoFushiPage.longPressDragSpeedFor(base, 100000),
        VideoFushiPage.longPressDragMaxSpeed,
      );
      expect(
        VideoFushiPage.longPressDragSpeedFor(base, -100000),
        VideoFushiPage.longPressDragMinSpeed,
      );
    });

    test('上下限常量取值（0.5 / 4.0）', () {
      expect(VideoFushiPage.longPressDragMinSpeed, 0.5);
      expect(VideoFushiPage.longPressDragMaxSpeed, 4.0);
    });
  });

  group('源码接线守卫', () {
    final DartSource page = DartSource.library(
      'lib/src/pages/implementations/video_fushi_page.dart',
    );

    test('长按三段回调绑定在同一个手势组件上', () {
      final Map<String, Expression> args = page.namedArgumentsOfCallWith(
        page.body('_buildVideoControlsInner'),
        'onLongPressMoveUpdate',
        '_handleVideoLongPressMoveUpdate',
      );
      expect(
        args['onLongPressStart']?.toSource(),
        '_handleVideoLongPressStart',
      );
      expect(args['onLongPressEnd']?.toSource(), '_handleVideoLongPressEnd');
    });

    test('长按起点记录基准速，横向位移连续调速，松手恢复原速', () {
      expect(
        hasAssignment(
          page.body('_handleVideoLongPressStart'),
          '_longPressDragBaseSpeed',
          'speed',
        ),
        isTrue,
      );
      final FunctionBody move = page.body('_handleVideoLongPressMoveUpdate');
      final Statement base = singleStatement(
        move,
        'final double? base = _longPressDragBaseSpeed;',
      );
      final Statement guard = singleStatement(
        move,
        'if (base == null) return;',
      );
      final Expression snapped = variableInitializerIn(move, 'snapped');
      expect(base.end, lessThan(guard.offset));
      expect(guard.end, lessThan(snapped.offset));
      expect(
        sameCode(
          snapped.toSource(),
          'VideoFushiPage.longPressDragSpeedFor(base, details.localOffsetFromOrigin.dx)',
        ),
        isTrue,
      );
      // BUG-965：拖动热路径不落盘，也不触发全页重建。
      expect(
        countExpressions(
          move,
          '_setSpeed(snapped, persist: false, rebuild: false)',
        ),
        1,
      );
      final FunctionBody end = page.body('_handleVideoLongPressEnd');
      expect(hasAssignment(end, '_longPressDragBaseSpeed', 'null'), isTrue);
      expect(countExpressions(end, '_setSpeed(previous, persist: false)'), 1);
    });
  });
}
