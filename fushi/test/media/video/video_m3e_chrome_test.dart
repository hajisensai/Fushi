import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/video_chrome_colors.dart';
import 'package:fushi/src/media/video/video_control_bar.dart';
import 'package:fushi/src/media/video/video_control_customization.dart';
import 'package:fushi/src/media/video/video_m3e_chrome.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:media_kit_video/media_kit_video.dart';

Widget _host(Widget child) => MaterialApp(
  home: Scaffold(body: Center(child: child)),
);

void main() {
  group('videoM3eFormatTime', () {
    test('short clips use m:ss, long ones h:mm:ss', () {
      expect(videoM3eFormatTime(const Duration(seconds: 65)), '1:05');
      expect(
        videoM3eFormatTime(
          const Duration(minutes: 5),
          reference: const Duration(hours: 2),
        ),
        '0:05:00',
      );
      expect(videoM3eFormatTime(const Duration(seconds: -3)), '0:00');
    });
  });

  group('videoCueDensity', () {
    test('empty or unknown duration yields no marks', () {
      expect(
        videoCueDensity(const <({int startMs, int endMs})>[], 1000),
        isEmpty,
      );
      expect(
        videoCueDensity(<({int startMs, int endMs})>[
          (startMs: 0, endMs: 10),
        ], 0),
        isEmpty,
      );
    });

    test('coverage per bucket is clamped to 0..1', () {
      final List<double> d = videoCueDensity(
        <({int startMs, int endMs})>[
          (startMs: 0, endMs: 500),
          (startMs: 0, endMs: 1000),
          (startMs: 3000, endMs: 3500),
        ],
        4000,
        buckets: 4,
      );
      expect(d, hasLength(4));
      expect(d[0], 1.0);
      expect(d[1], 0.0);
      expect(d[3], closeTo(0.5, 1e-9));
    });
  });

  group('default layout (M3E rework)', () {
    final VideoControlLayout layout = VideoControlLayout.currentChrome;

    // 2026-10-06 控件显示时遮挡最小化：左下一颗「播放 + 时间」胶囊、右下一颗
    // 「音量 / 字幕 / 倍速 / 全屏」胶囊，学习组移出播放器、常驻右下「⋯」。
    test('bottom-left is play + time', () {
      expect(layout.itemsIn(VideoControlSlot.bottomLeft), <VideoControlItem>[
        VideoControlItem.playPause,
        VideoControlItem.positionIndicator,
      ]);
    });

    // 聊天回放（拍板台 zTedU_pOQF）默认排在字幕之后，只在当前视频有聊天回放时出现。
    test('bottom-right is volume / subtitle / chat / speed / fullscreen', () {
      expect(layout.itemsIn(VideoControlSlot.bottomRight), <VideoControlItem>[
        VideoControlItem.volume,
        VideoControlItem.subtitleTrack,
        VideoControlItem.liveChat,
        VideoControlItem.speed,
        VideoControlItem.fullscreen,
      ]);
    });

    test('bottom-centre is empty; the learning group folds into ⋯', () {
      expect(layout.itemsIn(VideoControlSlot.bottomCenter), isEmpty);
      expect(
        layout.removedItems,
        containsAll(<VideoControlItem>[
          VideoControlItem.seekBackward,
          VideoControlItem.frameBackward,
          VideoControlItem.previousCue,
          VideoControlItem.replayCue,
          VideoControlItem.nextCue,
          VideoControlItem.frameForward,
          VideoControlItem.seekForward,
        ]),
      );
    });

    test('replay folds together with the other cue keys', () {
      expect(
        videoControlItemBarHideGroup(VideoControlItem.replayCue),
        videoControlItemBarHideGroup(VideoControlItem.nextCue),
      );
      expect(
        videoControlItemBarPriority(VideoControlItem.replayCue),
        videoControlItemBarPriority(VideoControlItem.previousCue),
      );
    });

    test('saved layouts without replayCue get it in the learning group', () {
      final VideoControlLayout old = VideoControlLayout.decode(
        '{"version":3,"slots":{"bottomCenter":["previousCue","playPause","nextCue"]},"removed":[]}',
      );
      expect(
        old.slotOf(VideoControlItem.replayCue),
        VideoControlSlot.bottomCenter,
      );
      // 用户自己的按钮位置不被新默认改写。
      expect(
        old.slotOf(VideoControlItem.playPause),
        VideoControlSlot.bottomCenter,
      );
    });
  });

  group('widgets', () {
    testWidgets('time text toggles via tap and Enter', (
      WidgetTester tester,
    ) async {
      int toggles = 0;
      await tester.pumpWidget(
        _host(
          VideoM3eTimeText(
            position: const Duration(minutes: 1),
            duration: const Duration(minutes: 3),
            showRemaining: true,
            style: const TextStyle(fontSize: 13),
            onToggle: () => toggles++,
          ),
        ),
      );
      expect(find.textContaining('-2:00'), findsOneWidget);
      await tester.tap(find.byType(InkWell));
      expect(toggles, 1);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(toggles, 2);
    });

    testWidgets('icon button is focusable and Enter activates it', (
      WidgetTester tester,
    ) async {
      int presses = 0;
      await tester.pumpWidget(
        _host(
          VideoM3eIconButton(
            icon: const Icon(Icons.subtitles),
            onPressed: () => presses++,
            extent: 44,
            tonal: true,
          ),
        ),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(presses, 1);
    });

    for (final Brightness brightness in Brightness.values) {
      testWidgets('side rail icon button uses 46% neutral dark circle in '
          '${brightness.name} mode', (WidgetTester tester) async {
        int presses = 0;
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(
              colorScheme: ColorScheme.fromSeed(
                seedColor: const Color(0xFF5A8C6B),
                brightness: brightness,
              ),
            ),
            home: Scaffold(
              body: Center(
                child: Builder(
                  builder: (BuildContext _) => VideoM3eSideRailButton(
                    icon: Icons.subtitles,
                    tooltip: 'subtitles',
                    onPressed: () => presses++,
                    iconSize: 32,
                    uiScale: 1,
                  ),
                ),
              ),
            ),
          ),
        );
        final IconButton btn = tester.widget<IconButton>(
          find.byType(IconButton),
        );
        expect(
          btn.style?.backgroundColor?.resolve(<WidgetState>{}),
          Colors.black.withValues(alpha: kVideoM3eSideRailBackdropAlpha),
        );
        expect(
          btn.style?.foregroundColor?.resolve(<WidgetState>{}),
          videoChromeNeutralForeground,
        );
        expect(btn.style?.side?.resolve(<WidgetState>{}), isNull);
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(presses, 1);
      });
    }

    // 拍板卡 pr6060 选 a：加圆底但按钮不缩小；上锁后同一列（解锁钮 + 旁边的按钮）等大。
    for (final double uiScale in <double>[0.75, 1, 1.5]) {
      testWidgets('side rail buttons keep the icon size, stay >=48 and match '
          'the unlock button at scale $uiScale', (WidgetTester tester) async {
        final double iconSize = 32 * uiScale;
        await tester.pumpWidget(
          _host(
            Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                VideoM3eSideRailButton(
                  icon: Icons.subtitles,
                  tooltip: 'subtitles',
                  onPressed: () {},
                  iconSize: iconSize,
                  uiScale: uiScale,
                ),
                VideoM3eSideRailButton(
                  icon: Icons.lock_outline,
                  tooltip: 'unlock',
                  onPressed: () {},
                  iconSize: iconSize,
                  uiScale: uiScale,
                  colors: (fill: Colors.white, glyph: Colors.green),
                ),
              ],
            ),
          ),
        );
        final Finder buttons = find.byType(VideoM3eSideRailButton);
        final Size plain = tester.getSize(buttons.at(0));
        expect(plain, tester.getSize(buttons.at(1)));
        expect(plain.width, greaterThanOrEqualTo(48));
        expect(plain.height, plain.width);
        for (final IconButton button in tester.widgetList<IconButton>(
          find.byType(IconButton),
        )) {
          expect(button.iconSize, iconSize);
        }
      });
    }

    testWidgets(
      'side rail icon button uses solid black with white border on eink',
      (WidgetTester tester) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(
              colorScheme: ColorScheme.fromSeed(
                seedColor: const Color(0xFF5A8C6B),
                brightness: Brightness.light,
              ),
              extensions: const <ThemeExtension<dynamic>>[FushiEinkTheme(true)],
            ),
            home: Scaffold(
              body: Center(
                child: Builder(
                  builder: (BuildContext _) => VideoM3eSideRailButton(
                    icon: Icons.subtitles,
                    tooltip: 'subtitles',
                    onPressed: () {},
                    iconSize: 32,
                    uiScale: 1,
                  ),
                ),
              ),
            ),
          ),
        );
        final IconButton einkBtn = tester.widget<IconButton>(
          find.byType(IconButton),
        );
        expect(
          einkBtn.style?.backgroundColor?.resolve(<WidgetState>{}),
          Colors.black,
        );
        expect(
          einkBtn.style?.foregroundColor?.resolve(<WidgetState>{}),
          videoChromeNeutralForeground,
        );
        expect(
          einkBtn.style?.side?.resolve(<WidgetState>{}),
          const BorderSide(color: Colors.white, width: 1.5),
        );
      },
    );

    // 胶囊与胶囊里的按钮跟随 app 的日间 / 深色模式：日间浅底深字、深色深底白字
    // （2026-10-14 用户：播放器不吃日间 / 深色模式）。
    for (final Brightness appBrightness in Brightness.values) {
      testWidgets('floating pill and icon button follow app '
          '${appBrightness.name} mode', (WidgetTester tester) async {
        final ColorScheme scheme = ColorScheme.fromSeed(
          seedColor: const Color(0xFF6750A4),
          brightness: appBrightness,
        );
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(colorScheme: scheme),
            home: Scaffold(
              body: Center(
                child: VideoM3eFloatingSurface(
                  enabled: true,
                  child: VideoM3eIconButton(
                    icon: const Icon(Icons.subtitles),
                    onPressed: () {},
                    extent: 44,
                  ),
                ),
              ),
            ),
          ),
        );
        final ShapeDecoration pill =
            tester
                    .widget<DecoratedBox>(
                      find
                          .descendant(
                            of: find.byType(VideoM3eFloatingSurface),
                            matching: find.byType(DecoratedBox),
                          )
                          .first,
                    )
                    .decoration
                as ShapeDecoration;
        expect(pill.color, videoM3eFloatingColor(scheme));
        final Color opaquePill = pill.color!.withValues(alpha: 1);
        final Color glyph = tester
            .widget<IconTheme>(
              find
                  .ancestor(
                    of: find.byIcon(Icons.subtitles),
                    matching: find.byType(IconTheme),
                  )
                  .first,
            )
            .data
            .color!;
        expect(glyph, videoM3eForeground(scheme));
        if (appBrightness == Brightness.light) {
          expect(opaquePill.computeLuminance(), greaterThan(0.6));
          expect(glyph.computeLuminance(), lessThan(0.05));
        } else {
          expect(opaquePill.computeLuminance(), lessThan(0.1));
          expect(glyph, Colors.white);
        }
      });
    }

    testWidgets('play button morphs and Enter toggles', (
      WidgetTester tester,
    ) async {
      int presses = 0;
      Widget build(bool playing) => _host(
        VideoM3ePlayPauseButton(
          playing: playing,
          extent: 96,
          style: VideoM3ePlayButtonStyle.translucent,
          onPressed: () => presses++,
        ),
      );
      await tester.pumpWidget(build(false));
      await tester.pumpWidget(build(true));
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(presses, 1);
    });

    testWidgets('center paused hint is a small, plate-less, dimmed icon', (
      WidgetTester tester,
    ) async {
      int presses = 0;
      await tester.pumpWidget(
        _host(VideoCenterPausedHint(extent: 44, onPressed: () => presses++)),
      );
      final Icon icon = tester.widget<Icon>(find.byType(Icon));
      expect(icon.icon, Icons.play_arrow_rounded);
      expect(icon.size, 44);
      expect(icon.color!.a, lessThan(1));
      // 不再有半透明大圆块：提示子树里没有任何带底色的 DecoratedBox / Material。
      expect(
        find.descendant(
          of: find.byType(VideoCenterPausedHint),
          matching: find.byType(DecoratedBox),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: find.byType(VideoCenterPausedHint),
          matching: find.byType(Material),
        ),
        findsNothing,
      );
      // 命中区不小于 48dp，且不超出图标太多（不吃掉画面中央的单击切控制栏）。
      final Size hit = tester.getSize(find.byType(VideoCenterPausedHint));
      expect(hit, const Size.square(48));
      await tester.tap(find.byType(VideoCenterPausedHint));
      expect(presses, 1);
    });

    testWidgets('seek track paints for every state without throwing', (
      WidgetTester tester,
    ) async {
      for (final bool playing in <bool>[true, false]) {
        for (final bool dragging in <bool>[true, false]) {
          await tester.pumpWidget(
            _host(
              SizedBox(
                width: 600,
                height: 36,
                child: VideoM3eSeekTrack(
                  visual: VideoSeekBarVisual(
                    position: 0.4,
                    buffer: 0.6,
                    hover: dragging ? 0.4 : null,
                    hovering: false,
                    dragging: dragging,
                    playing: playing,
                    duration: const Duration(minutes: 20),
                    alignment: Alignment.center,
                  ),
                  color: Colors.purple,
                  scale: 1,
                  hoverBubble: true,
                  cueDensity: const <double>[0, 0.5, 1, 0.2],
                ),
              ),
            ),
          );
          await tester.pump(const Duration(milliseconds: 300));
          expect(tester.takeException(), isNull);
          expect(find.text('8:00'), dragging ? findsOneWidget : findsNothing);
        }
      }
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });
}
