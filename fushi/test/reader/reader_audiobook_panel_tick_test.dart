// BUG-6400：用真实面板和目录时间轴，只替换音频后端的位置与 seek。
// 重建次数由 Flutter 的 Element 回调给出，耗时不进断言。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/audiobook/audiobook_bridge.dart'
    show TtuTocEntry;
import 'package:fushi/src/media/audiobook/audiobook_controller.dart';
import 'package:fushi/src/reader/reader_audiobook_panel.dart';
import 'package:fushi/src/reader/reader_panel_chrome_kit.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_chips.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:fushi/src/utils/misc/jump_history.dart' show JumpSource;
import 'package:fushi_audio/fushi_audio.dart';
import 'package:material_ui/material_ui.dart';

class _Controller extends AudiobookPlayerController {
  _Controller() {
    setAllBookCues(<AudioCue>[
      for (int i = 0; i < 2; i++)
        AudioCue()
          ..bookKey = 'book'
          ..chapterHref = 'part-$i'
          ..sentenceIndex = i
          ..textFragmentId = SubtitleRematchCodec.encodeHit(
            sectionIndex: i,
            normCharStart: 0,
            normCharEnd: 10,
          )
          ..text = 'Cue $i'
          ..audioFileIndex = i
          ..startMs = 0
          ..endMs = 60000,
    ]);
  }

  int ms = 10000;
  int chapterReads = 0;
  int? sought;
  int cue = 0;

  @override
  double selectedSpeed = 1;

  @override
  double? relistenSpeed;

  @override
  BestKnownPositionMs get globalPosition => BestKnownPositionMs(ms);

  @override
  AudioCue get currentCue => allBookCuesSnapshot[cue];

  @override
  final Audiobook audiobook = Audiobook()
    ..bookKey = 'book'
    ..alignmentPath = 'first.srt';

  @override
  final List<File> audioFiles = <File>[File('one.mp3'), File('two.mp3')];

  @override
  int globalMsOfCue(AudioCue cue) {
    chapterReads++;
    return super.globalMsOfCue(cue);
  }

  @override
  Future<void> seekGlobalMs(
    int globalMs, {
    JumpSource jumpSource = JumpSource.progressBar,
    bool automatic = false,
  }) async {
    ms = globalMs;
    sought = globalMs;
  }
}

const Duration _second = Duration(seconds: 1);
const String _cover = 'assets/browser_extension/icon-128.png';

Finder _part(String id) => find.byKey(ValueKey<String>('fushi_audiobook_$id'));
Finder _textIn(String id, String text) =>
    find.descendant(of: _part(id), matching: find.text(text));
FushiSlider _slider(WidgetTester tester) =>
    tester.widget<FushiSlider>(_part('panel_slider'));
String _time(WidgetTester tester) =>
    tester.widget<ReaderStatNumber>(_part('time')).value;

Widget _host(
  _Controller? ctrl, {
  bool enabled = true,
  Duration tick = _second,
  String? cover = _cover,
  List<double> marks = const <double>[],
}) => MaterialApp(
  builder: (BuildContext context, Widget? child) => MediaQuery(
    data: MediaQuery.of(context).copyWith(disableAnimations: true),
    child: child!,
  ),
  home: Scaffold(
    body: TickerMode(
      enabled: enabled,
      child: ReaderAudiobookPanel(
        controller: ctrl,
        tick: tick,
        toc: const <TtuTocEntry>[
          TtuTocEntry(index: 0, label: 'Chapter 0'),
          TtuTocEntry(index: 1, label: 'Chapter 1'),
        ],
        currentSection: 0,
        onJumpSection: (_, __) async {},
        title: 'Sample',
        chapterLabel: 'Chapter 0',
        coverPath: cover,
        jumpMarks: () => (back: List<double>.of(marks), forward: <double>[]),
      ),
    ),
  ),
);

Future<_Controller> _mount(
  WidgetTester tester, {
  List<double> marks = const <double>[],
}) async {
  tester.view.physicalSize = const Size(600, 1200);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final _Controller ctrl = _Controller();
  addTearDown(ctrl.dispose);
  await tester.pumpWidget(_host(ctrl, marks: marks));
  await tester.pump(const Duration(milliseconds: 400));
  return ctrl;
}

void main() {
  setUpAll(() => LocaleSettings.setLocale(AppLocale.en));

  testWidgets('走时只动进度、时间和概览数字，不重建封面、来源、章节和其他控件', (WidgetTester tester) async {
    final _Controller ctrl = await _mount(tester);
    const List<String> fixed = <String>[
      'now_playing',
      'cover',
      'hero_chapter',
      'panel_play',
      'panel_speed',
      'overview_card',
      'overview_listened',
      'overview_left',
      'overview_chapter_left',
      'source_card',
      'chapters',
    ];
    for (final String id in fixed) {
      expect(_part(id), findsOneWidget, reason: id);
    }
    expect(find.byType(ReaderPanelListItem), findsWidgets);
    int panels = 0;
    int rows = 0;
    final Map<Key, int> counts = <Key, int>{};
    final previous = debugOnRebuildDirtyWidget;
    ctrl.chapterReads = 0;
    debugOnRebuildDirtyWidget = (Element e, bool built) {
      if (e.widget is ReaderAudiobookPanel) panels++;
      if (e.widget is ReaderPanelListItem) rows++;
      if (e.widget.key case final Key key) {
        counts.update(key, (int n) => n + 1, ifAbsent: () => 1);
      }
    };
    try {
      for (int i = 0; i < 2; i++) {
        ctrl.ms += 1000;
        await tester.pump(_second);
      }
      await tester.pump();
    } finally {
      debugOnRebuildDirtyWidget = previous;
    }
    expect(panels, 0);
    expect(rows, 0);
    expect(ctrl.chapterReads, 0);
    for (final String id in fixed) {
      expect(
        counts[ValueKey<String>('fushi_audiobook_$id')] ?? 0,
        0,
        reason: id,
      );
    }
    expect(counts[const ValueKey<String>('fushi_audiobook_time')], 2);
    expect(counts[const ValueKey<String>('fushi_audiobook_panel_slider')], 2);
    expect(_time(tester), '00:12');
    expect(_slider(tester).value, closeTo(0.1, 0.0001));
    expect(_textIn('remaining', '-01:48'), findsOneWidget);
    expect(_textIn('overview_listened', '10.0%'), findsOneWidget);
    expect(_textIn('overview_left', '01:48'), findsOneWidget);
    expect(_textIn('overview_chapter_left', '00:48'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('暂停时位置不动不请帧；跳转刻度、当前句、来源与倍速变化仍更新', (WidgetTester tester) async {
    final List<double> marks = <double>[.25];
    final _Controller ctrl = await _mount(tester, marks: marks);
    await tester.pumpAndSettle();
    await tester.binding.delayed(_second);
    expect(tester.binding.hasScheduledFrame, isFalse);
    marks[0] = .75;
    ctrl.cue = 1;
    await tester.pump(_second);
    expect(find.text('Cue 1'), findsOneWidget);
    final SliderThemeData theme = SliderTheme.of(
      tester.element(_part('panel_slider')),
    );
    expect(
      (theme.trackShape! as ReaderAudiobookChapterTrackShape).jumpBack,
      <double>[.75],
    );
    ctrl.audiobook.alignmentPath = 'next.srt';
    await tester.pump(_second);
    expect(find.text('next.srt'), findsOneWidget);
    ctrl.audioFiles[0] = File('new.mp3');
    await tester.pump(_second);
    expect(find.text('new.mp3'), findsOneWidget);
    ctrl.selectedSpeed = 2;
    await tester.pump(_second);
    await tester.pump();
    expect(_textIn('overview_left', '00:55'), findsOneWidget);
    expect(_textIn('overview_chapter_left', '00:25'), findsOneWidget);
    ctrl.relistenSpeed = 1;
    await tester.pump(_second);
    await tester.pump();
    expect(find.text('1.00x → 2.00x'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('睡眠定时按钮不靠面板重建：选定即选中，逐分钟递减，到点恢复', (WidgetTester tester) async {
    AudiobookSleepTimer.now = () => tester.binding.clock.now();
    addTearDown(() => AudiobookSleepTimer.now = DateTime.now);
    await _mount(tester);
    final Finder chip = find.byKey(
      const ValueKey<String>('fushi_audiobook_sleep_timer'),
    );
    bool selected() => tester.widget<FushiChoiceChip>(chip).selected;
    void shows(String text) => expect(
      find.descendant(of: chip, matching: find.text(text)),
      findsOneWidget,
    );
    expect(selected(), isFalse);
    tester.widget<FushiChoiceChip>(chip).onSelected!(true);
    await tester.pumpAndSettle();
    await tester.tap(find.text(t.stat_format_minutes(n: 15)));
    await tester.pumpAndSettle();
    expect(selected(), isTrue);
    shows(t.reader_audiobook_sleep_remaining(n: 15));

    int panels = 0;
    final previous = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (Element e, bool built) {
      if (e.widget is ReaderAudiobookPanel) panels++;
    };
    try {
      await tester.pump(const Duration(minutes: 1));
    } finally {
      debugOnRebuildDirtyWidget = previous;
    }
    shows(t.reader_audiobook_sleep_remaining(n: 14));
    expect(panels, 0);

    await tester.pump(const Duration(minutes: 14));
    await tester.pump();
    expect(selected(), isFalse);
    shows(t.reader_audiobook_sleep_timer);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('全书总长不变的分段校时、跨章和回退更新章节刻度和本章剩余', (WidgetTester tester) async {
    final _Controller ctrl = await _mount(tester);
    expect(_slider(tester).ticks, <double>[.5]);
    ctrl.allBookCuesSnapshot[0].endMs = 30000;
    ctrl.allBookCuesSnapshot[1].endMs = 90000;
    ctrl.refreshCueTimings();
    expect(ctrl.totalDuration, const Duration(seconds: 120));
    await tester.pump(_second);
    await tester.pump();
    expect(_slider(tester).ticks, <double>[.25]);
    expect(_textIn('overview_chapter_left', '00:20'), findsOneWidget);
    ctrl.ms = 30000;
    await tester.pump(_second);
    expect(_part('overview_chapter_left'), findsNothing);
    ctrl.ms = 5000;
    await tester.pump(_second);
    await tester.pump();
    expect(_textIn('overview_chapter_left', '00:25'), findsOneWidget);
    // 整书 cue 在控制器上可直接换代，不一定另发通知。
    ctrl.setAllBookCues(<AudioCue>[
      ctrl.allBookCuesSnapshot.first,
      ctrl.allBookCuesSnapshot.last..endMs = 30000,
    ]);
    await tester.pump(_second);
    expect(_slider(tester).ticks, <double>[.5]);
    expect(_slider(tester).value, closeTo(ctrl.ms / 60000, 0.0001));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('拖动预览不改实际概览，松手才 seek，换控制器、刷新周期和显隐都生效', (
    WidgetTester tester,
  ) async {
    final _Controller ctrl = await _mount(tester);
    _slider(tester).onChangeStart!(.1);
    _slider(tester).onChanged!(.5);
    await tester.pump();
    expect(_time(tester), '01:00');
    expect(ctrl.sought, isNull);
    ctrl.ms = 12000;
    await tester.pump(_second);
    await tester.pump();
    expect(_time(tester), '01:00');
    expect(_textIn('overview_left', '01:48'), findsOneWidget);
    _slider(tester).onChangeEnd!(.75);
    await tester.pump();
    expect(ctrl.sought, 90000);
    expect(_time(tester), '01:30');
    final _Controller next = _Controller()..ms = 16000;
    addTearDown(next.dispose);
    await tester.pumpWidget(_host(next, enabled: false, cover: null));
    expect(_part('cover'), findsNothing);
    next.ms = 20000;
    await tester.pump(_second);
    expect(_time(tester), '00:16');
    const Duration fast = Duration(milliseconds: 250);
    await tester.pumpWidget(_host(next, tick: fast));
    expect(_time(tester), '00:20');
    next.ms = 23000;
    await tester.pump(fast);
    expect(_time(tester), '00:23');
    await tester.pumpWidget(_host(null));
    await tester.pumpAndSettle();
    await tester.binding.delayed(_second);
    expect(tester.binding.hasScheduledFrame, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
