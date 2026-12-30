import 'package:analyzer/dart/ast/ast.dart';
import 'package:test/test.dart';

import '../helpers/dart_decl_ast.dart';

/// BUG-3298 守卫：本地换集不得重入。
///
/// 手动点选（剧集列表 / 上下集键）与自动连播倒计时归零可以同时进入
/// `_switchEpisode`；本地分支在 `pause` 与 `pushReplacement` / 接管之间隔着 await，
/// 第二次进来会多压一页新集页，并对已被摘掉的本页路由再 `removeRoute`（抛异常）。
/// 本页同一时刻只允许一次本地换集在飞：标志必须在第一个 await 之前置位、在 finally
/// 里复位；远端换集不受此限（靠 `_episodeSlot` 让后一程取代前一程）。
void main() {
  final FunctionBody body = DartSource.file(
    'lib/src/pages/implementations/video_fushi/episode.part.dart',
  ).body('_switchEpisode');
  const String acquire = '_localEpisodeSwitchInFlight = true;';
  test('guard flag is declared on the page state', () {
    final DartSource shell = DartSource.file(
      'lib/src/pages/implementations/video_fushi_page.dart',
    );
    final VariableDeclaration flag =
        shell.declaration(
              '_localEpisodeSwitchInFlight',
              owner: '_VideoFushiPageState',
            )
            as VariableDeclaration;
    expect((flag.parent as VariableDeclarationList).type?.toSource(), 'bool');
    expect(flag.initializer?.toSource(), 'false');
  });
  test('local branch checks and sets the flag before its first await', () {
    final Statement early = singleStatement(
      body,
      'if (await _driver.switchEpisodeInPage(index, intent: intent)) return;',
    );
    final Statement check = singleStatement(
      body,
      'if (!mounted || _localEpisodeSwitchInFlight) return;',
    );
    final Statement set = singleStatement(body, acquire);
    expect(check.parent, same(early.parent));
    expect(set.parent, same(check.parent));
    expect(check.offset, greaterThan(early.end));
    expect(set.offset, greaterThan(check.end));
    final AwaitExpression firstLocal = nodesOf<AwaitExpression>(
      body,
    ).firstWhere((AwaitExpression e) => e.offset > early.end);
    expect(set.end, lessThan(firstLocal.offset));
    expect(
      set.end,
      lessThan(singleStatement(body, 'await _controller?.pause();').offset),
    );
  });
  test(
    'flag is released in finally and the navigation stays inside the try',
    () {
      final TryStatement guarded =
          statementsAfter(singleStatement(body, acquire)).first as TryStatement;
      singleStatement(
        guarded.body,
        'navigator.removeRoute<Object?>(currentRoute!);',
      );
      final Statement reset = singleStatement(
        body,
        '_localEpisodeSwitchInFlight = false;',
      );
      expect(reset.parent, same(guarded.finallyBlock));
    },
  );
}
