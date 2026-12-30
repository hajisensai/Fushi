import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/ast_receiver.dart';
import '../../helpers/dart_decl_ast.dart';

/// BUG-2455 源码守卫：native 播放器拿到的每一个 URL 都必须过 `nativePlaybackUri`。
///
/// 钉不变式而非写法：`VideoPlayerController.load` 里 `Media(...)` 的主流 URL 与
/// `AudioTrack.uri(...)` 的外挂音轨 URL 是 native 自己去取的两个入口，任何一个绕开
/// 收口，互联 host 的自签 https 就又落回 libmpv 自己做 TLS（curl 后端默认校验 →
/// 打不开）。这类回归 analyze 全绿、单测全绿，只有真机能看见，所以钉在源码上。
void main() {
  final DartSource controller = DartSource.library(
    'lib/src/media/video/video_player_controller.dart',
  );

  final FunctionBody load = controller.body(
    'load',
    owner: 'VideoPlayerController',
  );
  test('主流 URL 经 nativePlaybackUri 收口', () {
    final Expression uri = variableInitializerIn(load, 'sourceUri');
    expect(uri, same(callsNamed(uri, 'nativePlaybackUri').single));
    expect(
      controller.code(uri.parent!.parent!),
      startsWith('final String sourceUri'),
    );
    final MethodInvocation media =
        callsNamed(load, 'Media').single as MethodInvocation;
    expect(media.argumentList.arguments.first.toSource(), 'sourceUri');
    for (final CompilationUnit unit in controller.units) {
      expect(
        controller.code(unit),
        isNot(contains('final String sourceUri = mediaUri ??')),
      );
    }
  });

  test('外挂音轨 URL 经 nativePlaybackUri 收口', () {
    final Statement bind = singleStatement(
      load,
      'final String audioNativeUri = nativePlaybackUri(externalAudioTrackUrl);',
    );
    final Expression attach = callsNamed(load, 'setAudioTrack').single;
    expect(countExpressions(attach, 'AudioTrack.uri(audioNativeUri)'), 1);
    expect(attach.offset, greaterThan(bind.end));
    expect(
      nodesOf<AssignmentExpression>(load).where(
        (AssignmentExpression a) =>
            a.offset > bind.end &&
            a.offset < attach.offset &&
            a.leftHandSide.toSource() == 'audioNativeUri',
      ),
      isEmpty,
    );
    final List<MethodInvocation> all = <MethodInvocation>[
      for (final CompilationUnit unit in controller.units)
        for (final MethodInvocation call in nodesOf<MethodInvocation>(unit))
          if (receiverOf(call)?.toSource() == 'AudioTrack' &&
              call.methodName.name == 'uri')
            call,
    ];
    expect(all, hasLength(1), reason: 'AudioTrack.uri 只允许出现在收口后的那一处');
    expect(all.single.toSource(), 'AudioTrack.uri(audioNativeUri)');
  });

  test('反向断言：守卫盯的两处确实存在于 load 路径上', () {
    expect(callsNamed(load, 'Media'), isNotEmpty);
    expect(callsNamed(load, 'setAudioTrack'), isNotEmpty);
    expect(
      nodesOf<ImportDirective>(
        load.root,
      ).map((ImportDirective d) => d.uri.stringValue),
      contains('package:fushi/src/utils/net/app_native_proxy.dart'),
    );
  });
}
