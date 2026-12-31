import 'package:analyzer/dart/ast/ast.dart' show Expression;
import 'package:test/test.dart';

import '../helpers/dart_decl_ast.dart';

/// TODO-1073 / BUG-498 源码守卫（vendored media_kit 补丁，移动版 material.dart）：
/// 「单击唤控制栏」的 tap 命中区必须覆盖**整个画面**，与防边缘误触竖滑的
/// 16px + [subtitleVerticalShiftOffset] 拖动 buffer **解耦**。
///
/// 根因（修前）：单一手势层 `Positioned.fill(bottom: 16.0 + subtitleVerticalShiftOffset)`
/// 把 `onTap`（toggle 控制栏）与拖动识别器揂在同一层。该底部内缩（屏底 80–130+px）
/// 本只为不劫持边缘竖滑，却把 `onTap` 命中区也从底部缩上去 → 控制栏隐藏时点画面
/// 底部/右下角落在死区、唤不出控制栏（Fushi 外层 Listener 移动端不自做 toggle，
/// 靠 translucent 下探到本 fork，因此死区无人兜底）。
///
/// 修法：拆成两层——① 全画面 tap/long-press/double-tap 层（无 bottom 内缩，承载
/// `onTap: onTap`）；② 仅拖动识别器的 inset 层（保留 `bottom: 16.0 + ...` 边缘
/// buffer）。关键是 inset 拖动层必须嵌在全画面 tap 层内部，形成同一条 hit-test
/// 父子路径；若作为 Stack 上层 sibling，即使标 `HitTestBehavior.translucent`，
/// Stack 也不会继续命中下方 tap sibling，画面中部单击会被截断。
///
/// 真实竞技场时序 / 命中几何 headless 跑不了，故锁 vendored 源码结构不变量。
void main() {
  final controls = DartSource.file(
    '../third_party/media_kit_video/lib/media_kit_video_controls/src/controls/material.dart',
  );
  final build = controls.body('build', owner: '_MaterialVideoControlsState');
  final layers = callsNamed(
    build,
    'Positioned',
  ).where((e) => e.toSource().startsWith('Positioned.fill('));
  final Expression tap = callsNamed(build, 'GestureDetector').singleWhere(
    (e) => namedArgumentOf(e, 'onTap')?.toSource() == '_handleSurfaceTap',
  );
  late final Expression drag = layers.singleWhere(
    (e) =>
        namedArgumentOf(e, 'bottom')?.toSource() ==
        '16.0 + subtitleVerticalShiftOffset',
  );

  test('全画面 tap 层不施加底部内缩', () {
    final layer = layers.singleWhere(
      (e) => identical(namedArgumentOf(e, 'child'), tap),
    );
    expect(namedArgumentOf(layer, 'bottom'), isNull);
  });
  test('边缘拖动 buffer 迁到独立 inset 拖动层', () {
    final String dragLayer = drag.toSource();
    expect(
      dragLayer.contains('onHorizontalDragUpdate'),
      isTrue,
      reason: 'inset 层必须承载横向拖动识别器',
    );
    expect(
      dragLayer.contains('onVerticalDragUpdate'),
      isTrue,
      reason: 'inset 层必须承载竖向拖动识别器',
    );
    expect(
      dragLayer.contains('onTap: _handleSurfaceTap'),
      isFalse,
      reason: 'TODO-1073：tap 已迁到全画面层，inset 拖动层不得再承载 onTap',
    );

    // inset 拖动层在全画面 tap 层内部；保留 translucent 让它在自身无实绘内容处
    // 仍加入竞技场，父级 tap detector 也会同时在 hit-test 路径里。
    expect(
      dragLayer.contains('behavior: HitTestBehavior.translucent'),
      isTrue,
      reason: 'TODO-1073：inset 拖动层应保留 translucent，以便与父级 tap detector 同场仲裁',
    );
  });

  test('inset 拖动层必须嵌在全画面 tap 层内部，而不是作为上层 sibling 截断 hit test', () {
    expect(
      callsNamed(tap, 'Positioned'),
      contains(same(drag)),
      reason:
          'Flutter Stack hit test 命中上层子节点后不会继续命中后面的 sibling；'
          'inset 拖动层若作为 full-screen onTap 层之上的 sibling，会挡住画面中部 tap，'
          '导致 iOS 只能在 inset 外的上下边缘唤出控制栏。',
    );
  });
}
