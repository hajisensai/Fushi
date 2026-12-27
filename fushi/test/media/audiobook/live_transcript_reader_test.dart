import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/audiobook/live_transcript.dart';
import 'package:fushi/src/media/audiobook/live_transcript_reader.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart'
    show FushiAppleRow;
import 'package:fushi_asr_core/asr_core.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/fake_just_audio.dart';
import '../../helpers/pump_real_until.dart';

AsrCue _cue(int ms, String text) =>
    AsrCue(audioFileIndex: 0, startMs: ms, endMs: ms + 900, text: text);

/// 每 10 秒一句的稿子，第 i 句是 `line i`。
List<AsrCue> _script(int count) => <AsrCue>[
  for (int i = 0; i < count; i++) _cue(i * 10000, 'line $i'),
];

ThemeData _fushiTheme() => buildFushiThemeData(
  scheme: ColorScheme.fromSeed(seedColor: const Color(0xFF1A3DFF)),
  textTheme: Typography.material2021().black,
);

/// 打开真实的跟读窗口，识别批次由测试喂。
class _Feed {
  _Feed(this.tester);

  final WidgetTester tester;
  final List<AsrCue> _all = <AsrCue>[];
  late final LiveTranscript source = LiveTranscript(<String>[
    'a.wav',
  ], (int offset) async => (offset: _all.length, cues: _all.sublist(offset)));

  Future<void> open(List<AsrCue> cues, {ThemeData? theme}) async {
    installFakeJustAudio(duration: const Duration(hours: 1));
    await tester.pumpWidget(
      MaterialApp(theme: theme ?? _fushiTheme(), home: const SizedBox()),
    );
    unawaited(
      showLiveTranscript(tester.element(find.byType(SizedBox).first), source),
    );
    // 播放器载入要走真实事件循环才算完成，点句在那之后才可用。
    await pumpRealUntil(
      tester,
      () => tester
          .widgetList<TranscriptLines>(find.byType(TranscriptLines))
          .any((TranscriptLines lines) => lines.onSeek != null),
      what: '播放器载入完成、可以点句',
    );
    await add(cues);
  }

  Future<void> add(List<AsrCue> cues) async {
    _all.addAll(cues);
    source.update(_all.length);
    await tester.pumpAndSettle();
  }

  Future<void> playTo(int ms) async {
    playFakeAudioTo(ms);
    await tester.pumpAndSettle();
  }

  Future<void> close() async {
    await tester.pumpWidget(const SizedBox());
    // 播放器释放后，它的位置定时器在下一拍（200ms）才撤。
    await tester.pump(const Duration(milliseconds: 300));
  }

  Rect get viewport => tester.getRect(find.byType(CustomScrollView));

  /// 视口里最上面一句 `line k` 的 k 与文字的位置。
  (int, double) firstVisible() {
    final Rect view = viewport;
    (int, double)? best;
    for (int i = 0; i < 100; i++) {
      final Finder line = find.text('line $i');
      if (line.evaluate().isEmpty) continue;
      final double top = tester.getTopLeft(line).dy;
      if (top < view.top || top >= view.bottom) continue;
      if (best == null || top < best.$2) best = (i, top);
    }
    return best!;
  }
}

void main() {
  for (final (String name, double drag, int insertAt)
      in <(String, double, int)>[
        ('锚点之前', -900, 200000),
        ('锚点与视口之间', -900, 520000),
        ('视口在锚点之前，插在更前面', 900, 100000),
        ('视口在锚点之前，插在视口与锚点之间', 1500, 485000),
      ]) {
    testWidgets('翻看时插入更早的短句，屏幕上的句子不动：$name', (WidgetTester tester) async {
      final _Feed feed = _Feed(tester);
      await feed.open(_script(100));
      await feed.playTo(500000);
      expect(find.text('line 50'), findsOneWidget);
      await tester.drag(find.byType(CustomScrollView), Offset(0, drag));
      await tester.pumpAndSettle();
      final (int line, double top) = feed.firstVisible();
      expect(line, isNot(50));

      await feed.add(<AsrCue>[
        for (int i = 1; i <= 5; i++) _cue(insertAt + i * 1000, 'short $i'),
      ]);
      expect(feed.firstVisible().$1, line);
      expect(feed.firstVisible().$2, closeTo(top, 0.5));
      await feed.close();
    });
  }

  testWidgets('播放停在两句之间时插入更早的短句，屏幕上的句子不动', (WidgetTester tester) async {
    final _Feed feed = _Feed(tester);
    await feed.open(_script(100));
    await feed.playTo(500000);
    await feed.playTo(505000);
    final (int line, double top) = feed.firstVisible();
    await feed.add(<AsrCue>[
      for (int i = 1; i <= 5; i++) _cue(100000 + i * 1000, 'short $i'),
    ]);
    expect(feed.firstVisible(), (line, top));
    await feed.close();
  });

  testWidgets('翻看时换成条数更少的最终稿，同一时刻的句子留在原处', (WidgetTester tester) async {
    final _Feed feed = _Feed(tester);
    await feed.open(_script(100));
    await feed.playTo(500000);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -900));
    await tester.pumpAndSettle();
    final (int line, double top) = feed.firstVisible();

    String stamp(int seconds) =>
        '00:${(seconds ~/ 60).toString().padLeft(2, '0')}:'
        '${(seconds % 60).toString().padLeft(2, '0')},000';
    final Directory dir = Directory.systemTemp.createTempSync('live-final');
    addTearDown(() => dir.deleteSync(recursive: true));
    final File srt = File('${dir.path}/full.srt')
      // 两句并一句：50 条，少于锚点下标 + 1。
      ..writeAsStringSync(
        <String>[
          for (int i = 0; i < 50; i++)
            '${i + 1}\n${stamp(i * 20)} --> ${stamp(i * 20 + 15)}\nfinal $i\n',
        ].join('\n'),
      );
    feed.source.finish(
      AsrTranscribeResult(
        srtPath: srt.path,
        segmentsPath: '',
        cueCount: 50,
        segmentCount: 100,
        totalMs: 1000000,
        fileDurationsMs: const <int>[1000000],
      ),
    );
    await pumpRealUntil(
      tester,
      () => find.text(t.audiobook_transcribe_final).evaluate().isNotEmpty,
      what: '换成最终稿',
    );
    await tester.pumpAndSettle();
    final Finder same = find.text('final ${line ~/ 2}');
    expect(same, findsOneWidget);
    expect(tester.getTopLeft(same).dy, closeTo(top, 0.5));
    await feed.close();
  });

  testWidgets('手指还按着拖动时来了新批次，拖动接着走', (WidgetTester tester) async {
    final _Feed feed = _Feed(tester);
    await feed.open(_script(100));
    await feed.playTo(500000);
    final TestGesture finger = await tester.startGesture(feed.viewport.center);
    for (int i = 0; i < 6; i++) {
      await finger.moveBy(const Offset(0, -30));
      await tester.pump(const Duration(milliseconds: 50));
    }
    final (int line, double top) = feed.firstVisible();
    await feed.add(<AsrCue>[
      for (int i = 1; i <= 5; i++) _cue(100000 + i * 1000, 'short $i'),
    ]);
    expect(feed.firstVisible().$1, line);
    expect(feed.firstVisible().$2, closeTo(top, 0.5));
    await finger.moveBy(const Offset(0, 40));
    await tester.pump();
    expect(
      tester.getTopLeft(find.text('line $line')).dy,
      closeTo(top + 40, 0.5),
    );
    await finger.up();
    await feed.close();
  });

  for (final Brightness brightness in Brightness.values) {
    testWidgets('墨水屏（${brightness.name}）下正在读的句子有描边与加粗', (
      WidgetTester tester,
    ) async {
      final _Feed feed = _Feed(tester);
      final ColorScheme scheme = buildEinkColorScheme(brightness);
      await feed.open(
        _script(5),
        theme: ThemeData(
          colorScheme: scheme,
          extensions: const <ThemeExtension<dynamic>>[FushiEinkTheme(true)],
        ),
      );
      await feed.playTo(10000);
      FontWeight? weight(String text) => tester
          .widget<RichText>(
            find.descendant(
              of: find.text(text),
              matching: find.byType(RichText),
            ),
          )
          .text
          .style
          ?.fontWeight;
      bool outlined(String text) => tester
          .widgetList<DecoratedBox>(
            find.ancestor(
              of: find.text(text),
              matching: find.descendant(
                of: find.byType(TranscriptLines),
                matching: find.byType(DecoratedBox),
              ),
            ),
          )
          .map((DecoratedBox box) => box.decoration)
          .whereType<BoxDecoration>()
          .any(
            (BoxDecoration d) => switch (d.border) {
              final Border b =>
                b.top.color.a > 0 && b.top.color != scheme.surface,
              _ => false,
            },
          );
      expect(outlined('line 1'), isTrue);
      expect(weight('line 1'), FontWeight.w700);
      expect(outlined('line 0'), isFalse);
      expect(weight('line 0'), isNot(FontWeight.w700));
      await feed.close();
    });
  }

  testWidgets('默认外观下只有正在读的句子铺柔和底色', (WidgetTester tester) async {
    final _Feed feed = _Feed(tester);
    await feed.open(_script(5));
    await feed.playTo(10000);
    final ThemeData theme = _fushiTheme();
    FushiAppleRow row(String text) => tester.widget<FushiAppleRow>(
      find.ancestor(of: find.text(text), matching: find.byType(FushiAppleRow)),
    );
    expect(row('line 1').selected, isTrue);
    expect(
      row('line 1').selectedBackground,
      theme.colorScheme.secondaryContainer,
    );
    expect(row('line 0').selected, isFalse);
    await feed.close();
  });

  testWidgets('键盘能把焦点移到句子上，来新批次焦点不丢，回车跳到该句', (WidgetTester tester) async {
    final _Feed feed = _Feed(tester);
    await feed.open(_script(100));
    await feed.playTo(500000);
    // 焦点所在的那一行（不是包着整张列表的作用域）。
    bool focused(String text) {
      final BuildContext? context = FocusManager.instance.primaryFocus?.context;
      final FushiListItem? row = context
          ?.findAncestorWidgetOfExactType<FushiListItem>();
      return (row?.title as Text?)?.data == text;
    }

    for (int i = 0; i < 40 && !focused('line 52'); i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
    }
    expect(focused('line 52'), isTrue);
    await feed.add(<AsrCue>[
      for (int i = 1; i <= 5; i++) _cue(100000 + i * 1000, 'short $i'),
    ]);
    expect(focused('line 52'), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    final TranscriptLines lines = tester.widget(find.byType(TranscriptLines));
    expect(lines.cues[lines.active].text, 'line 52');
    expect(focused('line 52'), isTrue);
    await feed.close();
  });

  testWidgets('键盘把列表带离正在读的句子也算翻看，换句不再拉回', (WidgetTester tester) async {
    final _Feed feed = _Feed(tester);
    await feed.open(_script(100));
    await feed.playTo(500000);
    final double bottom = feed.viewport.bottom;
    // 一路 Tab 到视口外的句子：框架把它滚进来。
    bool shown() {
      final Finder line = find.text('line 66');
      return line.evaluate().isNotEmpty &&
          tester.getRect(line).bottom <= bottom;
    }

    expect(shown(), isFalse);
    for (int i = 0; i < 60 && !shown(); i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
    }
    expect(shown(), isTrue);
    final double top = tester.getTopLeft(find.text('line 66')).dy;
    await feed.playTo(510000);
    expect(tester.getTopLeft(find.text('line 66')).dy, closeTo(top, 0.5));
    await feed.close();
  });
}
