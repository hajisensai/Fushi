import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/subtitle_touch_lookup.dart';
import 'package:fushi/src/media/video/video_long_press_session_detector.dart';
import 'package:fushi/src/media/video/video_player_controller.dart';
import 'package:fushi/src/media/video/video_subtitle_overlay.dart';
import 'package:fushi/src/utils/misc/lookup_dismiss_barrier.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../helpers/shaped_lookup_text_test_helpers.dart';
import '../helpers/source_guard.dart';
import 'video_fushi_page_source_corpus.dart';

/// 触摸查词手势与播放器手势的归属（反馈 3g6YdW5W91，[SubtitleTouchLookup]）。
///
/// 用真的 vendored 控制条、真字幕层、真长按倍速检测器，按页面 `_buildVideoControlsInner`
/// 的层次叠起来；只有页面自己的双击记账（旁路 Listener）在这里照抄，它的接线由文件末尾
/// 的源码守卫钉住。
class _FakePlayer extends Fake implements Player {
  int toggles = 0;

  @override
  PlayerState get state => const PlayerState();

  @override
  PlayerStream get stream => PlayerStream(
    const Stream<Playlist>.empty(),
    const Stream<bool>.empty(),
    const Stream<bool>.empty(),
    const Stream<Duration>.empty(),
    const Stream<Duration>.empty(),
    const Stream<double>.empty(),
    const Stream<double>.empty(),
    const Stream<double>.empty(),
    const Stream<bool>.empty(),
    const Stream<double>.empty(),
    const Stream<Duration>.empty(),
    const Stream<PlaylistMode>.empty(),
    const Stream<bool>.empty(),
    const Stream<AudioParams>.empty(),
    const Stream<VideoParams>.empty(),
    const Stream<double?>.empty(),
    const Stream<AudioDevice>.empty(),
    const Stream<List<AudioDevice>>.empty(),
    const Stream<Track>.empty(),
    const Stream<Tracks>.empty(),
    const Stream<int?>.empty(),
    const Stream<int?>.empty(),
    const Stream<List<String>>.empty(),
    const Stream<PlayerLog>.empty(),
    const Stream<String>.empty(),
  );

  // 类型由被覆盖的 `Player.platform`（PlatformPlayer?，未从 barrel 导出）推断。
  @override
  // ignore: type_annotate_public_apis, prefer_typing_uninitialized_variables
  var platform;

  @override
  Future<void> playOrPause() async => toggles++;
}

class _FakeVideoController extends Fake implements VideoController {
  _FakeVideoController(this.player);

  @override
  final Player player;

  @override
  final ValueNotifier<PlatformVideoController?> notifier =
      ValueNotifier<PlatformVideoController?>(null);

  @override
  final ValueNotifier<int?> id = ValueNotifier<int?>(null);

  @override
  final ValueNotifier<Rect?> rect = ValueNotifier<Rect?>(null);
}

class _Signal extends ChangeNotifier {
  void poke() => notifyListeners();
}

/// 一次手势之后各方收到了什么。
class _Harness {
  final _FakePlayer player = _FakePlayer();
  final ValueNotifier<bool> controlsVisible = ValueNotifier<bool>(false);
  final _Signal surfaceTap = _Signal();
  final Set<int> lookupPointers = <int>{};
  final Set<int> tapPointers = <int>{};
  late final VideoPlayerController subtitles;
  final List<int> lookups = <int>[];
  final List<String> sentences = <String>[];
  int controlToggles = 0;
  int playerDoubleTaps = 0;
  int speedUps = 0;
  DateTime? _lastAt;
  Offset? _lastPosition;

  ({int lookups, int controls, int doubles, int speed}) get result => (
    lookups: lookups.length,
    controls: controlToggles,
    doubles: playerDoubleTaps,
    speed: speedUps,
  );

  /// 页面 `_handleVideoPointerUp` 的双击记账（400ms / 48px，看抬起）。
  void onPointerUp(PointerUpEvent event) {
    if (lookupPointers.remove(event.pointer)) {
      _lastAt = null;
      _lastPosition = null;
      return;
    }
    final DateTime now = DateTime.now();
    final DateTime? lastAt = _lastAt;
    final Offset? lastPosition = _lastPosition;
    _lastAt = now;
    _lastPosition = event.position;
    if (lastAt == null || lastPosition == null) return;
    if (now.difference(lastAt) > const Duration(milliseconds: 400)) return;
    if ((event.position - lastPosition).distance > 48) return;
    _lastAt = null;
    _lastPosition = null;
    playerDoubleTaps++;
  }
}

VideoPlayerController _subtitleController() {
  final VideoPlayerController c = VideoPlayerController();
  c.setCues(<AudioCue>[
    AudioCue()
      ..bookKey = 'b'
      ..chapterHref = 'ch'
      ..sentenceIndex = 0
      ..textFragmentId = '#s1'
      ..text = '字幕文字'
      ..startMs = 0
      ..endMs = 5000
      ..audioFileIndex = 0,
    AudioCue()
      ..bookKey = 'b'
      ..chapterHref = 'ch'
      ..sentenceIndex = 1
      ..textFragmentId = '#s2'
      ..text = '别的句子'
      ..startMs = 5000
      ..endMs = 6000
      ..audioFileIndex = 0,
  ]);
  c.debugUpdateCueForPosition(100);
  return c;
}

Future<_Harness> _pump(
  WidgetTester tester,
  VideoSubtitleLookupTrigger trigger, {
  TargetPlatform platform = TargetPlatform.android,
}) async {
  await tester.binding.setSurfaceSize(const Size(874, 402));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final _Harness h = _Harness();
  h.controlsVisible.addListener(() => h.controlToggles++);
  final VideoPlayerController subtitles = _subtitleController();
  h.subtitles = subtitles;
  addTearDown(subtitles.dispose);
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(platform: platform),
      home: Scaffold(
        body: Video(
          controller: _FakeVideoController(h.player),
          wakelock: false,
          pauseUponEnteringBackgroundMode: false,
          subtitleViewConfiguration: const SubtitleViewConfiguration(
            visible: false,
          ),
          controls: (VideoState state) {
            final MaterialVideoControlsThemeData mobile =
                MaterialVideoControlsThemeData(
                  visibilityNotifier: h.controlsVisible,
                  surfaceTapSignal: h.surfaceTap,
                );
            final MaterialDesktopVideoControlsThemeData desktop =
                MaterialDesktopVideoControlsThemeData(
                  visibilityNotifier: h.controlsVisible,
                  surfaceTapSignal: h.surfaceTap,
                  touchTapTogglesControls: true,
                  toggleFullscreenOnDoublePress: false,
                );
            return MaterialVideoControlsTheme(
              normal: mobile,
              fullscreen: mobile,
              child: MaterialDesktopVideoControlsTheme(
                normal: desktop,
                fullscreen: desktop,
                child: Listener(
                  behavior: HitTestBehavior.translucent,
                  onPointerUp: h.onPointerUp,
                  child: VideoLongPressSessionDetector(
                    onLongPressStart: (_) => h.speedUps++,
                    onLongPressMoveUpdate: (_) {},
                    onLongPressEnd: () {},
                    child: Stack(
                      children: <Widget>[
                        Positioned.fill(child: AdaptiveVideoControls(state)),
                        Positioned.fill(
                          child: VideoSubtitleOverlay(
                            controller: subtitles,
                            onCharTap: (String sentence, int index, _, _) {
                              h.lookups.add(index);
                              h.sentences.add(sentence);
                            },
                            touchLookup: SubtitleTouchLookup(
                              trigger: () => trigger,
                              onTap: h.surfaceTap.poke,
                              onTapPointer: h.tapPointers.add,
                              onLookupPointer: h.lookupPointers.add,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    ),
  );
  await tester.pump();
  h.controlToggles = 0;
  return h;
}

/// 让控制条自动隐藏计时走完。
Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 5));
}

enum _Gesture { tap, doubleTap, longPress }

Future<void> _perform(
  WidgetTester tester,
  _Gesture gesture,
  Offset at, {
  PointerDeviceKind kind = PointerDeviceKind.touch,
}) async {
  switch (gesture) {
    case _Gesture.tap:
      await tester.tapAt(at, kind: kind);
    case _Gesture.doubleTap:
      await tester.tapAt(at, kind: kind);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tapAt(at + const Offset(2, 2), kind: kind);
    case _Gesture.longPress:
      final TestGesture press = await tester.startGesture(at, kind: kind);
      await tester.pump(const Duration(milliseconds: 700));
      await press.up();
  }
  await tester.pump(const Duration(milliseconds: 400));
}

const ({int lookups, int controls, int doubles, int speed}) _controls = (
  lookups: 0,
  controls: 1,
  doubles: 0,
  speed: 0,
);
const ({int lookups, int controls, int doubles, int speed}) _playerDouble = (
  lookups: 0,
  controls: 0,
  doubles: 1,
  speed: 0,
);
const ({int lookups, int controls, int doubles, int speed}) _speed = (
  lookups: 0,
  controls: 0,
  doubles: 0,
  speed: 1,
);
const ({int lookups, int controls, int doubles, int speed}) _lookup = (
  lookups: 1,
  controls: 0,
  doubles: 0,
  speed: 0,
);

void main() {
  const Offset offSubtitle = Offset(437, 120);

  group('触摸手势归属（移动端控制条）', () {
    const Map<
      VideoSubtitleLookupTrigger,
      Map<_Gesture, ({int lookups, int controls, int doubles, int speed})>
    >
    onSubtitle =
        <
          VideoSubtitleLookupTrigger,
          Map<_Gesture, ({int lookups, int controls, int doubles, int speed})>
        >{
          VideoSubtitleLookupTrigger.tap:
              <_Gesture, ({int lookups, int controls, int doubles, int speed})>{
                _Gesture.tap: _lookup,
                // 真页面里第一击就弹出浮层，第二击落在 barrier 上到不了这里。
                _Gesture.doubleTap: (
                  lookups: 2,
                  controls: 0,
                  doubles: 1,
                  speed: 0,
                ),
                _Gesture.longPress: _speed,
              },
          VideoSubtitleLookupTrigger.longPress:
              <_Gesture, ({int lookups, int controls, int doubles, int speed})>{
                _Gesture.tap: _controls,
                _Gesture.doubleTap: _playerDouble,
                _Gesture.longPress: _lookup,
              },
          VideoSubtitleLookupTrigger.doubleTap:
              <_Gesture, ({int lookups, int controls, int doubles, int speed})>{
                _Gesture.tap: _controls,
                _Gesture.doubleTap: _lookup,
                _Gesture.longPress: _speed,
              },
        };
    const Map<_Gesture, ({int lookups, int controls, int doubles, int speed})>
    offSubtitleExpected =
        <_Gesture, ({int lookups, int controls, int doubles, int speed})>{
          _Gesture.tap: _controls,
          _Gesture.doubleTap: _playerDouble,
          _Gesture.longPress: _speed,
        };

    for (final VideoSubtitleLookupTrigger trigger
        in VideoSubtitleLookupTrigger.values) {
      for (final _Gesture gesture in _Gesture.values) {
        testWidgets('触发=${trigger.name}：字幕上${gesture.name}', (
          WidgetTester tester,
        ) async {
          final _Harness h = await _pump(tester, trigger);
          await _perform(tester, gesture, shapedGraphemeCenter(tester, '幕'));
          expect(h.result, onSubtitle[trigger]![gesture]);
          if (h.lookups.isNotEmpty) expect(h.lookups.toSet(), <int>{1});
          await _unmount(tester);
        });

        testWidgets('触发=${trigger.name}：字幕外${gesture.name}照旧归播放器', (
          WidgetTester tester,
        ) async {
          final _Harness h = await _pump(tester, trigger);
          await _perform(tester, gesture, offSubtitle);
          expect(h.result, offSubtitleExpected[gesture]);
          await _unmount(tester);
        });
      }
    }

    testWidgets('连续单击字幕：控制条唤出、再点收起', (WidgetTester tester) async {
      final _Harness h = await _pump(
        tester,
        VideoSubtitleLookupTrigger.longPress,
      );
      await _perform(tester, _Gesture.tap, shapedGraphemeCenter(tester, '幕'));
      expect(h.controlsVisible.value, isTrue);
      await _perform(tester, _Gesture.tap, shapedGraphemeCenter(tester, '幕'));
      expect(h.controlsVisible.value, isFalse);
      expect(h.lookups, isEmpty);
      await _unmount(tester);
    });

    testWidgets('触发=doubleTap：字外一击接字上一击，既不查词也不算双击画面', (
      WidgetTester tester,
    ) async {
      final _Harness h = await _pump(
        tester,
        VideoSubtitleLookupTrigger.doubleTap,
      );
      final Rect glyph = shapedGraphemeRect(tester, '幕');
      await tester.tapAt(glyph.topCenter - const Offset(0, 30));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tapAt(glyph.topCenter + const Offset(0, 6));
      await tester.pump(const Duration(milliseconds: 400));
      expect(h.lookups, isEmpty);
      expect(h.playerDoubleTaps, 0);
      await _unmount(tester);
    });
  });

  for (final VideoSubtitleLookupTrigger trigger
      in VideoSubtitleLookupTrigger.values) {
    testWidgets('鼠标不受触发方式影响（${trigger.name}）：单击字幕即查词', (
      WidgetTester tester,
    ) async {
      final _Harness h = await _pump(
        tester,
        trigger,
        platform: TargetPlatform.windows,
      );
      await _perform(
        tester,
        _Gesture.tap,
        shapedGraphemeCenter(tester, '幕'),
        kind: PointerDeviceKind.mouse,
      );
      expect(h.lookups, <int>[1]);
      expect(h.player.toggles, 0);
      expect(h.lookupPointers, isEmpty);
      await _unmount(tester);
    });
  }

  testWidgets('桌面触屏：单击字幕走桌面控制条自己的触屏单击（显隐，不暂停）', (WidgetTester tester) async {
    final _Harness h = await _pump(
      tester,
      VideoSubtitleLookupTrigger.longPress,
      platform: TargetPlatform.windows,
    );
    final Offset at = shapedGraphemeCenter(tester, '幕');
    await _perform(tester, _Gesture.tap, at);
    expect(h.controlsVisible.value, isTrue);
    await _perform(tester, _Gesture.tap, at);
    expect(h.controlsVisible.value, isFalse);
    expect(h.player.toggles, 0);
    expect(h.lookups, isEmpty);
    await _unmount(tester);
  });

  group('按住 / 两击之间字幕变了：仍查按下时那个字', () {
    // 位置 ms：100 = 按下时那句，5500 = 下一句，9000 = 空档。
    const Map<String, List<int>> changes = <String, List<int>>{
      '换句': <int>[5500],
      '消失': <int>[9000],
      '消失后又出现': <int>[9000, 100],
    };
    for (final MapEntry<String, List<int>> change in changes.entries) {
      Future<void> apply(WidgetTester tester, _Harness h) async {
        for (final int position in change.value) {
          h.subtitles.debugUpdateCueForPosition(position);
          await tester.pump(const Duration(milliseconds: 50));
        }
      }

      testWidgets('长按期间${change.key}', (WidgetTester tester) async {
        final _Harness h = await _pump(
          tester,
          VideoSubtitleLookupTrigger.longPress,
        );
        final TestGesture press = await tester.startGesture(
          shapedGraphemeCenter(tester, '幕'),
        );
        await tester.pump(const Duration(milliseconds: 200));
        await apply(tester, h);
        await tester.pump(const Duration(milliseconds: 600));
        await press.up();
        await tester.pump(const Duration(milliseconds: 400));
        expect(h.result, _lookup);
        expect(h.sentences, <String>['字幕文字']);
        expect(h.lookups, <int>[1]);
        await _unmount(tester);
      });

      testWidgets('默认单击按下到抬起之间${change.key}', (WidgetTester tester) async {
        final _Harness h = await _pump(tester, VideoSubtitleLookupTrigger.tap);
        final TestGesture press = await tester.startGesture(
          shapedGraphemeCenter(tester, '幕'),
        );
        await apply(tester, h);
        await press.up();
        expect(h.sentences, <String>['字幕文字']);
        expect(h.lookups, <int>[1]);
        await tester.pump(const Duration(milliseconds: 400));
        await _unmount(tester);
      });
    }

    testWidgets('双击第一下按住期间消失后又出现', (WidgetTester tester) async {
      final _Harness h = await _pump(
        tester,
        VideoSubtitleLookupTrigger.doubleTap,
      );
      final Offset at = shapedGraphemeCenter(tester, '幕');
      final TestGesture first = await tester.startGesture(at);
      h.subtitles.debugUpdateCueForPosition(9000);
      await tester.pump(const Duration(milliseconds: 20));
      h.subtitles.debugUpdateCueForPosition(100);
      await tester.pump(const Duration(milliseconds: 20));
      await first.up();
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tapAt(at);
      await tester.pump(const Duration(milliseconds: 400));
      expect(h.result, _lookup);
      await _unmount(tester);
    });
  });

  testWidgets('默认单击抬手即查，不等双击窗口', (WidgetTester tester) async {
    final _Harness h = await _pump(tester, VideoSubtitleLookupTrigger.tap);
    await tester.tapAt(shapedGraphemeCenter(tester, '幕'));
    // 没有 pump：抬手的同一次派发里就已查词。
    expect(h.lookups, <int>[1]);
    expect(h.lookupPointers, isEmpty);
    expect(h.tapPointers, isEmpty);
    await tester.pump(const Duration(milliseconds: 400));
    await _unmount(tester);
  });

  group('没有字幕在屏：整层识别器不拦播放器', () {
    for (final VideoSubtitleLookupTrigger trigger
        in VideoSubtitleLookupTrigger.values) {
      for (final (_Gesture gesture, Object expected) in <(_Gesture, Object)>[
        (_Gesture.tap, _controls),
        (_Gesture.doubleTap, _playerDouble),
        (_Gesture.longPress, _speed),
      ]) {
        testWidgets('触发=${trigger.name}：${gesture.name}', (
          WidgetTester tester,
        ) async {
          final _Harness h = await _pump(tester, trigger);
          final Offset at = shapedGraphemeCenter(tester, '幕');
          h.subtitles.debugUpdateCueForPosition(9000);
          await tester.pump();
          expect(shapedGraphemePassCount(tester, '幕'), 0);
          await _perform(tester, gesture, at);
          expect(h.result, expected);
          expect(h.tapPointers, isEmpty);
          expect(h.lookupPointers, isEmpty);
          await _unmount(tester);
        });
      }
    }
  });

  for (final VideoSubtitleLookupTrigger trigger
      in VideoSubtitleLookupTrigger.values) {
    testWidgets('按在字上的触摸只在单击不查词时登记给宿主（${trigger.name}）', (
      WidgetTester tester,
    ) async {
      final _Harness h = await _pump(tester, trigger);
      await _perform(tester, _Gesture.tap, shapedGraphemeCenter(tester, '幕'));
      expect(
        h.tapPointers,
        hasLength(trigger == VideoSubtitleLookupTrigger.tap ? 0 : 1),
      );
      h.tapPointers.clear();
      await _perform(tester, _Gesture.tap, offSubtitle);
      expect(h.tapPointers, isEmpty);
      await _unmount(tester);
    });
  }

  group('浮层打开时（barrier）', () {
    Future<({List<Offset> switched, List<Offset> dismissed})> pumpBarrier(
      WidgetTester tester,
      VideoSubtitleLookupTrigger trigger,
    ) async {
      final List<Offset> switched = <Offset>[];
      final List<Offset> dismissed = <Offset>[];
      const Rect word = Rect.fromLTWH(100, 100, 60, 60);
      await tester.pumpWidget(
        MaterialApp(
          home: RawGestureDetector(
            gestures: subtitleTouchLookupGestures(
              touch: SubtitleTouchLookup(trigger: () => trigger),
              lookupAt: (Offset at) =>
                  word.contains(at) ? () => switched.add(at) : null,
            ),
            child: LookupDismissBarrier(
              onTapDismiss: dismissed.add,
              onSwipeDismiss: () {},
              swipeEnabled: false,
              sensitivity: 0.6,
              shortcutSurface: null,
            ),
          ),
        ),
      );
      return (switched: switched, dismissed: dismissed);
    }

    const Offset onWord = Offset(130, 130);
    for (final (VideoSubtitleLookupTrigger trigger, _Gesture gesture)
        in <(VideoSubtitleLookupTrigger, _Gesture)>[
          (VideoSubtitleLookupTrigger.longPress, _Gesture.longPress),
          (VideoSubtitleLookupTrigger.doubleTap, _Gesture.doubleTap),
        ]) {
      testWidgets('触发=${trigger.name}：所选手势换词、不关窗；单击只关窗', (
        WidgetTester tester,
      ) async {
        final ({List<Offset> switched, List<Offset> dismissed}) r =
            await pumpBarrier(tester, trigger);
        await _perform(tester, gesture, onWord);
        expect(r.switched, hasLength(1));
        expect(r.dismissed, isEmpty);

        await _perform(tester, _Gesture.tap, onWord);
        expect(r.switched, hasLength(1));
        expect(r.dismissed, hasLength(1));

        await _perform(tester, _Gesture.tap, const Offset(400, 400));
        expect(r.dismissed, hasLength(2));
      });
    }
  });

  group('视频页接线', () {
    final String page = readVideoFushiSource();

    test('归查词的指针在双击记账之前返回，取消时销账', () {
      final String up = maskCommentsAndStrings(
        methodBody(page, 'void _handleVideoPointerUp('),
      );
      expect(up, contains('_subtitleLookupPointers.remove(event.pointer)'));
      expect(
        up.indexOf('if (lookupPointer) {'),
        inExclusiveRange(0, up.indexOf('final DateTime now')),
      );
      expect(
        maskCommentsAndStrings(
          methodBody(page, 'void _forgetVideoPointerButton('),
        ),
        contains('_subtitleLookupPointers.remove(event.pointer)'),
      );
    });

    test('文本层与图形字幕 OCR 层用同一份归属，两端控制条都接单击转交', () {
      expect(
        'touchLookup: _subtitleTouchLookup,'.allMatches(page),
        hasLength(2),
      );
      expect(
        'surfaceTapSignal: _videoSurfaceTapSignal,'.allMatches(page),
        hasLength(2),
      );
    });

    test('单击转交与控制条自己的指针门控同一判据（沉浸锁 / 侧栏不被绕过）', () {
      expect(page, contains('ignoring: _videoControlsIgnorePointers,'));
      final String forward = methodBody(
        page,
        'void _forwardSubtitleTapToControls(',
      );
      expect(forward, contains('if (_videoControlsIgnorePointers) return;'));
      // 沉浸锁下点已显形的字：单击不查词时 = 点画面，显示 / 遮回当前句；控制条仍不弹。
      expect(
        forward.indexOf('_toggleImmersiveSubtitleReveal();'),
        inExclusiveRange(
          0,
          forward.indexOf('if (_videoControlsIgnorePointers) return;'),
        ),
      );
    });

    test('按在字上的触摸抬起时不先显形一遍，等单击转交（否则一次单击翻两次）', () {
      final String up = maskCommentsAndStrings(
        methodBody(page, 'void _handleVideoPointerUp('),
      ).replaceAll(RegExp(r'\s+'), ' ');
      expect(
        up,
        contains(
          'if (!subtitleTapPointer) { '
          '_maybeToggleImmersiveSubtitleReveal(event.position); }',
        ),
      );
      expect(page, contains('onTapPointer: _subtitleTapPointers.add,'));
      expect(
        methodBody(page, 'void _forgetVideoPointerButton('),
        contains('_subtitleTapPointers.remove(event.pointer)'),
      );
    });

    test('浮层打开时单击换词只在「单击就是查词」时成立', () {
      final String tap = maskCommentsAndStrings(
        methodBody(page, 'void _onDismissBarrierTap('),
      );
      expect(
        tap,
        contains('_subtitleTouchLookup.tapLooksUp(_barrierPointerKind) &&'),
      );
      expect(page, contains('lookupAt: _barrierTouchLookupAt,'));
    });
  });
}
