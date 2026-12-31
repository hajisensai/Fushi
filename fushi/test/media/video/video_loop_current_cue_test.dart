import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' hide ModifierKey;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/video_loop_cue_badge.dart';
import 'package:fushi/src/media/video/video_player_controller.dart';
import 'package:fushi/src/media/video/video_player_shortcuts.dart';
import 'package:fushi/src/shortcuts/shortcut_action.dart';
import 'package:fushi/src/shortcuts/shortcut_defaults.dart';
import 'package:fushi/src/shortcuts/shortcut_registry.dart';
import 'package:fushi/src/shortcuts/input_binding.dart';
import 'package:fushi_audio/fushi_audio.dart';

// Ix4j5SKUth：视频「循环当前句」开关（默认不绑键）。
//
// 控制器层钉死状态机：开着时**自然播放**到达武装句句尾才回到它的句首（前导只取
// 句间空白）；显式 seek（±秒 / 拖进度条 / 跳句）撤武装，不会把人拽回原句；
// 回绕之后滞后的旧位置 tick 不连发；暂停中不回绕；一次性「播完就停」优先；关掉即恢复
// 正常往下播。UI 层：常驻标记随开关显隐、点它关闭；页面接线源码守卫。
import '../../helpers/best_known_position.dart';
import '../../helpers/source_guard.dart';
import '../../pages/video_fushi_page_source_corpus.dart';
import '../../helpers/fake_seek_backend.dart';

AudioCue _cue(int i, int s, int e) => AudioCue()
  ..bookKey = 'video/1'
  ..chapterHref = 'video://default'
  ..sentenceIndex = i
  ..textFragmentId = ''
  ..text = 'line$i'
  ..startMs = s
  ..endMs = e
  ..audioFileIndex = 0;

/// cue1 = 2000–3000，前一句起点 0 → 跳句落点 = 2000 - preRoll。
const int _cue1Landing = 2000 - VideoPlayerController.kCueSeekPreRollMs;

({VideoPlayerController c, List<String> actions}) _setUp({
  bool playing = true,
}) {
  final List<String> actions = <String>[];
  final VideoPlayerController c = trackedVideoController();
  c.setCues(<AudioCue>[
    _cue(0, 0, 1000),
    _cue(1, 2000, 3000),
    _cue(2, 3000, 4000),
    _cue(3, 6000, 7000),
  ]);
  c.debugSetSubtitleEndHoldHooksForTesting(
    isPlaying: () => playing,
    onPause: () async => actions.add('pause'),
    onPlay: () async => actions.add('play'),
  );
  return (c: c, actions: actions);
}

void main() {
  group('VideoPlayerController 循环当前句', () {
    testWidgets('两拍之间字幕已换句：快捷键跟随画面，回绕不带入前句', (WidgetTester tester) async {
      final (:VideoPlayerController c, actions: _) = _setUp();
      addTearDown(c.dispose);
      final FushiShortcutRegistry registry = FushiShortcutRegistry()
        ..loadDefaults(TargetPlatform.windows)
        ..updateBinding(
          ShortcutAction.videoToggleLoopCurrentSubtitle,
          const ShortcutBindingSet(
            keyboardBindings: <InputBinding>[
              InputBinding(key: LogicalKeyboardKey.f8),
            ],
          ),
        );
      await tester.pumpWidget(
        Focus(
          autofocus: true,
          onKeyEvent: (FocusNode node, KeyEvent event) {
            final VideoKeyboardResolution hit = resolveVideoKeyboardShortcut(
              registry,
              event,
              modifiers: currentKeyboardModifiers(HardwareKeyboard.instance),
              hasEditableFocus: false,
              hasVisiblePopup: false,
              videoSurfaceHoldsFocus: node.hasPrimaryFocus,
              videoNavigablePanelOpen: false,
            );
            if (hit.dispatch != VideoKeyboardDispatch.run ||
                hit.action != ShortcutAction.videoToggleLoopCurrentSubtitle) {
              return KeyEventResult.ignored;
            }
            c.setLoopCurrentCue(!c.loopCurrentCue);
            return KeyEventResult.handled;
          },
          child: const SizedBox(),
        ),
      );
      await tester.pump();
      c.debugUpdateCueForPosition(2950);
      c.debugSetPositionForTesting(3020);
      c.debugSyncRenderActivityToClock();
      expect(c.activeCues, <AudioCue>[c.cues[2]]);
      expect(c.currentCueIndex, 1, reason: '125ms tick 还没到');

      await tester.sendKeyEvent(LogicalKeyboardKey.f8);
      expect(c.loopCurrentCue, isTrue);
      c.debugUpdateCueForPosition(3100);
      expect(seekBackendOf(c).commands, isEmpty, reason: '不能回绕上一句');
      c.debugUpdateCueForPosition(4010);
      expect(bestKnownMs(c.resumePositionMs), 3000);
    });

    test('句间空白开启循环不追回前句，进入下一句后才循环', () {
      final (:VideoPlayerController c, actions: _) = _setUp();
      addTearDown(c.dispose);
      c.debugUpdateCueForPosition(950);
      c.debugSetPositionForTesting(1020);
      c.debugSyncRenderActivityToClock();
      expect(c.activeCues, isEmpty);
      c.setLoopCurrentCue(true);
      c.debugUpdateCueForPosition(1100);
      expect(seekBackendOf(c).commands, isEmpty);
      c.debugUpdateCueForPosition(2100);
      c.debugUpdateCueForPosition(3100);
      expect(bestKnownMs(c.resumePositionMs), _cue1Landing);
    });

    test('首尾相接恰好踩到分界，或后句提前出现，均不能换掉已选的句子', () {
      for (final int nextStart in <int>[3000, 2950]) {
        final (:VideoPlayerController c, actions: _) = _setUp();
        addTearDown(c.dispose);
        c.setCues(<AudioCue>[_cue(0, 2000, 3000), _cue(1, nextStart, 4000)]);
        c.debugUpdateCueForPosition(2500);
        c.setLoopCurrentCue(true);
        c.debugUpdateCueForPosition(nextStart);
        c.debugUpdateCueForPosition(3010);
        expect(seekBackendOf(c).commands, hasLength(1), reason: '$nextStart');
        expect(bestKnownMs(c.resumePositionMs), _cue1Landing);
      }
    });

    test('有限循环按调轴后的字幕取句，前导最多用完真实间隔，连续回绕不漂移', () {
      const int delay = 250;
      for (final int gap in <int>[-40, 0, 60, 500]) {
        final (:VideoPlayerController c, actions: _) = _setUp();
        addTearDown(c.dispose);
        c.setCues(<AudioCue>[_cue(0, 0, 2000 - gap), _cue(1, 2000, 3000)]);
        c.debugSetDelayMsForTesting(delay, positionMs: 1400 + delay);
        c.debugSetPositionForTesting(2010 + delay);
        c.debugSyncRenderActivityToClock();
        expect(c.activeCues, contains(c.cues[1]));
        c.startCueLoop(times: 2);
        c.debugUpdateCueForPosition(2125 + delay);
        expect(seekBackendOf(c).commands, isEmpty, reason: 'gap=$gap');

        for (int i = 1; i <= 2; i++) {
          c.debugUpdateCueForPosition(3010 + delay);
          expect(seekBackendOf(c).commands, hasLength(i));
          final int landing =
              2000 +
              delay -
              gap.clamp(0, VideoPlayerController.kCueSeekPreRollMs);
          expect(bestKnownMs(c.resumePositionMs), landing, reason: 'gap=$gap');
          landSeek(c, positionMs: landing - 1);
          c.debugSetPositionForTesting(landing - 1);
          c.debugUpdateCueForPosition(landing - 1);
          if (gap < VideoPlayerController.kCueSeekPreRollMs) {
            expect(c.currentCueIndex, 1, reason: '落地差 1ms 不应串到前句');
          }
          c.debugSetPositionForTesting(2200 + delay);
          c.debugUpdateCueForPosition(2200 + delay);
        }
        expect(c.loopCurrentCue, isFalse);
      }
    });

    test('跳句在途开启循环，播放器滞后的旧位置不能触发回绕', () async {
      final (:VideoPlayerController c, actions: _) = _setUp();
      addTearDown(c.dispose);
      c.debugSetPositionForTesting(6500);
      c.debugUpdateCueForPosition(6500);
      await c.skipToCue(c.cues[1]);
      c.setLoopCurrentCue(true);
      c.debugUpdateCueForPosition(6550);
      expect(seekBackendOf(c).commands, hasLength(1));
      landSeek(c);
      c.debugSetPositionForTesting(2200);
      c.debugUpdateCueForPosition(2200);
      c.debugUpdateCueForPosition(3100);
      expect(seekBackendOf(c).commands, hasLength(2));
      expect(bestKnownMs(c.resumePositionMs), _cue1Landing);
    });

    test('位置停在句尾整点等落地：只回绕一次、只扣一次次数', () {
      // 后句首尾相接 / 句后有空白。
      for (final int nextStart in <int>[3000, 3500]) {
        final (:VideoPlayerController c, actions: _) = _setUp();
        addTearDown(c.dispose);
        c.setCues(<AudioCue>[_cue(0, 2000, 3000), _cue(1, nextStart, 4000)]);
        c.startCueLoop(times: 3);
        for (int round = 1; round <= 2; round++) {
          c.debugUpdateCueForPosition(2500);
          for (int tick = 0; tick < 6; tick++) {
            c.debugUpdateCueForPosition(3000);
          }
          expect(
            seekBackendOf(c).commands,
            hasLength(round),
            reason: 'nextStart=$nextStart',
          );
          expect(c.loopRepeatsRemaining, 3 - round);
          landSeek(c);
        }
      }
    });

    test('没有 seek 回报的后端：停在句尾整点同样只回绕一次', () {
      final VideoPlayerController c = VideoPlayerController();
      addTearDown(c.dispose);
      c.setCues(<AudioCue>[_cue(0, 2000, 3000), _cue(1, 3500, 4000)]);
      c.debugSetSubtitleEndHoldHooksForTesting(
        isPlaying: () => true,
        onPause: () async {},
        onPlay: () async {},
      );
      c.startCueLoop(times: 3);
      c.debugUpdateCueForPosition(2500);
      c.debugUpdateCueForPosition(3000);
      expect(c.loopRepeatsRemaining, 2);
      final SeekIssue rewind = c.latestSeekIssue;
      for (int tick = 0; tick < 5; tick++) {
        c.debugUpdateCueForPosition(3000);
      }
      expect(rewind.isLatestOf(c), isTrue);
      expect(c.loopRepeatsRemaining, 2);
    });

    test('重播本句在途：滞后的旧位置走过句尾不算播完一遍', () async {
      final (:VideoPlayerController c, actions: _) = _setUp();
      addTearDown(c.dispose);
      c.startCueLoop(times: 3);
      c.debugUpdateCueForPosition(2800);
      await c.skipToCue(c.cues[1]);
      c.debugUpdateCueForPosition(2950);
      c.debugUpdateCueForPosition(3075);
      expect(seekBackendOf(c).commands, hasLength(1), reason: '只有跳句那一次');
      expect(c.loopRepeatsRemaining, 3);
      landSeek(c);
      c.debugUpdateCueForPosition(2200);
      c.debugUpdateCueForPosition(3075);
      expect(seekBackendOf(c).commands, hasLength(2));
      expect(c.loopRepeatsRemaining, 2);
    });

    test('前句中插入较短的字幕时，前导仍受那条较长前句的结束时刻约束', () {
      final (:VideoPlayerController c, actions: _) = _setUp();
      addTearDown(c.dispose);
      c.setCues(<AudioCue>[
        _cue(0, 0, 1990),
        _cue(1, 1000, 1500),
        _cue(2, 2000, 3000),
        _cue(3, 2000, 3000),
      ]);
      c.debugUpdateCueForPosition(2100);
      c.setLoopCurrentCue(true);
      c.debugUpdateCueForPosition(3010);
      expect(bestKnownMs(c.resumePositionMs), 1990);
    });

    test('主动跳句后刚跨过句尾，旧快照不能把快捷键留在上一句', () async {
      final (:VideoPlayerController c, actions: _) = _setUp();
      addTearDown(c.dispose);
      await c.skipToCue(c.cues[1]);
      landSeek(c);
      c.debugUpdateCueForPosition(2950);
      c.debugSetPositionForTesting(3020);
      c.debugSyncRenderActivityToClock();
      expect(c.activeCues, <AudioCue>[c.cues[2]]);
      c.setLoopCurrentCue(true);
      c.debugUpdateCueForPosition(3120);
      expect(seekBackendOf(c).commands, hasLength(1));
      c.debugUpdateCueForPosition(4010);
      expect(bestKnownMs(c.resumePositionMs), 3000);
    });

    test('开着：自然播过句尾回到句首（相邻下一句与 gap 两条路径）', () {
      final (:VideoPlayerController c, actions: _) = _setUp();
      addTearDown(c.dispose);
      c.setLoopCurrentCue(true);
      SeekIssue gen0 = c.latestSeekIssue;
      c.debugUpdateCueForPosition(2500); // 进入 cue1 → 武装
      c.debugUpdateCueForPosition(3100); // 越过句尾进入首尾相接的 cue2
      expect(gen0.isLatestOf(c), isFalse, reason: '回绕一次');
      gen0 = c.latestSeekIssue;
      expect(bestKnownMs(c.resumePositionMs), _cue1Landing);

      // 滞后的旧位置 tick（seek 还没落地）不连发回绕。
      c.debugUpdateCueForPosition(3200);
      expect(gen0.isLatestOf(c), isTrue);

      landSeek(c);
      // 落回句首、重新进入句内 → 再次武装；这次句尾后是 gap（cue2 → cue3 之间）。
      c.debugUpdateCueForPosition(2100);
      c.debugUpdateCueForPosition(2900);
      c.debugUpdateCueForPosition(3050);
      expect(gen0.isLatestOf(c), isFalse);
      gen0 = c.latestSeekIssue;
    });

    test('句尾后落进 gap 也回绕', () {
      final (:VideoPlayerController c, actions: _) = _setUp();
      addTearDown(c.dispose);
      c.setLoopCurrentCue(true);
      SeekIssue gen0 = c.latestSeekIssue;
      c.debugUpdateCueForPosition(3500); // cue2 3000–4000
      c.debugUpdateCueForPosition(4300); // gap
      expect(gen0.isLatestOf(c), isFalse);
      gen0 = c.latestSeekIssue;
    });

    test('关着：照常往下播，不回绕', () {
      final (:VideoPlayerController c, actions: _) = _setUp();
      addTearDown(c.dispose);
      SeekIssue gen0 = c.latestSeekIssue;
      c.debugUpdateCueForPosition(2500);
      c.debugUpdateCueForPosition(3100);
      expect(gen0.isLatestOf(c), isTrue);
    });

    test('显式 seek 离开武装句（±秒 / 跳句）不被拽回', () async {
      final (:VideoPlayerController c, actions: _) = _setUp();
      addTearDown(c.dispose);
      c.setLoopCurrentCue(true);
      c.debugUpdateCueForPosition(2500); // 武装 cue1
      SeekIssue gen0 = c.latestSeekIssue;
      await c.seekMs(5000); // 用户 seek 到 gap（seek 内的权威同步就会读到 5000）
      c.debugUpdateCueForPosition(5100);
      expect(gen0.isLatestOf(c), isFalse, reason: '只有用户那一次 seek，没有回绕');
      gen0 = c.latestSeekIssue;
    });

    test('进度条拖走（fork 内部直发 seek，只有 clearSeekTargetSnap 信号）不被拽回', () {
      final (:VideoPlayerController c, actions: _) = _setUp();
      addTearDown(c.dispose);
      c.setLoopCurrentCue(true);
      c.debugUpdateCueForPosition(2500); // 武装 cue1
      c.clearSeekTargetSnap(); // 进度条开始拖动
      SeekIssue gen0 = c.latestSeekIssue;
      c.debugUpdateCueForPosition(6500); // 拖到 cue3
      expect(gen0.isLatestOf(c), isTrue);
    });

    test('跳到别的句：循环的是新进入的那句', () async {
      final (:VideoPlayerController c, actions: _) = _setUp();
      addTearDown(c.dispose);
      c.setLoopCurrentCue(true);
      c.debugUpdateCueForPosition(2500);
      await c.skipToCue(c.cues[3]);
      landSeek(c);
      c.debugUpdateCueForPosition(6500); // 进入 cue3 → 武装
      SeekIssue gen = c.latestSeekIssue;
      c.debugUpdateCueForPosition(7200);
      expect(gen.isLatestOf(c), isFalse);
      gen = c.latestSeekIssue;
    });

    test('暂停中不回绕（逐帧步进越过句尾不算播完）', () {
      final (:VideoPlayerController c, actions: _) = _setUp(playing: false);
      addTearDown(c.dispose);
      c.setLoopCurrentCue(true);
      SeekIssue gen0 = c.latestSeekIssue;
      c.debugUpdateCueForPosition(2500);
      c.debugUpdateCueForPosition(3100);
      expect(gen0.isLatestOf(c), isTrue);
    });

    test('一次性「播完这句就停」优先于循环', () async {
      final (:VideoPlayerController c, :List<String> actions) = _setUp();
      addTearDown(c.dispose);
      c.setLoopCurrentCue(true);
      await c.replayCue(c.cues[1]);
      actions.clear();
      landSeek(c);
      c.debugUpdateCueForPosition(2500);
      c.debugUpdateCueForPosition(3100);
      await Future<void>.delayed(Duration.zero);
      expect(actions, contains('pause'), reason: '句尾停下');
    });

    test('开关只在翻转时通知 loopCurrentCueListenable', () {
      final (:VideoPlayerController c, actions: _) = _setUp();
      addTearDown(c.dispose);
      final ValueListenable<bool> l = c.loopCurrentCueListenable;
      int notified = 0;
      l.addListener(() => notified++);
      c.setLoopCurrentCue(true);
      c.setLoopCurrentCue(true);
      c.setLoopCurrentCue(false);
      expect(notified, 2);
      expect(c.loopCurrentCue, isFalse);
    });
  });

  group('VideoLoopCueBadge', () {
    testWidgets('随开关显隐，点它回调（关闭循环）', (WidgetTester tester) async {
      int taps = 0;
      Widget build(bool active) => MaterialApp(
        home: Scaffold(
          body: Center(
            child: VideoLoopCueBadge(
              active: active,
              label: '循环当前句',
              tooltip: '点击停止循环',
              onTap: () => taps++,
              surfaceColor: Colors.black,
              textColor: Colors.white,
            ),
          ),
        ),
      );
      await tester.pumpWidget(build(false));
      expect(find.text('循环当前句'), findsNothing);
      await tester.pumpWidget(build(true));
      await tester.pumpAndSettle();
      expect(find.text('循环当前句'), findsOneWidget);
      await tester.tap(find.text('循环当前句'));
      expect(taps, 1);
      await tester.pumpWidget(build(false));
      await tester.pumpAndSettle();
      expect(find.text('循环当前句'), findsNothing);
    });
  });

  test('默认空绑定（不抢 R / Ctrl+R）', () {
    for (final TargetPlatform platform in TargetPlatform.values) {
      final ShortcutBindingSet set = ShortcutDefaults.forPlatform(
        platform,
      )[ShortcutAction.videoToggleLoopCurrentSubtitle]!;
      expect(set.keyboardBindings, isEmpty, reason: '$platform');
      expect(set.gamepadBindings, isEmpty, reason: '$platform');
    }
  });

  test('视频页接线：动作切换控制器循环态，画面挂常驻标记', () {
    final String src = readVideoFushiSource();
    expect(
      src.contains('_runWhenImmersiveAllowsShortcuts(_toggleLoopCurrentCue)'),
      isTrue,
    );
    final String toggle = methodBody(src, 'void _toggleLoopCurrentCue()');
    expect(toggle, contains('controller.setLoopCurrentCue(next)'));
    expect(src.contains('_buildLoopCueBadgeOverlay(controller),'), isTrue);
    final String overlay = methodBody(src, 'Widget _buildLoopCueBadgeOverlay(');
    expect(overlay, contains('controller.loopCurrentCueListenable'));
    expect(overlay, contains('VideoLoopCueBadge('));
  });
}
