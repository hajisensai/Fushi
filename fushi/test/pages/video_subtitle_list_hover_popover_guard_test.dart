import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';

/// 源码守卫：**hover 触发**的音量/倍速轻浮层不得关闭 push-aside 字幕列表（BUG-792）。
///
/// 根因：桌面默认控制布局把 volume + speed 放进 `bottomRight` 槽紧挨 fullscreen；
/// `_controlPopoverAnchor` 给这些按钮包了 `MouseRegion`，**hover（onEnter）** 即调
/// `_showControlPopover`。而 `_showControlPopover` 曾沿用 `_showVideoSidePanel` 的
/// 「开任何浮层就关 push-aside 字幕列表」互斥假设，无条件 `_subtitleListVisible.value = false`。
/// 但轻浮层落点被 `resolveVideoControlPopoverPlacement` clamp 在 `playerBounds`（字幕列表
/// 推开后已窄化的视频列）内，几何上不与右侧字幕栏重叠——鼠标划过右下角图标去够全屏时
/// 就把字幕列表误关了。
///
/// 修复：`_showControlPopover` 移除对 `_subtitleListVisible` 的强制关闭（与 BUG-371 对
/// 三处控制条门控的处理一致）。真正遮挡右栏、需互斥关字幕列表的是**点击**触发的 overlay
/// 面板 `_showVideoSidePanel`（保留）。本守卫锁死二者语义差异不被回改。
///
/// media_kit 在 headless test 跑不起真视频 widget，故断言源码层的互斥路由。
void main() {
  final DartSource page = DartSource.library(
    'lib/src/pages/implementations/video_fushi_page.dart',
  );

  bool closesList(String method) =>
      hasAssignment(page.body(method), '_subtitleListVisible.value', 'false');

  test(
    'BUG-792：_showControlPopover 不得关闭 push-aside 字幕列表（hover 触发的轻浮层与字幕列表共存）',
    () {
      expect(
        closesList('_showControlPopover'),
        isFalse,
        reason: 'hover 触发的音量/倍速轻浮层几何上不遮挡右侧字幕栏，不得把 push-aside 字幕列表弄没',
      );
    },
  );

  test('对照锚定：点击触发的 overlay 面板 _showVideoSidePanel 仍互斥关闭字幕列表（遮挡右栏合理）', () {
    expect(
      closesList('_showVideoSidePanel'),
      isTrue,
      reason: 'overlay 面板 centerRight 遮挡右栏，开它时应关闭字幕列表',
    );
  });

  test(
    '回归锚定：轻浮层由 _controlPopoverAnchor 的 MouseRegion.onEnter（hover）触发 _showControlPopover',
    () {
      final Expression region = callsNamed(
        page.body('_controlPopoverAnchor'),
        'MouseRegion',
      ).single;
      final Expression enter = namedArgumentOf(region, 'onEnter')!;
      expect(
        callsNamed(enter, '_showControlPopover'),
        isNotEmpty,
        reason: 'onEnter 必须打开轻浮层，不能由 onHover 或 onExit 的调用顶替',
      );
    },
  );
}
