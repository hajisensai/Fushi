import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fushi/src/media/video/video_asbplayer_config.dart';
import 'package:fushi/src/media/video/video_player_shortcuts.dart';

/// 快进键「短按快进、长按临时倍速」（对齐 B 站网页播放器）。
///
/// 按下沿由视频页主通道过完全部门控后接管（不立刻快进），后续事件由纯函数
/// [resolveSeekForwardTapHoldFollowUp] 判：阈值前松开 = 快进一次；已进入临时倍速后
/// 松开 = 恢复原速、不快进；按住期间的 OS 重复沿一律吞掉，不再连发快进。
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
}
