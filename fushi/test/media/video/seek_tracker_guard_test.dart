import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 架构重构 H4 的守卫：「seek 落地了没有」只有 [SeekTracker] 一处记账，落地与否只听
/// 播放后端的事件。再写一套「从轮询到的位置去猜 + 配一个拍数上限」就红。
///
/// 原先四套（BUG-179 / 378 / 796 / 1288 / 2731 / 3313 / 3488）：
/// - `_seekSnapGraceTicksLeft`（跳句高亮，16 拍）
/// - `_plainSeekTargetMs` / `plainSeekLanded`（字幕活动集，16 拍）
/// - `_pendingSeekLandingMs` / `_checkSeekLanded`（按当前位置重开流，推进满 1 秒）
/// - `_restoreTargetMs` / `_restoreGuardTicksLeft`（恢复进度的写入守护，80 拍）
void main() {
  final String controller = File(
    'lib/src/media/video/video_player_controller.dart',
  ).readAsStringSync();

  test('四套位置猜测守卫的标识符不再出现在 lib/', () {
    final RegExp banned = RegExp(
      r'_seekSnapGraceTicks|_plainSeekTargetMs|_plainSeekFromMs|'
      r'plainSeekLanded|_plainSeekLandedAt|_pendingSeekLandingMs|'
      r'_pendingSeekDispatched|_checkSeekLanded|_setPendingSeekLanding|'
      r'_confirmSeekDispatched|_restoreTargetMs|_restoreGuardTicksLeft|'
      r'_restoreGuardGraceTicks|_isRestoringPast|_kSeekSettledAdvanceMs|'
      r'_reconcileSeekInFlightPosition',
    );
    final List<String> hits = <String>[];
    for (final FileSystemEntity entity in Directory(
      'lib',
    ).listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final List<String> lines = entity.readAsLinesSync();
      for (int i = 0; i < lines.length; i++) {
        if (banned.hasMatch(lines[i])) {
          hits.add('${entity.path.replaceAll(r'\', '/')}:${i + 1}');
        }
      }
    }
    expect(hits, isEmpty, reason: '用 SeekTracker 的在途记录，不要另起一套位置猜测守卫');
  });

  test('播放器控制器里没有按拍数 / 推进量计的 seek 配额', () {
    // 「…Ticks = <数字>」「…TicksLeft」这类拍数配额，凡名字带 seek / restore / landing 的。
    final RegExp quota = RegExp(
      r'(seek|restore|landing)\w*(Ticks|TicksLeft|GraceMs|AdvanceMs)\b',
      caseSensitive: false,
    );
    final List<String> hits = <String>[
      for (final RegExpMatch m in quota.allMatches(controller)) m.group(0)!,
    ];
    expect(hits, isEmpty);
  });

  test('在途记录只在控制器的登记口开：begin 的调用点是固定的几处', () {
    // _noteSeekIssued（所有用户 seek 的唯一登记口）+ load 的起播点两次 + 测试钩子一次。
    expect('_seekTracker.begin('.allMatches(controller).length, 4);
    // 落地 / 失败只由后端事件驱动。
    expect('_seekTracker.onLanded('.allMatches(controller).length, 1);
    expect('_seekTracker.onFailed('.allMatches(controller).length, 1);
    final int at = controller.indexOf('void _onBackendSeekEvent(');
    expect(at, isNonNegative);
    final String body = controller.substring(at, at + 600);
    expect(body.contains('_seekTracker.onLanded('), isTrue);
    expect(body.contains('_seekTracker.onFailed('), isTrue);
  });

  test('每个发 seek 的入口都经登记口', () {
    for (final String entry in <String>[
      'Future<void> seekMs(',
      'Future<void> _rawSeekMs(',
      'void notifyExternalSeek(',
    ]) {
      final int at = controller.indexOf(entry);
      expect(at, isNonNegative, reason: entry);
      expect(
        controller.substring(at, at + 2500).contains('_noteSeekIssued('),
        isTrue,
        reason: '$entry 必须经 _noteSeekIssued 登记在途记录',
      );
    }
  });

  test('会回报 seek 收场的后端都接到了 SeekTracker', () {
    expect(
      controller.contains('platform.seekEvents.listen(_onNativeSeekEvent)'),
      isTrue,
      reason: 'libmpv：media_kit 补丁的 NativePlayer.seekEvents',
    );
    expect(
      File(
        'lib/src/media/video/web_video_platform_player.dart',
      ).readAsStringSync().contains(
        'implements ExternallyRenderedPlatformPlayer, SeekEventSource',
      ),
      isTrue,
      reason: '网页后端：站点 <video> 的 seek 回执',
    );
    final String overlay = File(
      '../ci/patches/hosted/media_kit-1.2.6/lib/src/player/native/player/real.dart',
    ).readAsStringSync();
    for (final String needle in <String>[
      'Stream<NativeSeekEvent> get seekEvents',
      'generated.mpv_event_id.MPV_EVENT_SEEK',
      'generated.mpv_event_id.MPV_EVENT_PLAYBACK_RESTART',
      '_seekPipeline.fileChanged()',
      '_seekPipeline.disposed()',
    ]) {
      expect(overlay.contains(needle), isTrue, reason: needle);
    }
  });
}
