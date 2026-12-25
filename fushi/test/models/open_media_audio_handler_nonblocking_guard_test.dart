import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:test/test.dart';

import '../helpers/ast_receiver.dart' show receiverOf;
import '../helpers/dart_decl_ast.dart';

/// 开媒体反馈守卫（渐进重建 phase2）：audio_service 冷启不得阻塞 Navigator.push。
///
/// 旧 openMedia 在 push 之前 `await initialiseAudioHandler()`——冷路径数百 ms 的
/// 平台通道重活，表现为「点下书/视频卡片后屏幕毫无反应的那段」。修复后的时序
/// 契约拆成三条不变量，缺一即回归：
///  ① openMedia 只起跑不 await（导航立即开始）；
///  ② AudioController.initialiseHandler 记忆化在飞 future（并发安全、可重复
///     await——没有这条，② 的消费端 await 与 ① 的起跑会双跑 AudioService.init）；
///  ③ handler 的真正消费端补 await：reader `_resolveAudioSlot`（session
///     attach/start 挂媒体通知前）与书架后台听书 `startBackgroundListening`。
///
/// 行为驱动需要真平台通道（AudioService.init），host 测试不可用，落源码语料层。
void main() {
  final String audioCtrlSrc = File(
    'lib/src/models/audio_controller.dart',
  ).readAsStringSync().replaceAll('\r\n', '\n');

  test('① openMedia 不再 await audio handler 冷启（起跑不阻塞导航）', () {
    // 按语法树取（BUG-5876）。
    final String body = DartSource.library(
      'lib/src/models/app_model.dart',
    ).declarationCode('openMedia', owner: 'AppModel');
    expect(
      body.contains('await audioCtrl.initialiseHandler()'),
      isFalse,
      reason: 'push 前 await 冷启 = 点击后零反馈的那段，禁止回归',
    );
    expect(
      body.contains('unawaited(audioCtrl.initialiseHandler())'),
      isTrue,
      reason: '必须仍在 openMedia 起跑（尽早并行热身），只是不阻塞',
    );
  });

  test('② initialiseHandler 记忆化在飞 future（并发安全单次初始化）', () {
    expect(
      audioCtrlSrc.contains('_handlerInit ??= _initialiseHandlerOnce()'),
      isTrue,
      reason:
          '无记忆化时「openMedia 起跑 + 消费端 await」并发双跑 '
          'AudioService.init',
    );
  });

  test('③ reader _resolveAudioSlot 在会话操作前 await handler 就绪', () {
    final FunctionBody slot = DartSource.library(
      'lib/src/pages/implementations/reader_fushi_page.dart',
    ).body('_resolveAudioSlot', owner: '_ReaderAudiobook');
    expect(
      statementsAfter(
        singleStatement(slot, 'await appModel.audioCtrl.initialiseHandler();'),
      ),
      contains(
        singleStatement(
          slot,
          'final AudiobookSession session = '
          'appModel.audiobookHost.audiobookSession;',
        ),
      ),
      reason:
          'session attach/start 挂媒体通知前 handler 必须就绪——'
          'openMedia 不再兜底这个时序，消费端自己 await',
    );
  });

  test('③ 书架后台听书入口仍 await handler 就绪', () {
    final FunctionBody body = DartSource.library(
      'lib/src/models/audiobook_session_host.dart',
    ).body('startBackgroundListening', owner: 'AudiobookSessionHost');
    final List<Statement> afterReady = statementsAfter(
      singleStatement(body, 'await _audioCtrl.initialiseHandler();'),
    );
    expect(
      afterReady.where(
        (Statement s) => nodesOf<MethodInvocation>(s).any(
          (MethodInvocation m) =>
              receiverOf(m)?.toSource() == 'audiobookSession' &&
              m.methodName.name == 'start',
        ),
      ),
      hasLength(1),
      reason: 'handler 就绪必须排在起会话之前',
    );
  });
}
