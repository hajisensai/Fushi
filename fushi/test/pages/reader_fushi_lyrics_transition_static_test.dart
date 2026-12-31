import 'package:analyzer/dart/ast/ast.dart' show IfElement;
import 'package:test/test.dart';

import '../helpers/dart_decl_ast.dart';
import 'reader_fushi_page_source_corpus.dart';

void main() {
  test('lyrics mode transition does not draw a full-screen scrim', () {
    final DartSource reader = DartSource.files(readerFushiPageFiles());
    final IfElement overlay =
        nodesOf<IfElement>(
          reader.body('build', owner: '_ReaderFushiPageState'),
        ).singleWhere(
          (IfElement node) =>
              node.expression.toSource().startsWith('!_readerContentReady ||'),
        );
    final String contentReadyOverlay = reader.code(overlay);
    final String toggleSource = reader.bodyCode('_toggleLyricsMode');
    expect(contentReadyOverlay, isNot(contains('AnimatedOpacity(')));
    expect(contentReadyOverlay, isNot(contains('_lyrics.transitioning')));
    expect(toggleSource, isNot(contains('Duration(milliseconds: 200)')));

    // BUG-2015：content-ready 遮罩的实现被挪进了 _buildChapterTransitionOverlay()，
    // 跨章淡出（AnimatedOpacity）住在那个 helper 里。守卫必须跟进去，否则上面三条
    // 从此对「这层遮罩会不会淡出」永久失明（窗口里只剩一个方法调用）。
    //
    // 允许的形状只有一种：无跨章快照时**先**返回纯背景色，淡出只出现在这个早退之后。
    // 歌词模式切换 / 换字号重排走的正是「无快照」分支，因此仍是瞬时纯色遮罩、
    // 不会出现整屏淡入淡出。
    final String transitionOverlay = reader.bodyCode(
      '_buildChapterTransitionOverlay',
    );
    final int plainBackgroundEarlyReturn = transitionOverlay.indexOf(
      'if (snapshot == null) return ColoredBox(',
    );
    expect(
      plainBackgroundEarlyReturn,
      isNonNegative,
      reason: '无跨章快照时必须直接返回纯背景色，歌词模式/重排版切换不得淡出',
    );
    final int fadeIndex = transitionOverlay.indexOf('AnimatedOpacity(');
    expect(
      fadeIndex,
      greaterThan(plainBackgroundEarlyReturn),
      reason: '淡出只能出现在「有跨章快照」的早退之后',
    );
  });
}
