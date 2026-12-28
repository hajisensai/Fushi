import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter/services.dart' hide ModifierKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/shortcuts/input_binding.dart';
import 'package:fushi/src/shortcuts/shortcut_action.dart';
import 'package:fushi/src/shortcuts/shortcut_defaults.dart';

import '../helpers/dart_decl_ast.dart';

void main() {
  final DartSource page = DartSource.library(
    'lib/src/pages/implementations/video_fushi_page.dart',
  );

  final Expression actions = callsNamed(
    page.body('_buildVideoShortcutActions'),
    'VideoPlayerShortcutActions',
  ).single;
  final Expression panel = callsNamed(
    page.body('_buildSubtitleJumpPanel'),
    'VideoSubtitleJumpPanel',
  ).single;

  test('字幕列表走 push-aside（把画面挤左），不再 overlay 浮层遮挡也不回旧阻塞弹窗（TODO-314）', () {
    final FunctionBody toggle = page.body('_toggleSubtitleJumpList');
    expect(
      page.declarationCode('_subtitleListVisible'),
      contains('final ValueNotifier<bool> _subtitleListVisible'),
    );
    expect(
      page.declarationCode('_videoWithSubtitlePanel'),
      contains('Widget _videoWithSubtitlePanel('),
    );
    expect(
      countExpressions(toggle, '_subtitleListVisible.value'),
      greaterThan(0),
    );
    expect(
      countExpressions(
        toggle,
        '_showVideoSidePanel(_VideoSidePanelKind.subtitleList)',
      ),
      0,
    );
    expect(identifiersIn(toggle), isNot(contains('showModalBottomSheet')));
  });

  test('字幕列表入口由右侧 action rail 和自定义控制层承载', () {
    expect(
      countExpressions(
        page.body('_buildVideoControlsInner'),
        '_buildVideoSideActionRail(controller)',
      ),
      greaterThan(0),
    );
    expect(
      countExpressions(
        page.body('_buildVideoSideActionRail'),
        'Alignment.centerRight',
      ),
      greaterThan(0),
    );
    final SwitchMember subtitle =
        nodesOf<SwitchMember>(
          page.body('_activateVideoControlButton'),
        ).singleWhere(
          (SwitchMember member) =>
              countExpressions(member, 'VideoControlButton.subtitleList') > 0,
        );
    expect(callsNamed(subtitle, '_toggleSubtitleJumpList'), isNotEmpty);
  });

  test('点句调 skipToCue，复用现成 seek，不绕开播放器契约', () {
    expect(
      page.declarationCode('_handleSubtitleJumpTap'),
      contains('void _handleSubtitleJumpTap(AudioCue cue)'),
    );
    expect(
      countExpressions(
        page.body('_handleSubtitleJumpTap'),
        '_controller?.skipToCue(cue)',
      ),
      greaterThan(0),
      reason: '点句必须 skipToCue 到该 cue 起点',
    );
    expect(
      namedArgumentOf(panel, 'onTapCue')?.toSource(),
      '_handleSubtitleJumpTap',
    );
  });

  test('L 键映射到打开字幕列表，未撞既有按键', () {
    expect(
      ShortcutDefaults.forPlatform(
        TargetPlatform.windows,
      )[ShortcutAction.videoToggleSubtitleList]!.keyboardBindings.contains(
        const InputBinding(key: LogicalKeyboardKey.keyL),
      ),
      isTrue,
      reason: '裸 L 键未绑定到 videoToggleSubtitleList 默认键',
    );

    final DartSource shortcuts = DartSource.file(
      'lib/src/media/video/video_player_shortcuts.dart',
    );
    final MapLiteralEntry binding =
        nodesOf<MapLiteralEntry>(
          shortcuts.body('videoActionCallbacks'),
        ).singleWhere(
          (MapLiteralEntry entry) =>
              entry.key.toSource() == 'ShortcutAction.videoToggleSubtitleList',
        );
    expect(binding.value.toSource(), 'actions.toggleSubtitleList');
    final Expression callback = namedArgumentOf(actions, 'toggleSubtitleList')!;
    expect(
      countExpressions(
        callback,
        '_runWhenImmersiveAllowsShortcuts(_toggleSubtitleJumpList)',
      ),
      1,
    );
  });

  test('Esc 优先关 push-aside 字幕列表 / 浮层，再退页或退全屏（TODO-314）', () {
    // BUG-1862：层序判定收进纯函数 `topVideoForegroundLayer`，执行收进
    // `_dismissTopForegroundLayer`，键盘 Esc / [PopScope] 系统返回键 / 手柄 B 共用同一
    // 份（此前 [PopScope] 那条只关词典浮层，侧栏开着按 Esc 会直接退掉整页）。这里断言
    // 的行为没变：字幕列表比侧栏更前台，两者都排在退页之前。
    // 执行体已抽成具名方法 [_handleVideoEscapeAction]（整张动作表里唯一不需要
    // VideoPlayerController 的动作，加载态下键盘 / 手柄要能绕开表单独调到它）。

    expect(
      namedArgumentOf(actions, 'escape')?.toSource(),
      '_handleVideoEscapeAction',
    );
    final FunctionBody escape = page.body('_handleVideoEscapeAction');
    expect(
      callsNamed(escape, '_dismissTopForegroundLayer').single.offset,
      lessThan(callsNamed(escape, '_handleBackOrExit').single.offset),
      reason: 'Esc 关前台层必须排在退页之前',
    );
    final FunctionBody dismiss = page.body('_dismissTopForegroundLayer');
    final Expression table = callsNamed(
      dismiss,
      'topVideoForegroundLayer',
    ).single;
    final Expression list = namedArgumentOf(table, 'subtitleListVisible')!;
    final Expression side = namedArgumentOf(table, 'sidePanelOpen')!;
    expect(list.toSource(), '_subtitleListVisible.value');
    expect(side.toSource(), '_videoSidePanel.value != null');
    expect(list.offset, lessThan(side.offset));
    expect(
      callsNamed(dismiss, '_toggleSubtitleJumpList').single.offset,
      lessThan(callsNamed(dismiss, '_hideVideoSidePanel').single.offset),
      reason: '层级表未按层序关侧栏',
    );
  });

  test('一体式字幕侧栏只剩「全部 / 收藏」两档，无制卡勾选框', () {
    final CompilationUnit sidebar = DartSource.file(
      'lib/src/media/video/video_subtitle_jump_panel.dart',
    ).unit;
    expect(
      countExpressions(sidebar, 'VideoSubtitleListFilter.all'),
      greaterThan(0),
    );
    expect(
      countExpressions(sidebar, 'VideoSubtitleListFilter.favorites'),
      greaterThan(0),
    );
    expect(countExpressions(sidebar, 'VideoSubtitleListFilter.selected'), 0);
    expect(callsNamed(sidebar, 'Checkbox'), isEmpty);
    for (final CompilationUnit unit in page.units) {
      final String code = page.code(unit);
      expect(code, isNot(contains('isCueSelectedForCard')));
      expect(code, isNot(contains('onToggleCueSelection')));
    }
  });
}
