import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';

/// video_subtitle_list_panel 组合并守卫（守卫审计合并产物；断言零丢弃）：
/// - 单标题：原 video_subtitle_list_double_title_guard_test.dart 并入；
/// - 打开列表保留控制条：原 video_subtitle_list_keeps_controls_guard_test.dart 并入。
/// （同组 video_subtitle_jump_list_guard_test.dart / video_subtitle_list_push_aside_guard_test.dart
/// 经对抗核查维持独立文件，未并入。）
///
/// ── 单标题（BUG-245 / TODO-280；TODO-314 改 push-aside 后续守）──
/// 根因（BUG-245 原文）：overlay side-panel 系统曾对除 settings 外所有面板套
/// [VideoTranslucentSidePanel]（自带标题栏），而字幕列表的 [VideoSubtitleJumpPanel] 自带
/// 完整 header → 双标题。
///
/// TODO-314：字幕列表已整体改 push-aside（不再走 overlay），由 [_subtitleJumpSidePanel] /
/// [_videoWithSubtitlePanel] 直接渲染 [VideoSubtitleJumpPanel]（自带 header），不再被
/// [VideoTranslucentSidePanel] 套壳。本守卫改为锁 push-aside 面板**直接**渲染
/// VideoSubtitleJumpPanel、不二次套外壳标题栏，延续「单标题」不变量。
///
/// media_kit controls 跑不了 headless，故锁源码结构不变量（与既有 video 守卫范式一致）。
///
/// ── 打开字幕列表保留控制条（BUG-371）──
/// 打开字幕跳转列表（push-aside 侧栏）时，左/右控制按钮应**继续可见可用**，不再被强制
/// 隐藏。字幕列表是 `Row[Expanded(video), 面板列]`（TODO-314），把画面挤窄到左侧、不遮挡
/// 叠在画面上的控制层/rail，故打开它时不应压制控制条。
///
/// 用户：「字幕列表只是侧边栏，左边的按钮应该还可以换出（仍可用）」。
///
/// 三处抑制门控不含 _subtitleListVisible 的反向断言在
/// video_side_panel_suppress_controls_guard_test.dart；本文件补 `_toggleSubtitleJumpList`
/// 打开分支不再主动收起控制条（`_markControlsVisible(false)`）的不变量。
void main() {
  final DartSource page = DartSource.library(
    'lib/src/pages/implementations/video_fushi_page.dart',
  );

  test('push-aside 字幕面板直接渲染 VideoSubtitleJumpPanel（自带 header，不双标题）', () {
    final FunctionBody panel = page.body('_subtitleJumpSidePanel');
    final FunctionBody builder = page.body('_buildSubtitleJumpPanel');
    expect(callsNamed(panel, '_buildSubtitleJumpPanel'), isNotEmpty);
    expect(callsNamed(builder, 'VideoSubtitleJumpPanel'), isNotEmpty);
    for (final FunctionBody body in <FunctionBody>[panel, builder]) {
      expect(
        callsNamed(body, 'VideoTranslucentSidePanel'),
        isEmpty,
        reason: '字幕面板不应再被 VideoTranslucentSidePanel 套一层标题栏（BUG-245）',
      );
    }
  });

  test(
    '字幕列表已无 overlay 路径（不再走 _buildVideoSidePanelContent 的 subtitleList 分支）',
    () {
      expect(
        countExpressions(
          page.body('_buildVideoSidePanelContent'),
          '_VideoSidePanelKind.subtitleList',
        ),
        0,
      );
    },
  );

  test('_toggleSubtitleJumpList 打开分支不再 _markControlsVisible(false)', () {
    final FunctionBody toggle = page.body('_toggleSubtitleJumpList');
    expect(
      hasAssignment(toggle, '_subtitleListVisible.value', 'true'),
      isTrue,
      reason: '打开分支仍应置 _subtitleListVisible = true（push-aside 入口）',
    );
    expect(
      countExpressions(toggle, '_markControlsVisible(false)'),
      0,
      reason: 'BUG-371：push-aside 字幕列表不遮控制条，左/右按钮应继续可见可用',
    );
  });
}
