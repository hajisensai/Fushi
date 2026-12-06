import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fushi/src/media/video/video_asbplayer_config.dart';
import 'package:fushi/src/media/video/video_player_shortcuts.dart';

import '../../pages/video_fushi_page_source_corpus.dart';

/// 快进键「短按快进、长按临时倍速」（对齐 B 站网页播放器）。
///
/// 按下沿由视频页主通道过完全部门控后接管（不立刻快进），后续事件由纯函数
/// [resolveSeekForwardTapHoldFollowUp] 判：阈值前松开 = 快进一次；已进入临时倍速后
/// 松开 = 恢复原速、不快进；按住期间的 OS 重复沿一律吞掉，不再连发快进。
///
/// 视频页本身要真实 libmpv 播放器（宿主没有），页内接线由末组源码守卫钉住：开关真的
/// 门住按下沿接管、follow-up 处理排在主通道之前、长按走共用的临时倍速进入 / 恢复。
/// 设置覆盖测试 `kCoveredElsewhere['video/Hold → for temporary speed']` 指向本文件。
String _flat(String v) =>
    v.replaceAll(RegExp(r'\s+'), '').replaceAll(',)', ')');

String _region(String src, String startSig, String endSig) {
  final int start = src.indexOf(startSig);
  expect(start, greaterThanOrEqualTo(0), reason: 'missing $startSig');
  final int end = src.indexOf(endSig, start + startSig.length);
  expect(end, greaterThan(start), reason: 'missing $endSig after $startSig');
  return src.substring(start, end);
}

void main() {
  const LogicalKeyboardKey right = LogicalKeyboardKey.arrowRight;

  KeyUpEvent up(LogicalKeyboardKey key) => KeyUpEvent(
    physicalKey: PhysicalKeyboardKey.arrowRight,
    logicalKey: key,
    timeStamp: Duration.zero,
  );

  KeyRepeatEvent repeat(LogicalKeyboardKey key) => KeyRepeatEvent(
    physicalKey: PhysicalKeyboardKey.arrowRight,
    logicalKey: key,
    timeStamp: Duration.zero,
  );

  test('阈值前松开 → tapSeek（短按快进一次）', () {
    expect(
      resolveSeekForwardTapHoldFollowUp(
        event: up(right),
        pendingKey: right,
        holdEngaged: false,
      ),
      SeekForwardTapHoldTransition.tapSeek,
    );
  });

  test('进入临时倍速后松开 → releaseHold（恢复原速，不快进）', () {
    expect(
      resolveSeekForwardTapHoldFollowUp(
        event: up(right),
        pendingKey: right,
        holdEngaged: true,
      ),
      SeekForwardTapHoldTransition.releaseHold,
    );
  });

  test('按住期间的重复沿 → swallow（不再连发快进）', () {
    for (final bool engaged in <bool>[false, true]) {
      expect(
        resolveSeekForwardTapHoldFollowUp(
          event: repeat(right),
          pendingKey: right,
          holdEngaged: engaged,
        ),
        SeekForwardTapHoldTransition.swallow,
      );
    }
  });

  test('没有按住中的快进键、或是别的键 → none（交回既有解析）', () {
    expect(
      resolveSeekForwardTapHoldFollowUp(
        event: up(right),
        pendingKey: null,
        holdEngaged: false,
      ),
      SeekForwardTapHoldTransition.none,
    );
    expect(
      resolveSeekForwardTapHoldFollowUp(
        event: up(LogicalKeyboardKey.arrowLeft),
        pendingKey: right,
        holdEngaged: true,
      ),
      SeekForwardTapHoldTransition.none,
    );
  });

  test('阈值比 OS 默认首个重复沿更早，不会先连发一次快进', () {
    expect(
      kVideoSeekForwardHoldThreshold,
      lessThan(const Duration(milliseconds: 500)),
    );
  });

  test('开关默认开；旧档无键回落默认，关掉能往返', () {
    expect(VideoAsbplayerConfig.defaults.holdSeekForwardSpeed, isTrue);
    expect(VideoAsbplayerConfig.decode('{}').holdSeekForwardSpeed, isTrue);
    final VideoAsbplayerConfig off = VideoAsbplayerConfig.defaults.copyWith(
      holdSeekForwardSpeed: false,
    );
    expect(
      VideoAsbplayerConfig.decode(
        VideoAsbplayerConfig.encode(off),
      ).holdSeekForwardSpeed,
      isFalse,
    );
  });

  group('视频页接线（源码守卫）', () {
    final String src = readVideoFushiSource();

    test('开关门住按下沿：只有开着时 videoSeekForward 的按下沿才转入短按 / 长按判定', () {
      final String shortcut = _flat(
        _region(
          src,
          'bool _handleVideoKeyboardShortcut(KeyEvent event) {',
          'void _beginSeekForwardTapHold(',
        ),
      );
      const String gate =
          'if(action==ShortcutAction.videoSeekForward&&'
          'eventisKeyDownEvent&&'
          '_asbConfig.holdSeekForwardSpeed){'
          '_beginSeekForwardTapHold(event.logicalKey);returntrue;}';
      final int gateAt = shortcut.indexOf(gate);
      expect(gateAt, greaterThanOrEqualTo(0), reason: '开关必须门住按下沿接管');
      expect(
        shortcut.indexOf('callback();returntrue;', gateAt),
        greaterThan(gateAt),
        reason: '关掉开关时仍走原回调（逐次快进）',
      );
    });

    test('follow-up 处理排在主通道之前（否则重复沿会被解析成连发快进）', () {
      final int followUp = src.indexOf(
        'if (_handleSeekForwardTapHoldKey(event)) {',
      );
      final int mainChannel = src.indexOf(
        'if (_handleVideoKeyboardShortcut(event)) {',
      );
      expect(followUp, greaterThanOrEqualTo(0));
      expect(mainChannel, greaterThan(followUp));
    });

    test('长按进入 / 松开恢复走共用的临时倍速入口，短按走同一个快进回调', () {
      final String begin = _flat(
        _region(
          src,
          'void _beginSeekForwardTapHold(',
          'bool _handleSeekForwardTapHoldKey(',
        ),
      );
      expect(begin, contains('Timer(kVideoSeekForwardHoldThreshold'));
      expect(
        begin,
        contains('_runWhenImmersiveAllowsShortcuts(_engageHoldSpeed);'),
      );
      final String followUp = _flat(
        _region(
          src,
          'bool _handleSeekForwardTapHoldKey(',
          'void _endSeekForwardTapHold(',
        ),
      );
      expect(followUp, contains('[ShortcutAction.videoSeekForward]?.call();'));
      expect(
        followUp,
        contains(
          'caseSeekForwardTapHoldTransition.releaseHold:'
          '_endSeekForwardTapHold();_releaseHoldSpeed();',
        ),
      );
    });
  });
}
