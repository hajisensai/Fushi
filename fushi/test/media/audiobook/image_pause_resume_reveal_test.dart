import 'dart:io';

import 'package:test/test.dart';

/// BUG-007 gap2 续播守卫：图片暂停结束恢复播放后，必须把视口从插图拉回当前 cue
/// （插图后那句）；停留中用户手动按播放同样作废停留并拉回。两条都由播放协调状态机
/// 决定（行为表见 `packages/fushi_audio/test/audiobook/playback_coordinator_test.dart`
/// 「插图停留」组），这里钉住控制器的接线：入口只把事件交给状态机，不自己留旗标。
void main() {
  final String controller = File(
    'lib/src/media/audiobook/audiobook_controller.dart',
  ).readAsStringSync();
  final String coordinator = File(
    '../packages/fushi_audio/lib/src/audiobook/playback_coordinator.dart',
  ).readAsStringSync();

  String bodyOf(String src, String signature, String terminator) {
    final int idx = src.indexOf(signature);
    expect(idx, greaterThan(-1), reason: '$signature 必须存在');
    final int end = src.indexOf(terminator, idx + signature.length);
    return src.substring(idx, end > idx ? end : idx + 1200);
  }

  test('同 DOM 插图停留交给状态机，到点恢复后 snapReaderToAudio 拉回当前句', () {
    expect(
      bodyOf(controller, 'void triggerImagePause()', ';'),
      contains('_coord.onInlineImageReached('),
    );
    final String fired = bodyOf(
      coordinator,
      'void onImageDwellTimerFired(int token)',
      '\n  }\n',
    );
    // 恢复与拉回一起交给状态机恢复主播放器的唯一出口（片段试听在播时两步一起推迟，
    // BUG-5686）；出口里当场恢复时发 ResumeMainPlayer 并拉回当前 cue。
    expect(fired, contains('_resumeMainPlayer(snapReader: !readerMovedAway)'));
    final String exit = bodyOf(
      coordinator,
      'void _resumeMainPlayer(',
      '\n  }\n',
    );
    expect(exit, contains('ResumeMainPlayer()'));
    expect(exit, contains('snapReaderToAudio()'), reason: '恢复播放后须把视口拉回当前 cue');
  });

  test('停留中手动按播放：作废停留并拉回当前句', () {
    expect(
      bodyOf(
        controller,
        'Future<void> play()',
        'Future<void> _activateMainPlayer()',
      ),
      contains('_coord.onPlayRequested()'),
    );
    final String onPlay = bodyOf(
      coordinator,
      'void onPlayRequested()',
      '\n  }\n',
    );
    expect(onPlay, contains('_endImageDwell()'));
    expect(onPlay, contains('snapReaderToAudio()'));
  });
}
