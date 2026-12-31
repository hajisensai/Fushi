import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';

/// 源码守卫（TODO-388 / BUG-295）：视频侧边锁 / 解锁（沉浸）按钮在鼠标 hover 时不消失。
///
/// 根因：锁按钮可见性走 [_lockButtonVisible] + [_pokeLockButton] 的 2s 自动淡出定时器，
/// 唤起只发生在「鼠标在视频区移动」时（[_videoControlsHoverWrap] 的 onHover）。鼠标**静止
/// 悬停在按钮本身**上时不再有 hover 事件续命，2s 后按钮在光标正下方淡出消失。
///
/// 修复（消除特殊情况，对齐屏幕右侧 rail 按钮）：新增 [_lockButtonHovered] + hover keep-alive
/// MouseRegion（进按钮置 true 顶住 + [_pokeLockButton] 续命；出按钮置 false 回落自然淡出），
/// 可见性判据改为 `_lockButtonVisible.value || _lockButtonHovered.value`。media_kit controls
/// 跑不了 headless，故锁源码结构不变量（与 [video_rail_hover_flicker_guard_test] 同理）。
void main() {
  final DartSource page = DartSource.library(
    'lib/src/pages/implementations/video_fushi_page.dart',
  );
  const String owner = '_VideoFushiPageState';

  test('存在 _lockButtonHovered 单一真相源（ValueNotifier）并在 dispose 释放', () {
    final VariableDeclaration field =
        page.declaration(
              '_lockButtonHovered',
              owner: owner,
              kind: DeclKind.field,
            )
            as VariableDeclaration;
    final VariableDeclarationList fields =
        field.parent! as VariableDeclarationList;
    expect(fields.isFinal, isTrue);
    expect(fields.type?.toSource(), 'ValueNotifier<bool>');
    expect(
      hasStatement(
        page.body('dispose', owner: owner),
        '_lockButtonHovered.dispose();',
      ),
      isTrue,
    );
  });

  test('锁按钮可见性判据含「自动淡出可见 OR 鼠标悬在按钮上」（hover 期间不被收走）', () {
    final FunctionBody hide = page.body('_withImmersiveLockAutoHide');
    final Expression builder = callsNamed(hide, 'ListenableBuilder').single;
    expect(
      sameCode(
        namedArgumentOf(builder, 'listenable')!.toSource(),
        'Listenable.merge(<Listenable>[_lockButtonVisible, _lockButtonHovered])',
      ),
      isTrue,
    );
    final Expression build = namedArgumentOf(builder, 'builder')!;
    expect(
      sameCode(
        variableInitializerIn(build, 'visible').toSource(),
        '_lockButtonVisible.value || _lockButtonHovered.value',
      ),
      isTrue,
    );
    expect(
      namedArgumentOf(
        callsNamed(build, 'FadingChromeGate').single,
        'visible',
      )?.toSource(),
      'visible',
    );
  });

  test('锁按钮挂 keep-alive MouseRegion（opaque:false + 进按钮续命 + 出按钮置 false）', () {
    final Expression region = callsNamed(
      page.body('_lockButtonHoverKeepAlive'),
      'MouseRegion',
    ).single;
    expect(namedArgumentOf(region, 'opaque')?.toSource(), 'false');
    for (final String event in <String>['onEnter', 'onHover']) {
      final Expression callback = namedArgumentOf(region, event)!;
      expect(
        hasAssignment(callback, '_lockButtonHovered.value', 'true'),
        isTrue,
        reason: event,
      );
      expect(
        hasStatement(callback, '_pokeLockButton();'),
        isTrue,
        reason: event,
      );
    }
    expect(
      hasAssignment(
        namedArgumentOf(region, 'onExit')!,
        '_lockButtonHovered.value',
        'false',
      ),
      isTrue,
    );
  });

  test('keep-alive 真正包住沉浸态侧栏（锁按钮所在的那一层）', () {
    final FunctionBody hide = page.body('_withImmersiveLockAutoHide');
    final Expression gate = callsNamed(hide, 'FadingChromeGate').single;
    expect(
      sameCode(
        namedArgumentOf(gate, 'child')!.toSource(),
        '_lockButtonHoverKeepAlive(child: child)',
      ),
      isTrue,
    );
  });
}
