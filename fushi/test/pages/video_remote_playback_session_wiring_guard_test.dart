// tests-for-changes: fushi/lib/src/pages/implementations/video_fushi/**

/// BUG-4436 页面接线守卫：互联远端视频每一集载入时经
/// `InterconnectRemotePlaybackSession.startPositionFor` 走与 sweep 同一份三方判定，
/// 实时上报经同一个会话。播放页依赖 libmpv，widget test 起不来；行为本身由
/// `test/sync/interconnect_remote_playback_session_test.dart`（真 host）钉住，这里只
/// 钉页面的调用形态。
library;

import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/ast_receiver.dart';
import '../helpers/dart_decl_ast.dart';

void main() {
  final DartSource page = DartSource.library(
    'lib/src/pages/implementations/video_fushi_page.dart',
  );
  FunctionBody body(String name) =>
      page.body(name, owner: '_VideoFushiPageState');
  final FunctionBody load = body('_loadRemoteStream');
  final FunctionBody persist = body('_recordAndReportRemoteProgress');

  test('播放页不自建位置同步实例 / 上报器，只经远端播放会话', () {
    for (final CompilationUnit unit in page.units) {
      expect(callsNamed(unit, 'InterconnectPlaybackPositionSync'), isEmpty);
      expect(callsNamed(unit, 'LivePositionReporter'), isEmpty);
    }
    expect(
      callsNamed(
        body('_remoteSessionFor'),
        'InterconnectRemotePlaybackSession',
      ),
      hasLength(1),
    );
  });

  test('每一集载入经 startPositionFor 三方判定，显式起点由统一判据处理', () {
    final Expression host = variableInitializerIn(load, 'startHost');
    expect(
      (host.parent!.parent! as VariableDeclarationList).type?.toSource(),
      'InterconnectSyncBackend?',
    );
    expect(
      sameCode(
        host.toSource(),
        'remoteEpisodeStartUsesThreeWay(episodeIndex:startKey.episodeIndex,intent:startIntent,sourceReviewActive:_sourceReviewActive)?interconnectHostOf(client):null',
      ),
      isTrue,
    );
    final ConditionalExpression choice = nodesOf<ConditionalExpression>(
      load,
    ).singleWhere((node) => node.condition.toSource() == 'startHost != null');
    final AwaitExpression start = choice.thenExpression as AwaitExpression;
    final MethodInvocation call = start.expression as MethodInvocation;
    expect(call.methodName.name, 'startPositionFor');
    expect(receiverOf(call)?.toSource(), '_remoteSessionFor(startHost)');
  });

  test('互联分支的实时上报经同一个远端播放会话', () {
    final Expression host = variableInitializerIn(persist, 'reportHost');
    expect(
      sameCode(
        host.toSource(),
        '!hostEpisode.isPlaylistEpisode ? interconnectHostOf(client) : null',
      ),
      isTrue,
    );
    final IfStatement branch = nodesOf<IfStatement>(
      persist,
    ).singleWhere((node) => node.expression.toSource() == 'reportHost != null');
    final MethodInvocation report =
        callsNamed(branch.thenStatement, 'report').single as MethodInvocation;
    expect(receiverOf(report)?.toSource(), '_remoteSessionFor(reportHost)');
  });
}
