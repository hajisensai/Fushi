import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';

void main() {
  // BUG-120: 全屏下切集黑屏 00:00 + 左上标题不刷新。根因 = media_kit 全屏是推到根
  // navigator 的独立路由，进入时快照捕获当时的 VideoController 实例与控制条主题（含
  // 标题字符串），页面 setState 不重建全屏路由。①换集每次 dispose+new VideoController
  // 让全屏路由绑在旧实例上 → 黑屏；②标题字符串固定进 theme 快照 → 不刷新。根因修=
  // 复用 Player/VideoController（player.open 换片）+ 标题走 ValueNotifier/ValueListenableBuilder。
  // 全屏黑屏与真实 libmpv 渲染 headless 不可复现，用源码守卫锁住关键接线防回归。
  final DartSource page = DartSource.library(
    'lib/src/pages/implementations/video_fushi_page.dart',
  );
  const String state = '_VideoFushiPageState';

  test(
    'load() reuses Player/VideoController across episodes (no recreate)',
    () {
      final DartSource controller = DartSource.library(
        'lib/src/media/video/video_player_controller.dart',
      );
      final FunctionBody load = controller.body(
        'load',
        owner: 'VideoPlayerController',
      );
      expect(
        variableInitializerIn(load, 'player').toSource(),
        '_player ?? Player()',
        reason: '换集必须复用同一 Player，仅首次走默认安全构造（BUG-120）',
      );
      expect(
        countExpressions(load, '_player?.dispose()'),
        0,
        reason: 'load() 内不应 dispose 旧 player，否则全屏路由的 VideoController 会失效',
      );
      final Expression create = callsNamed(load, 'VideoController').single;
      expect(
        nodesOf<IfStatement>(load).any(
          (IfStatement branch) =>
              sameCode(branch.expression.toSource(), '_player == null') &&
              callsNamed(
                branch.thenStatement,
                'VideoController',
              ).contains(create),
        ),
        isTrue,
        reason: 'VideoController 只能在 _player 为空时创建一次',
      );
    },
  );

  test('top bar title is reactive via ValueListenable (fullscreen-safe)', () {
    expect(
      page.declarationCode(
        '_titleNotifier',
        owner: state,
        kind: DeclKind.field,
      ),
      contains('ValueNotifier<String?> _titleNotifier'),
    );
    expect(
      hasAssignment(
        page.body('_applyLoad', owner: state),
        '_titleNotifier.value',
        'title',
      ),
      isTrue,
    );
    expect(
      hasStatement(
        page.body('dispose', owner: state),
        '_titleNotifier.dispose();',
      ),
      isTrue,
    );

    // 桌面与移动共用皮肤入口。旧计数把 _topBarTitle 的声明算成了第二处调用。
    for (final bool desktop in <bool>[true, false]) {
      final FunctionBody theme = page.body(
        desktop ? '_desktopControlsTheme' : '_mobileControlsTheme',
      );
      expect(
        countExpressions(
          theme,
          'skin.topButtonBar(this, controller, layout, desktop: $desktop)',
        ),
        1,
      );
    }
    final Expression slots = callsNamed(
      page.body('_m3eTopButtonBar'),
      'VideoTopBarSlots',
    ).single;
    expect(namedArgumentOf(slots, 'title')?.toSource(), '_topBarTitle()');
    final Expression m3e = callsNamed(
      page.body('_topBarTitle'),
      '_m3eTopBarTitle',
    ).single;
    expect(
      namedArgumentOf(m3e, 'alignment')?.toSource(),
      contains('AlignmentDirectional.centerStart'),
    );
    expect(
      callsNamed(page.body('_appleTopButtonBar'), '_appleTopBarTitleText'),
      isNotEmpty,
    );
    for (final String helper in <String>[
      '_m3eTopBarTitle',
      '_appleTopBarTitleText',
    ]) {
      expect(
        callsNamed(page.body(helper), 'ValueListenableBuilder').any(
          (Expression builder) =>
              namedArgumentOf(builder, 'valueListenable')?.toSource() ==
              '_titleNotifier',
        ),
        isTrue,
        reason: '$helper 必须监听标题，保证全屏换集后刷新',
      );
    }
  });
}
