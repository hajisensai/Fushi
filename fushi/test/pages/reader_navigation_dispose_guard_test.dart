import '../helpers/dart_decl_ast.dart';
import 'package:analyzer/dart/ast/ast.dart';

import 'package:test/test.dart';

void main() {
  final DartSource readerPage = DartSource.file(
    'lib/src/pages/implementations/reader_fushi_page.dart',
  );
  final DartSource navigationPart = DartSource.file(
    'lib/src/pages/implementations/reader_fushi/navigation.part.dart',
  );
  final DartSource audiobookPart = DartSource.file(
    'lib/src/pages/implementations/reader_fushi/audiobook.part.dart',
  );

  test('_rebuild 在统一 setState 转发边界拒绝已销毁 State', () {
    final String body = readerPage.bodyCode('_rebuild');
    final int mountedGuard = body.indexOf('if (!mounted) return;');
    final int setStateCall = body.indexOf('setState(fn);');

    expect(mountedGuard, isNonNegative);
    expect(
      setStateCall,
      greaterThan(mountedGuard),
      reason: 'mounted 必须在 setState 之前复检，晚到的 part 回调不得触发已销毁 State',
    );
  });

  test('_navigateToChapter 在任何状态变更前拒绝已销毁 reader', () {
    final String body = navigationPart.bodyCode('_navigateToChapter');
    final int mountedGuard = body.indexOf('if (!mounted ||');
    final int beginNavigation = body.indexOf('_beginNavigation(');

    expect(mountedGuard, isNonNegative);
    expect(
      beginNavigation,
      greaterThan(mountedGuard),
      reason: '所有导航入口都必须先验证 State 仍 mounted，再初始化导航代际并重绘',
    );

    // TODO-2337：守卫必须真的早退，而不是只把条件写出来。
    final String guardBody = navigationPart.code(
      nodesOf<IfStatement>(navigationPart.body('_navigateToChapter'))
          .firstWhere(
            (guard) => guard.expression.toSource().startsWith('!mounted ||'),
          )
          .thenStatement,
    );
    expect(
      // BUG-3798：_navigateToChapter 回报「是否开始导航」，守卫块里是 `return false;`。
      guardBody.contains('return false;'),
      isTrue,
      reason: '已销毁 State 命中守卫后必须 return，否则照样跑到 _beginNavigation/setState',
    );
    expect(
      guardBody.contains('_beginNavigation('),
      isFalse,
      reason: '守卫块内不得继续初始化导航代际',
    );
  });

  test('有声书跨图片章 await 返回后复检生命周期并释放 transition', () {
    final String body = audiobookPart.bodyCode('_handleCueCrossChapter');
    final int pauseAwait =
        // 同理不钉实参排版：调用点带返回值后 dart format 必然折行。
        body.indexOf('await _pauseThroughImageOnlyChapters(');
    final int mountedGuard = body.indexOf(
      'if (!mounted || _controller == null)',
      pauseAwait,
    );
    final int cancelTransition = body.indexOf(
      '_audiobook.controller?.cancelChapterTransition();',
      mountedGuard,
    );
    final int finalNavigation = body.indexOf(
      'await _navigateToChapter(newSection',
      pauseAwait,
    );

    expect(pauseAwait, isNonNegative);
    expect(mountedGuard, greaterThan(pauseAwait));
    expect(
      cancelTransition,
      greaterThan(mountedGuard),
      reason: 'dispose 竞态终止导航时必须释放图片序列持住的跨章 transition',
    );
    expect(
      finalNavigation,
      greaterThan(cancelTransition),
      reason: '最终跨章导航只能发生在 await 后的生命周期复检与清理分支之后',
    );

    // TODO-2337：这才是缺陷本身——dispose 后必须**早退**，而不是清完 transition
    // 继续往下走进 _navigateToChapter/setState。只删守卫块里的 `return;`（旧版
    // 守卫对此全绿）在这里必须转红。
    final scope = audiobookPart.body('_handleCueCrossChapter');
    final pause = callsNamed(scope, '_pauseThroughImageOnlyChapters').single;
    final String guardBody = audiobookPart.code(
      nodesOf<IfStatement>(scope)
          .firstWhere(
            (guard) =>
                guard.offset > pause.end &&
                guard.expression.toSource() ==
                    '!mounted || _controller == null',
          )
          .thenStatement,
    );
    expect(
      guardBody.contains('return;'),
      isTrue,
      reason: 'dispose 后不得继续执行——守卫块必须 return，否则仍会进入 _navigateToChapter',
    );
    expect(
      guardBody.contains('_navigateToChapter('),
      isFalse,
      reason: '守卫块内不得再发起导航',
    );
  });
}
