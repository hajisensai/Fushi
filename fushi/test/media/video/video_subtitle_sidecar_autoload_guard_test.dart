// tests-for-changes: fushi/lib/src/media/video/video_mpv_config.dart

import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/video_mpv_config.dart'
    show buildSubtitleSuppressionProperties;

import '../../helpers/ast_receiver.dart';
import '../../helpers/dart_decl_ast.dart';

/// BUG-801：libmpv 在 open 时就会选中同名外挂字幕，和 Fushi 的可点字幕叠成两行。
/// 测试宿主没有 libmpv，按 load 的语法树检查下发顺序，直接验证配置函数的返回值。
void main() {
  test('load() applies subtitle suppression before player.open()', () {
    final FunctionBody load = DartSource.library(
      'lib/src/media/video/video_player_controller.dart',
    ).body('load', owner: 'VideoPlayerController');
    final List<MethodInvocation> opens = <MethodInvocation>[
      for (final MethodInvocation call in nodesOf<MethodInvocation>(load))
        if (call.methodName.name == 'open' &&
            receiverOf(call)?.toSource() == 'player' &&
            identical(call.thisOrAncestorOfType<FunctionBody>(), load))
          call,
    ];
    expect(opens, isNotEmpty, reason: 'load() 中找不到 player.open()');

    final List<Statement> suppressions = statementsMatching(
      load,
      'await applySubtitleMpvPropertiesToPlayer('
      'player, buildSubtitleSuppressionProperties());',
    );
    for (final MethodInvocation open in opens) {
      expect(open.parent, isA<AwaitExpression>(), reason: '必须等待 player.open()');
      // 抑制语句必须在通往 open 的代码块里。更早的闭包或其他分支不算。
      expect(
        suppressions.any((Statement s) {
          final AstNode? block = s.parent;
          return block is Block &&
              s.end <= open.offset &&
              open.thisOrAncestorMatching((AstNode n) => identical(n, block)) !=
                  null;
        }),
        isTrue,
        reason: 'BUG-801：load() 必须在 player.open() 前等待字幕抑制设置生效',
      );
    }
  });

  test('subtitle suppression disables sidecar autoload', () {
    expect(
      buildSubtitleSuppressionProperties()['sub-auto'],
      'no',
      reason: 'BUG-801：必须关闭 libmpv 的同名外挂字幕自动加载',
    );
  });
}
