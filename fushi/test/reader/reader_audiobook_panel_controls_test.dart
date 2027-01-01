import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/audiobook/audiobook_bridge.dart'
    show TtuTocEntry;
import 'package:fushi/src/media/audiobook/audiobook_controller.dart';
import 'package:fushi/src/media/audiobook/audiobook_play_bar.dart';
import 'package:fushi/src/reader/reader_audiobook_panel.dart';
import 'package:fushi/src/reader/reader_panel_chrome_kit.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/fushi_jump_history_controls.dart';
import 'package:fushi/src/utils/misc/jump_history.dart' show JumpSource;
import 'package:fushi_audio/fushi_audio.dart';
import 'package:material_ui/material_ui.dart';

/// 有声书面板（2026-12 侧板统一设计）挂着控制器时的行为：色块高度、按时间跳转、四键
/// 原地展开、章节 / 字幕分段、没有音频的章变灰、底部来源行；以及底部迷你播放条的尺寸。
class _Controller extends AudiobookPlayerController {
  _Controller({int cues = 200}) {
    setAllBookCues(<AudioCue>[
      for (int i = 0; i < cues; i++)
        AudioCue()
          ..bookKey = 'book'
          ..chapterHref = 'part-${i ~/ 100}'
          ..sentenceIndex = i
          ..textFragmentId = SubtitleRematchCodec.encodeHit(
            sectionIndex: i ~/ 100,
            normCharStart: (i % 100) * 10,
            normCharEnd: (i % 100) * 10 + 10,
          )
          ..text = 'Cue $i'
          ..audioFileIndex = 0
          ..startMs = i * 1000
          ..endMs = (i + 1) * 1000,
    ]);
  }

  int cue = 150;
  AudioCue? target;
  bool revealed = false;
  int? sought;

  @override
  double selectedSpeed = 1;

  @override
  Future<void> setSpeed(double speed) async => selectedSpeed = speed;

  @override
  BestKnownPositionMs get globalPosition => BestKnownPositionMs(cue * 1000);

  @override
  AudioCue? get currentCue =>
      allBookCuesSnapshot.isEmpty ? null : allBookCuesSnapshot[cue];

  @override
  int get lyricsCueAllBookIdx => cue;

  @override
  Future<void> seekGlobalMs(
    int globalMs, {
    JumpSource jumpSource = JumpSource.progressBar,
    bool automatic = false,
  }) async => sought = globalMs;

  @override
  Future<void> skipToCue(
    AudioCue cue, {
    bool callerPositionsReader = false,
    bool revealReader = false,
    JumpSource jumpSource = JumpSource.cue,
    bool automatic = false,
  }) async {
    target = cue;
    revealed = revealReader;
  }

  void playTo(int next) {
    cue = next;
    notifyListeners();
  }
}

ThemeData _theme({bool apple = false, bool eink = false}) =>
    buildFushiThemeData(
      scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
      textTheme: Typography.material2021().black,
      glass: apple ? FushiGlassMaterial.minimal : FushiGlassMaterial.off,
      glassDesign: apple,
      eink: eink,
    );

final Map<String, ThemeData> _themes = <String, ThemeData>{
  'Fushi': _theme(),
  'Apple': _theme(apple: true),
  'eink': _theme(eink: true),
};

Finder _part(String id) => find.byKey(ValueKey<String>('fushi_audiobook_$id'));

Future<void> _open(
  WidgetTester tester,
  AudiobookPlayerController controller, {
  ThemeData? theme,
  Size size = const Size(400, 900),
  double textScale = 1,
  bool openCues = false,
  VoidCallback? onPickAlignment,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final GlobalKey<NavigatorState> navigator = GlobalKey<NavigatorState>();
  await tester.pumpWidget(
    MaterialApp(
      theme: theme ?? _theme(),
      navigatorKey: navigator,
      builder: (BuildContext context, Widget? child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: TextScaler.linear(textScale),
          disableAnimations: true,
        ),
        child: child!,
      ),
      home: const SizedBox.shrink(),
    ),
  );
  navigator.currentState!.push(
    MaterialPageRoute<void>(
      builder: (_) => Scaffold(
        body: ReaderAudiobookPanel(
          controller: controller,
          openCues: openCues,
          toc: const <TtuTocEntry>[
            TtuTocEntry(index: 0, label: 'Chapter 0'),
            TtuTocEntry(index: 1, label: 'Chapter 1'),
            TtuTocEntry(index: 2, label: 'Silent chapter'),
          ],
          currentSection: 1,
          onJumpSection: (_, _) async {},
          onPickAlignment: onPickAlignment ?? () {},
          onTranscribe: () {},
          onAudioImport: () {},
          onOpenAudiobookStudio: () {},
          title: 'Book',
          chapterLabel: 'Chapter 1',
          coverPath: null,
          jumpMarks: () => (back: <double>[.25], forward: <double>[]),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, String id) async {
  await tester.tap(_part(id));
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(() => LocaleSettings.setLocale(AppLocale.en));

  _themes.forEach((String name, ThemeData theme) {
    testWidgets('$name：色块 150 高，三种工具与来源展开都不溢出', (WidgetTester tester) async {
      final _Controller ctrl = _Controller();
      addTearDown(ctrl.dispose);
      await _open(tester, ctrl, theme: theme);
      expect(tester.getSize(_part('now_playing')).height, closeTo(150, 1));
      TextStyle styleOf(String id) => tester
          .renderObject<RenderParagraph>(
            find.descendant(of: _part(id), matching: find.byType(RichText)),
          )
          .text
          .style!;
      expect(styleOf('time').fontSize, styleOf('remaining').fontSize);
      expect(styleOf('time').color, styleOf('remaining').color);
      expect(
        tester.getSize(_part('panel_play')).height,
        closeTo(58, 1),
        reason: '播放键屏上 58',
      );
      for (final String tool in <String>[
        'tool_speed',
        'sleep_timer',
        'tool_volume',
        'source_toggle',
      ]) {
        await _tap(tester, tool);
        expect(tester.takeException(), isNull, reason: tool);
      }
      await tester.pumpWidget(const SizedBox.shrink());
    });

    for (final Size size in const <Size>[Size(320, 700), Size(700, 320)]) {
      testWidgets('$name：$size、2 倍字号不溢出', (WidgetTester tester) async {
        final _Controller ctrl = _Controller();
        addTearDown(ctrl.dispose);
        await _open(tester, ctrl, theme: theme, size: size, textScale: 2);
        expect(tester.takeException(), isNull);
        await _tap(tester, 'source_toggle');
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }

    testWidgets('$name：迷你播放条 500×60，进度线贴底缘', (WidgetTester tester) async {
      tester.view.physicalSize = const Size(900, 400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final _Controller ctrl = _Controller();
      addTearDown(ctrl.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: Scaffold(
            body: Center(
              child: AudiobookMiniPlayer(
                controller: ctrl,
                chapterLabel: 'Chapter 1',
                jumpMarks: (
                  back: const <double>[.25],
                  forward: const <double>[],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final Rect bar = tester.getRect(
        find.byKey(const ValueKey<String>('audiobook_mini_player')),
      );
      expect(bar.width, closeTo(500, 0.5));
      expect(bar.height, closeTo(60, 0.5));
      final Rect line = tester.getRect(
        find.descendant(
          of: find.byKey(
            const ValueKey<String>('audiobook_mini_player_progress'),
          ),
          matching: find.byType(ColoredBox),
        ),
      );
      expect(line.bottom, closeTo(bar.bottom, 0.5));
      expect(line.width, closeTo(bar.width * 150 / 200, 1));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });

  testWidgets('自绘滑条上也叠着跳转落点', (WidgetTester tester) async {
    final _Controller ctrl = _Controller();
    addTearDown(ctrl.dispose);
    await _open(tester, ctrl);
    final FushiJumpProgressMarks marks = tester.widget(
      find.descendant(
        of: _part('now_playing'),
        matching: find.byType(FushiJumpProgressMarks),
      ),
    );
    expect(marks.back, <double>[.25]);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('色块里的时间点开按时间跳转', (WidgetTester tester) async {
    final _Controller ctrl = _Controller();
    addTearDown(ctrl.dispose);
    await _open(tester, ctrl);
    await tester.tap(find.byKey(const ValueKey<String>('audiobook_jump_time')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(EditableText), '1:05');
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(ctrl.sought, 65000);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('倍速原地展开，选预设后「还剩」立刻折算；再点收起，一次只开一个', (WidgetTester tester) async {
    final _Controller ctrl = _Controller();
    addTearDown(ctrl.dispose);
    await _open(tester, ctrl);
    String left() => tester.widget<Text>(_part('remaining')).data!;
    expect(left(), '00:50 left');
    expect(_part('panel_speed'), findsNothing);
    await _tap(tester, 'tool_speed');
    expect(_part('panel_speed'), findsOneWidget);
    await _tap(tester, 'speed_2.0');
    expect(ctrl.selectedSpeed, 2);
    expect(left(), '00:25 left');
    await _tap(tester, 'tool_volume');
    expect(_part('panel_speed'), findsNothing);
    expect(_part('panel_volume'), findsOneWidget);
    await _tap(tester, 'tool_volume');
    expect(_part('panel_volume'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('没有音频的章变灰、不写时间也不画「—」，当前章写本章还剩', (WidgetTester tester) async {
    final _Controller ctrl = _Controller();
    addTearDown(ctrl.dispose);
    await _open(tester, ctrl);
    double opacityOf(String title) => tester
        .widgetList<Opacity>(
          find.ancestor(
            of: find.widgetWithText(ReaderPanelListItem, title),
            matching: find.byType(Opacity),
          ),
        )
        .fold<double>(1, (double v, Opacity o) => v * o.opacity);
    expect(opacityOf('Chapter 0'), 1);
    expect(opacityOf('Silent chapter'), lessThan(1));
    expect(find.text('—'), findsNothing);
    expect(
      tester
          .widget<ReaderPanelListItem>(
            find.widgetWithText(ReaderPanelListItem, 'Silent chapter'),
          )
          .trailing,
      isNull,
    );
    expect(tester.widget<Text>(_part('chapter_left')).data, '00:50 left');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('字幕页停在当前句、跟着播放走；点一句先关面板再跳并翻书', (WidgetTester tester) async {
    final _Controller ctrl = _Controller();
    addTearDown(ctrl.dispose);
    await _open(tester, ctrl);
    Finder row(int i) =>
        find.byKey(ValueKey<String>('audiobook_jump_cue_$i')).hitTestable();
    await _tap(tester, 'tab_cues');
    expect(row(150), findsOneWidget);
    expect(tester.widget<ReaderPanelListItem>(row(150)).current, isTrue);
    expect(
      tester.getRect(row(150)).top,
      greaterThanOrEqualTo(tester.getRect(_part('reveal_current')).bottom),
      reason: '不压在吸顶的头部底下',
    );

    ctrl.playTo(190);
    await tester.pumpAndSettle();
    expect(tester.widget<ReaderPanelListItem>(row(190)).current, isTrue);

    // 用户翻走之后播放推进不抢位置；定位键再带回来。
    await tester.drag(_part('list'), const Offset(0, 4000));
    await tester.pumpAndSettle();
    ctrl.playTo(191);
    await tester.pumpAndSettle();
    expect(row(191), findsNothing);
    await _tap(tester, 'reveal_current');
    expect(row(191), findsOneWidget);

    await tester.tap(row(191));
    await tester.pumpAndSettle();
    expect(find.byType(ReaderAudiobookPanel), findsNothing);
    expect(ctrl.target, same(ctrl.allBookCuesSnapshot[191]));
    expect(ctrl.revealed, isTrue);
  });

  testWidgets('字幕入口直达字幕页；没有字幕时给选择对齐文件', (WidgetTester tester) async {
    final _Controller ctrl = _Controller();
    addTearDown(ctrl.dispose);
    await _open(tester, ctrl, openCues: true);
    expect(
      find.byKey(const ValueKey<String>('audiobook_jump_cue_150')),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox.shrink());

    final _Controller bare = _Controller(cues: 0);
    addTearDown(bare.dispose);
    int picked = 0;
    await _open(tester, bare, openCues: true, onPickAlignment: () => picked++);
    await tester.tap(
      find.descendant(
        of: find.byType(ReaderPanelEmpty),
        matching: find.text(t.audiobook_pick_alignment),
      ),
    );
    await tester.pumpAndSettle();
    expect(picked, 1);
    expect(find.byType(ReaderAudiobookPanel), findsNothing);
  });
}
