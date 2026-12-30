import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/ast_receiver.dart';
import '../helpers/dart_decl_ast.dart';
import 'video_fushi_page_source_corpus.dart';

List<Statement> _statements(FunctionBody body) =>
    (body as BlockFunctionBody).block.statements;

void main() {
  group('VideoFushiPage chapter first-load guards (TODO-521)', () {
    final DartSource page = DartSource.files(videoFushiPageFiles());

    test('controller and _hasChapters are aligned in the same setState', () {
      final List<Statement> load = _statements(page.body('_applyLoad'));
      final Statement sync = load.singleWhere(
        (Statement s) =>
            s.toSource() == '_syncControllerChapterAvailability(controller);',
      );
      final Iterable<MethodInvocation> updates = load
          .takeWhile((Statement s) => s != sync)
          .whereType<ExpressionStatement>()
          .map((ExpressionStatement s) => s.expression)
          .whereType<MethodInvocation>()
          .where(
            (MethodInvocation m) =>
                isBareCall(m) && m.methodName.name == 'setState',
          );

      expect(
        updates.any((MethodInvocation update) {
          final Argument callback = update.argumentList.arguments.single;
          if (callback is! FunctionExpression ||
              callback.body is! BlockFunctionBody) {
            return false;
          }
          final Set<String> writes = _statements(callback.body)
              .whereType<ExpressionStatement>()
              .map((ExpressionStatement s) => s.expression)
              .whereType<AssignmentExpression>()
              .map((AssignmentExpression a) => a.toSource())
              .toSet();
          return writes.contains('_controller = controller') &&
              writes.contains('_hasChapters = controller.chapters.isNotEmpty');
        }),
        isTrue,
        reason: '首次章节通知早到时，页面仍要在 controller 赋值同帧对齐章节入口',
      );
    });

    test('chapter listener captures the notifying controller identity', () {
      Iterable<String> statements(String method) =>
          _statements(page.body(method)).map((Statement s) => s.toSource());

      expect(
        statements('_attachControllerChapterListener'),
        containsAllInOrder(<String>[
          '_detachControllerChapterListener();',
          'void listener() => _onControllerChaptersChanged(controller);',
          'controller.addListener(listener);',
        ]),
      );
      expect(
        statements('_onControllerChaptersChanged'),
        contains('_syncControllerChapterAvailability(controller);'),
      );
      expect(
        statements('_syncControllerChapterAvailability'),
        contains('if (_controller != controller) return;'),
        reason: 'listener 早到/旧 controller 迟到都不能读 null 或旧 controller',
      );
      expect(
        _statements(
          page.body('dispose', owner: '_VideoFushiPageState'),
        ).map((Statement s) => s.toSource()),
        contains('_detachControllerChapterListener();'),
      );
    });

    test('integration hooks expose first-load chapter evidence only', () {
      String hook(String name) =>
          page.declaration(name, owner: 'VideoFushiTestHooks').toSource();
      expect(hook('debugChapterCount'), 'int get debugChapterCount;');
      expect(hook('debugDurationMs'), 'int? get debugDurationMs;');
      expect(hook('debugShowChapterPanel'), 'void debugShowChapterPanel();');
    });
  });
}
