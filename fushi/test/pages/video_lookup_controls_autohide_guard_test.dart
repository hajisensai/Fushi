import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';
import '../helpers/source_guard.dart' show maskComments;

/// BUG-1798 守卫：查词浮层与视频控制条自动显隐之间的四条不变量。
///
/// 背景（真实代码路径）：视频页的查词浮层挂在**根 Overlay**（`_syncPopupOverlay`），其
/// dismiss barrier 是全屏 **opaque** 命中层。浮层一开，① `_pokeControlsVisible` 若仍去唤起
/// 控制条，只会在 barrier 背后与浮层打架（barrier 盖在控制条之上，唤起纯无效），还会经
/// `_handleSubtitleHover` 形成自激环；② 控制条照常 2s 自动淡出，而查词浮层此前不在
/// `_hasVideoOverlay` 里，Fushi 侧 `_buildCursorOverlay` 与 fork 侧
/// `hideMouseOnControlsRemoval` **两层独立的** `cursor: none` 同时生效，鼠标悬在弹窗上时
/// OS 光标消失。
///
/// 历史注记（BUG-2453 之后已不成立的部分）：BUG-1798 时代 `_pokeControlsVisible` 靠往视频区
/// 中心派**合成 hover** 唤起 media_kit，浮层开着时它落不进 media_kit 的 `MouseRegion`、改落进
/// barrier 的 `_onDismissBarrierHover` 污染指针记账与换词去重键，故两个记账点各按设备号过滤
/// 一次。BUG-2453 把整套合成设备删了（唤醒改走 fork 的 `wakeSignal` 显式信号），到记账点的
/// hover **只可能是真实鼠标**，过滤对象随之消失——本文件 ② 改为反向钉住「过滤不得回来」。
///
/// 这些不变量全部落在私有 `State` 成员与 media_kit fork 的 theme 上，widget 测试要真起
/// 播放器 + 平台视图才能触达，故取**源码扫描**这一最强可落地层。
///
/// 通过声明、调用和命名参数定位，避免注释或邻近构建器代替真实接线。
void main() {
  const String owner = '_VideoFushiPageState';
  final DartSource page = DartSource.file(
    'lib/src/pages/implementations/video_fushi_page.dart',
  );
  FunctionBody body(String method) => page.body(method, owner: owner);

  test('剥注释前置自检：注释里的符号不算数，真实代码必须留下', () {
    // 这条是本守卫自身的反例保护：如果 maskComments 哪天把真实代码也吃掉，
    // 下面四条断言会集体假绿（永远匹配不到 = 永远不报警）。
    expect(
      maskComments('/// 见 [_lookupOverlayActive] 的文档\n'),
      isNot(contains('_lookupOverlayActive')),
      reason: '文档注释里的符号必须被剥掉，否则「只留注释」也能骗过守卫',
    );
    expect(
      maskComments('if (_lookupOverlayActive.value) return; // 早退'),
      contains('_lookupOverlayActive.value'),
      reason: '真实代码必须保留，否则守卫恒不命中 = 恒假绿',
    );
  });

  test('BUG-1798 ①：_pokeControlsVisible 在查词浮层开着时早退', () {
    final DartSource visibility = DartSource.file(
      'lib/src/pages/implementations/video_fushi/controls_visibility.part.dart',
    );
    final FunctionBody poke = visibility.body('_pokeControlsVisible');
    final Statement gate = statementsMatching(
      poke,
      'if (_lookupOverlayActive.value) return;',
    ).single;
    final Statement signal = statementsMatching(
      poke,
      '_restartHideTimerSignal.poke();',
    ).single;
    expect(gate.offset, lessThan(signal.offset), reason: '浮层打开时必须在唤起控制条前返回');
  });

  test('BUG-1798 ②：页面和遮罩都记录光标位置，不按设备号过滤', () {
    final Expression hover = namedArgumentIn(
      body('_wrapVideoGamepadControls'),
      'onPointerHover',
    );
    final FunctionBody barrier = body('_onDismissBarrierHover');
    for (final AstNode handler in <AstNode>[hover, barrier]) {
      expect(
        hasAssignment(handler, '_lastGlobalPointerPos', 'event.position'),
        isTrue,
      );
      expect(countExpressions(handler, 'event.device'), 0);
    }
    expect(
      countExpressions(page.unit, '_lastGlobalPointerPos = event.position'),
      2,
    );
    expect(
      identifiersIn(page.unit),
      isNot(contains('_isSyntheticControlsHover')),
    );
  });

  test('BUG-1798 ③：_hasVideoOverlay 把查词浮层算作 overlay', () {
    expect(
      countExpressions(
        page.arrowExpression('_hasVideoOverlay', owner: owner),
        '_lookupOverlayActive.value',
      ),
      1,
    );
    expect(
      countExpressions(
        body('initState'),
        '_lookupOverlayActive.addListener(_applyControlsVisibilityFromMediaKit)',
      ),
      1,
    );
    expect(
      countExpressions(
        body('dispose'),
        '_lookupOverlayActive.removeListener(_applyControlsVisibilityFromMediaKit)',
      ),
      1,
    );
    final List<AssignmentExpression> writes =
        nodesOf<AssignmentExpression>(page.unit)
            .where(
              (AssignmentExpression a) =>
                  a.leftHandSide.toSource() == '_lookupOverlayActive.value' &&
                  a.operator.lexeme == '=',
            )
            .toList();
    expect(
      nodesOf<AssignmentExpression>(body('_syncPopupOverlay')),
      contains(writes.single),
    );
  });

  test('BUG-1798 ④：fork 侧隐藏光标策略排除查词浮层，且订阅其变化', () {
    final DartSource theme = DartSource.file(
      'lib/src/pages/implementations/video_fushi/controls_theme.part.dart',
    );
    expect(
      countExpressions(
        theme.namedArgument('hideMouseOnControlsRemoval'),
        '_lookupOverlayActive.value',
      ),
      1,
    );

    // 只查重建 controlsTheme 的那个 builder，自身或相邻控件里的其他 merge 不算。
    final DartSource layout = DartSource.file(
      'lib/src/pages/implementations/video_fushi/layout.part.dart',
    );
    final FunctionBody controls = layout.body('_buildVideoControlsInner');
    final Expression builder = callsNamed(controls, 'ListenableBuilder')
        .singleWhere(
          (Expression call) =>
              countExpressions(
                namedArgumentsOf(call)['builder']!,
                '_currentVideoControlsTheme(controller, layout)',
              ) ==
              1,
        );
    final Map<String, Expression> args = namedArgumentsOf(builder);
    expect(
      variableInitializerIn(args['builder']!, 'controlsTheme').toSource(),
      '_currentVideoControlsTheme(controller, layout)',
    );
    final Expression listenable = args['listenable']!;
    expect(listenable.toSource(), startsWith('Listenable.merge('));
    expect(identifiersIn(listenable), contains('_lookupOverlayActive'));
  });
}
