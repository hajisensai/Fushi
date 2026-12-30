import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';
import 'video_fushi_page_source_corpus.dart';

/// 源码守卫：沉浸锁定态「点画面显示字幕」的页面接线（设计案
/// `docs/specs/2026-10-25-video-immersive-one-hand.md` §3.1）。判据与 overlay 句柄的行为
/// 由 `test/media/video/video_immersive_tap_reveal_test.dart` 覆盖；播放页依赖真
/// media_kit controller 跑不了 headless，这里钉住「点画面那条路径真的调到了句柄」。
void main() {
  final DartSource page = DartSource.files(videoFushiPageFiles());
  test('画面抬起过了控件早退之后、双击计时之前调显形', () {
    final FunctionBody up = page.body('_handleVideoPointerUp');
    final IfStatement chrome = nodesOf<IfStatement>(up).singleWhere(
      (IfStatement branch) =>
          identifiersIn(branch.expression).contains('chromePointer'),
    );
    expect(hasStatement(chrome.thenStatement, 'return;'), isTrue);
    final Statement reveal = singleStatement(
      up,
      '_maybeToggleImmersiveSubtitleReveal(event.position);',
    );
    final Statement start = singleStatement(
      up,
      'final DateTime now = DateTime.now();',
    );
    expect(reveal.offset, greaterThan(chrome.end));
    expect(reveal.end, lessThan(start.offset));
  });
  test('点字幕字符提前返回，其余点击经偏好判据切换显形', () {
    final FunctionBody tap = page.body('_maybeToggleImmersiveSubtitleReveal');
    final Statement hit = singleStatement(
      tap,
      'if (_pictureSubtitleHitAt(globalPosition, exactOnly: true) != null) { return; }',
    );
    expect(
      singleStatement(tap, '_toggleImmersiveSubtitleReveal();').offset,
      greaterThan(hit.end),
    );
    final FunctionBody toggle = page.body('_toggleImmersiveSubtitleReveal');
    final Expression policy = callsNamed(
      toggle,
      'videoImmersiveTapRevealsSubtitle',
    ).single;
    final Map<String, Expression> args = namedArgumentsOf(policy);
    for (final MapEntry<String, String> arg in const <String, String>{
      'immersiveLocked': '_immersiveLocked.value',
      'tapRevealEnabled': 'appModel.prefsRepo.videoImmersiveTapReveal',
      'obscureMode': 'appModel.prefsRepo.videoSubtitleObscureMode',
      'revealOnInteraction': 'appModel.prefsRepo.videoSubtitleObscureReveal',
    }.entries) {
      expect(args[arg.key]?.toSource(), arg.value, reason: arg.key);
    }
    final PrefixExpression negated = policy.parent! as PrefixExpression;
    expect(negated.operator.lexeme, '!');
    final IfStatement gate = negated.parent! as IfStatement;
    expect(hasStatement(gate.thenStatement, 'return;'), isTrue);
    expect(
      singleStatement(
        toggle,
        '_subtitleRevealHandle.toggleMainReveal();',
      ).offset,
      greaterThan(gate.end),
    );
  });
  test('字幕 overlay 挂上显形句柄', () {
    final Expression overlay = page.units
        .expand(
          (CompilationUnit unit) => callsNamed(unit, 'VideoSubtitleOverlay'),
        )
        .single;
    expect(
      namedArgumentOf(overlay, 'revealHandle')?.toSource(),
      '_subtitleRevealHandle',
    );
  });
}
