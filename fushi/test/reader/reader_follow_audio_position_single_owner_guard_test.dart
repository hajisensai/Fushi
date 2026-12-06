import 'dart:io';

import 'package:test/test.dart';

/// BUG-3431：有声书播放跟读期间，阅读位置只能有一个所有者——当前句
/// （`_syncPositionFromCurrentCue`）。
///
/// 旧实现里视口首字也照常落库：跟读把句子放在视口内侧，视口首边残留章首半列，量出
/// 0，于是每推进一句就「句位 / 0」交替落库（真机日志 67 / 0 / 73 / 0 …）；进程恰在 0
/// 时被回收，重开落回章首（真机复现：暂停后重开 `restore from saved position ...
/// charOffset=0`）。
///
/// 两个实时读入口（`_refreshProgress` 与退出 / 切后台的
/// `_syncPositionFromWebViewProgress`）都把 `_cueOwnsReadingPosition` 随视口样本交给
/// 阅读位置机（`ViewportSampled.cueOwnsPosition`）；为真时位置机只让恢复目标跟随、
/// 不写可信位置、不落库（行为测：fushi_engine `reading_position_machine_test.dart`
/// 「BUG-3431」）。这里按方法体切出源码钉住两个入口都带上这道门。
///
/// 门本身必须同时要求「跟读在驱动视口」与「当前句映射得出位置」：只看跟读门时，
/// 音频停在没有句子的段落（片头、只对齐了部分章节的书）会让两边都不落库。
void main() {
  final String source = File(
    'lib/src/pages/implementations/reader_fushi/navigation.part.dart',
  ).readAsStringSync();

  String methodBody(String signature) {
    final int start = source.indexOf(signature);
    expect(start, isNonNegative, reason: '$signature must exist');
    final int end = source.indexOf('\n  }\n', start);
    expect(end, greaterThan(start), reason: '$signature body must end');
    return source.substring(start, end);
  }

  for (final String signature in <String>[
    'Future<void> _refreshProgress() async {',
    'Future<void> _syncPositionFromWebViewProgress() async {',
  ]) {
    test('$signature hands the cue-ownership gate to the position machine', () {
      final String body = methodBody(signature);
      final int sample = body.indexOf('ViewportSampled(');
      expect(
        sample,
        isNonNegative,
        reason: 'live reads go through the machine',
      );
      expect(
        body.substring(sample),
        contains('cueOwnsPosition: _cueOwnsReadingPosition,'),
        reason: 'the viewport must not own the position while following',
      );
      expect(
        body.contains('_persistPosition('),
        isFalse,
        reason: 'persistence is scheduled by the machine only',
      );
    });
  }

  test('the cue owns the position only when it maps to one', () {
    final int start = source.indexOf('bool get _cueOwnsReadingPosition =>');
    expect(start, isNonNegative, reason: 'owner gate must exist');
    final int end = source.indexOf(';', start);
    final String gate = source.substring(start, end);
    expect(
      gate,
      contains('_audiobook.controller?.shouldRevealCurrentCue == true'),
      reason: 'only while following does the cue drive the viewport',
    );
    expect(
      gate,
      contains('_readingPositionFromCurrentCue() != null'),
      reason:
          'an unmapped cue cannot write a position, so the viewport must '
          'stay the owner instead of nobody persisting it',
    );
    final String sync = methodBody('void _syncPositionFromCurrentCue() {');
    expect(
      sync,
      contains('_readingPositionFromCurrentCue()'),
      reason: 'the gate and the cue save must share one mapping',
    );
  });
}
