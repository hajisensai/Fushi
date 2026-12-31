import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';

/// BUG-374 源码守卫（vendored media_kit 补丁）：桌面控制条的「点画面播放/暂停」
/// （`playAndPauseOnTap`）必须把 `playOrPause()` 执行在 **`onTap`**（手势竞技场裁决后、
/// 仅当本 GestureDetector 胜出才触发），而非 **`onTapDown`**（指针落下即触发、不等裁决）。
///
/// 根因：原实现把 `playOrPause()` 绑在 `onTapDown`。点叠在画面上的控制按钮**边缘/内边距**
/// 时，按钮 tap recognizer 与这个祖先 GestureDetector 同时进竞技场，祖先 `onTapDown` 抢先
/// 执行 `playOrPause()`（onTapDown 不等竞技场裁决谁最终赢），导致「点按钮边缘」既按了按钮
/// 又误触发播放/暂停。改在 `onTap` 执行：按钮（或任何后代 tap recognizer）认领该 tap 时，
/// 祖先 `onTap` 不会触发，消除穿透；`onTapDown` 退化为只记录该 tap 是否落在播放/暂停可触发
/// 区域（避开底部进度条区），由 `onTap` 消费。
///
/// 真实手势竞技场时序跑不了 headless，故锁 vendored 源码结构不变量。
void main() {
  final DartSource desktop = DartSource.file(
    '../third_party/media_kit_video/lib/media_kit_video_controls/src/controls/material_desktop.dart',
  );
  // 触屏分流补丁（Surface）后，点击层搬进了 MaterialDesktopTapRouter：
  // onTapDown 只记资格 + 指针类型，onTap 才按 resolveDesktopControlsTap 决定动作。
  final DartSource router = DartSource.file(
    '../third_party/media_kit_video/lib/media_kit_video_controls/src/controls/widgets/desktop_tap_router.dart',
  );

  const String owner = '_MaterialDesktopTapRouterState';
  const String controls = '_MaterialDesktopVideoControlsState';

  test('动作执行在 onTap（竞技场裁决后），onTapDown 只记录资格', () {
    final Expression detector = callsNamed(
      router.body('build', owner: owner),
      'GestureDetector',
    ).single;
    final Expression down = namedArgumentOf(detector, 'onTapDown')!;
    final Expression tap = namedArgumentOf(detector, 'onTap')!;
    final Expression up = namedArgumentOf(detector, 'onTapUp')!;
    expect(down.end, lessThan(tap.offset));
    expect(tap.end, lessThan(up.offset));
    expect(up.toSource(), 'widget.onTapUp');
    expect(down.toSource(), startsWith('!tapEnabled'));
    expect(tap.toSource(), startsWith('!tapEnabled'));
    final String tapDownBlock = router.code(down);
    expect(
      tapDownBlock.contains('onAction('),
      isFalse,
      reason: 'BUG-374：onTapDown 不得执行动作（抢跑穿透）',
    );
    expect(
      tapDownBlock.contains('_playPauseTapEligible ='),
      isTrue,
      reason: 'onTapDown 应只记录 _playPauseTapEligible 资格',
    );
    expect(
      tapDownBlock.contains('_tapKind = details.kind'),
      isTrue,
      reason: 'onTapDown 应记录指针类型供 onTap 分流',
    );

    // onTap 块（onTap..onTapUp）才是裁决后决定并执行动作的地方。
    final String onTapBlock = router.code(tap);
    expect(
      onTapBlock.contains('resolveDesktopControlsTap('),
      isTrue,
      reason: 'onTap 必须经 resolveDesktopControlsTap 决定动作',
    );
    expect(
      onTapBlock.contains('_playPauseTapEligible'),
      isTrue,
      reason: 'onTap 应读 _playPauseTapEligible',
    );
    expect(
      onTapBlock.contains('widget.onAction(action)'),
      isTrue,
      reason: 'onTap 才把动作交给控制条 State',
    );
  });

  test('控制条 State 把 playOrPause 动作落到 player.playOrPause()', () {
    final FunctionBody build = desktop.body('build', owner: controls);
    final Expression layer = callsNamed(
      build,
      'MaterialDesktopTapRouter',
    ).single;
    expect(namedArgumentNodes(build, 'child'), contains(same(layer)));
    final Expression action = namedArgumentOf(layer, 'onAction')!;
    final Expression region = namedArgumentOf(layer, 'isInPlayPauseRegion')!;
    expect(region.end, lessThan(action.offset));
    expect(action.end, lessThan(namedArgumentOf(layer, 'onTapUp')!.offset));
    expect(action.toSource(), '_runTapAction');
    expect(
      desktop.bodyCode('_runTapAction', owner: controls),
      contains('player.playOrPause()'),
      reason: '鼠标单击播放/暂停行为不得丢失',
    );
    final String routerBlock = desktop.code(region);
    expect(
      routerBlock.contains('VideoControlsChromeRegion.hitsRegion('),
      isTrue,
      reason: '播放/暂停资格须排除控件区（进度条、底栏及其空隙）',
    );
  });

  test('路由 State 持有 _playPauseTapEligible 字段', () {
    expect(
      router
          .declarationCode('_playPauseTapEligible', owner: owner)
          .contains('bool _playPauseTapEligible = false;'),
      isTrue,
      reason: '需有 onTapDown→onTap 之间传递资格的实例字段',
    );
  });
}
