// BUG-3618：在线源 HLS 往缓冲外 seek 落点比目标晚（「往回跳不动」）。判据是纯函数
// `hrSeekDemuxerOffsetForSeek`（单测在 mpv_cache_snapshot_test.dart）；这里钉住它在
// VideoPlayerController 里的接线——三个 seek 入口都要在 `player.seek` 之前下发前移量，
// 网络流采样要读出容器格式与缓冲段。接线缺失是静默的（功能照常、只是落点又变晚），
// 没有真 libmpv 的单测覆盖不到，所以按源码钉。
import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/ast_receiver.dart';
import '../../helpers/dart_decl_ast.dart';

void main() {
  final DartSource controller = DartSource.library(
    'lib/src/media/video/video_player_controller.dart',
  );

  for (final String method in <String>['seekMs', '_rawSeekMs']) {
    test('$method 在 player.seek 之前下发 hr-seek-demuxer-offset', () {
      final FunctionBody body = controller.body(method);
      final Statement apply = singleStatement(
        body,
        '_applyHrSeekDemuxerOffsetFor(clampedMs);',
      );
      final MethodInvocation seek =
          callsNamed(body, 'seek').single as MethodInvocation;
      expect(receiverOf(seek)?.toSource(), '_player');
      expect(seek.operator?.lexeme, '?.');
      expect(apply.end, lessThan(seek.offset));
    });
  }

  test('进度条 / 横滑外部 seek 的落点通知也下发前移量', () {
    expect(
      hasStatement(
        controller.body('notifyExternalSeek'),
        '_applyHrSeekDemuxerOffsetFor(clampedMs);',
      ),
      isTrue,
    );
  });

  test('网络流采样读出容器格式与缓冲段，判据用的正是它们', () {
    final FunctionBody body = controller.body('_startCacheSpeedSampling');
    expect(countExpressions(body, "_getMpvProperty('file-format')"), 1);
    expect(countExpressions(body, "_getMpvProperty('demuxer-cache-state')"), 1);
    expect(
      hasAssignment(
        body,
        '_seekStreamIsHls',
        "format.split(',').contains('hls')",
      ),
      isTrue,
    );
    expect(
      hasAssignment(
        body,
        '_seekableRangesSnapshot',
        'parseMpvSeekableRanges(state)',
      ),
      isTrue,
    );
    expect(hasAssignment(body, '_appliedHrSeekDemuxerOffset', 'null'), isTrue);
    final FunctionBody apply = controller.body('_applyHrSeekDemuxerOffsetFor');
    expect(callsNamed(apply, 'hrSeekDemuxerOffsetForSeek'), isNotEmpty);
    expect(
      countExpressions(
        apply,
        "native.setProperty('hr-seek-demuxer-offset', offset.toString())",
      ),
      1,
    );
  });
}
