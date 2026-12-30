import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';
import 'video_fushi_page_source_corpus.dart';

void main() {
  group('VideoFushiPage chapter first-load guards (TODO-521)', () {
    final DartSource page = DartSource.files(videoFushiPageFiles());

    test('controller and _hasChapters are aligned in the same setState', () {
      final FunctionBody load = page.body(
        '_applyLoad',
        owner: '_VideoFushiPageState',
      );
      final Statement sync = statementsMatching(
        load,
        '_syncControllerChapterAvailability(controller);',
      ).single;
      final Iterable<Expression> updates = callsNamed(load, 'setState').where(
        (Expression call) =>
            call.end <= sync.offset &&
            hasAssignment(call, '_controller', 'controller') &&
            hasAssignment(
              call,
              '_hasChapters',
              'controller.chapters.isNotEmpty',
            ),
      );
      expect(updates, isNotEmpty, reason: '首次章节同步前要在同一 setState 对齐控制器和章节入口');
    });

    test('chapter listener captures the notifying controller identity', () {
      final String attach = page.bodyCode('_attachControllerChapterListener');
      expect(
        attach,
        contains(
          'void listener() => _onControllerChaptersChanged(controller);',
        ),
      );
      expect(
        page.bodyCode('_syncControllerChapterAvailability'),
        contains('if (_controller != controller) return;'),
        reason: 'listener 早到/旧 controller 迟到都不能读 null 或旧 controller',
      );
      expect(attach, contains('_detachControllerChapterListener();'));
    });

    test('integration hooks expose first-load chapter evidence only', () {
      final String src = page.units.map(page.code).join('\n');
      expect(src, contains('int get debugChapterCount;'));
      expect(src, contains('int? get debugDurationMs;'));
      expect(src, contains('void debugShowChapterPanel();'));
    });
  });
}
