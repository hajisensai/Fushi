import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoTextField;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fushi/src/media/video/audio_energy_probe.dart'
    show kSubtitleAutoAlignProbeLimitMs;
import 'package:fushi/src/media/video/subtitle_waveform_align_panel.dart';
import 'package:fushi/src/media/video/subtitle_waveform_painter.dart';
import 'package:fushi/src/media/video/subtitle_waveform_segments.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi_audio/fushi_audio.dart';

/// TODO-1315 lazy waveform render / TODO-1316 in-zoom auto-align button tests.
AudioCue _cue(int startMs, int endMs, {String text = ''}) {
  return AudioCue()
    ..bookKey = ''
    ..chapterHref = ''
    ..sentenceIndex = 0
    ..textFragmentId = ''
    ..text = text
    ..startMs = startMs
    ..endMs = endMs
    ..audioFileIndex = 0;
}

Widget _host({
  required List<AudioCue> cues,
  required Future<List<double>> Function() loadWaveform,
  int initialDelayMs = 0,
  int durationMs = 60000,
  Future<void> Function(int delayMs)? onCommitDelay,
  Future<int?> Function()? onAutoAlign,
  Future<void> Function(int startMs)? onPlayCue,
  bool Function()? isPlaying,
  Future<void> Function()? onTogglePlayPause,
  Map<ShortcutActivator, VoidCallback>? keyboardShortcuts,
  Future<void> Function(int positionMs)? onSeek,
  int Function()? currentPositionMs,
  Listenable? positionListenable,
}) {
  return MaterialApp(
    home: Scaffold(
      body: Center(
        child: SizedBox(
          width: 400,
          child: SubtitleWaveformAlignPanel(
            initialDelayMs: initialDelayMs,
            cues: cues,
            durationMs: durationMs,
            // 60 秒的片子只有一段：每次点开恰好抽一次（下面的 loads 计数据此）。
            loadWaveformSegment: (int start, int end) => loadWaveform(),
            onCommitDelay: onCommitDelay,
            onAutoAlign: onAutoAlign,
            onPlayCue: onPlayCue,
            isPlaying: isPlaying,
            onTogglePlayPause: onTogglePlayPause,
            keyboardShortcuts: keyboardShortcuts,
            onSeek: onSeek,
            currentPositionMs: currentPositionMs,
            positionListenable: positionListenable,
          ),
        ),
      ),
    ),
  );
}

SubtitleWaveformPainter _zoomPainter(WidgetTester tester) {
  final CustomPaint paint = tester
      .widgetList<CustomPaint>(
        find.descendant(
          of: find.byType(SubtitleWaveformZoomView),
          matching: find.byType(CustomPaint),
        ),
      )
      .firstWhere((CustomPaint w) => w.painter is SubtitleWaveformPainter);
  return paint.painter! as SubtitleWaveformPainter;
}

const Key _stripKey = ValueKey<String>('subtitle-waveform-cue-strip');
const Key _hscrollKey = ValueKey<String>('subtitle-waveform-hscroll');

const Key _openKey = ValueKey<String>('subtitle-waveform-open-button');

/// TODO-1315: tapping the entry lazily probes then opens the zoom dialog.
Future<void> _openZoom(WidgetTester tester) async {
  await tester.tap(find.byKey(_openKey));
  await tester.pumpAndSettle();
}

/// The zoom view's single FilledButton is the auto-align button (TODO-1316).
Finder get _autoAlignButton => find.descendant(
  of: find.byType(SubtitleWaveformZoomView),
  matching: find.byType(FilledButton),
);

void main() {
  testWidgets(
    'TODO-1315: mount does NOT probe waveform (lazy); entry visible',
    (WidgetTester tester) async {
      int loads = 0;
      await tester.pumpWidget(
        _host(
          cues: <AudioCue>[_cue(1000, 2000)],
          loadWaveform: () async {
            loads++;
            return <double>[-60, -20, -40, -10, -30, -5];
          },
        ),
      );
      await tester.pumpAndSettle();
      expect(loads, 0);
      expect(find.byKey(_openKey), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.byType(SubtitleWaveformZoomView), findsNothing);
      expect(
        find.byWidgetPredicate(
          (Widget w) =>
              w is CustomPaint && w.painter is SubtitleWaveformPainter,
        ),
        findsNothing,
      );
    },
  );

  testWidgets(
    'TODO-1315: tap entry probes once then opens zoom (legend+slider)',
    (WidgetTester tester) async {
      int loads = 0;
      await tester.pumpWidget(
        _host(
          cues: <AudioCue>[_cue(1000, 2000), _cue(3000, 4000)],
          loadWaveform: () async {
            loads++;
            return <double>[-60, -20, -40, -10, -30, -5];
          },
          onCommitDelay: (int _) async {},
        ),
      );
      await tester.pumpAndSettle();
      await _openZoom(tester);
      expect(loads, 1);
      expect(find.byType(SubtitleWaveformZoomView), findsOneWidget);
      expect(
        find.text(t.video_subtitle_waveform_legend_energy),
        findsOneWidget,
      );
      expect(find.text(t.video_subtitle_waveform_legend_cue), findsOneWidget);
      expect(
        find.text(t.video_subtitle_waveform_legend_playhead),
        findsOneWidget,
      );
      expect(find.byType(Slider), findsOneWidget);
    },
  );

  testWidgets(
    'TODO-1315: empty envelope (mobile degrade) => unavailable hint, no dialog',
    (WidgetTester tester) async {
      await tester.pumpWidget(
        _host(
          cues: <AudioCue>[_cue(1000, 2000)],
          loadWaveform: () async => const <double>[],
        ),
      );
      await tester.pumpAndSettle();
      await _openZoom(tester);
      expect(find.byType(SubtitleWaveformZoomView), findsNothing);
      expect(find.text(t.video_subtitle_waveform_unavailable), findsOneWidget);
    },
  );

  // TODO-1315 回归守卫（BUG-623）：入口按钮**永不**因波形探测结果消失。历史上
  // 挂载时预探测、探测为空即 [SizedBox.shrink] 收起整个入口，弱设备 / 移动端因此「字幕调轴
  // 入口也没了、进不去」。现在入口常驻可见：挂载即在、点击探测为空只内联提示不可用、入口
  // 仍在可重试。这三态（挂载 / 探测中 / 探测空）下入口 key 都必须 findsOneWidget。
  testWidgets(
    'TODO-1315 guard: entry button never disappears (mount / probing / empty)',
    (WidgetTester tester) async {
      final Completer<List<double>> gate = Completer<List<double>>();
      await tester.pumpWidget(
        _host(
          cues: <AudioCue>[_cue(1000, 2000)],
          loadWaveform: () => gate.future,
        ),
      );
      await tester.pumpAndSettle();
      // 挂载态：入口在，无 spinner（未预探测）。
      expect(find.byKey(_openKey), findsOneWidget);
      expect(find.byType(SubtitleWaveformZoomView), findsNothing);

      // 点击进入探测中态：入口仍在（切成 spinner），探测未完成。
      await tester.tap(find.byKey(_openKey));
      await tester.pump();
      expect(find.byKey(_openKey), findsOneWidget);

      // 探测返回空包络（移动端降级）：入口仍在、不弹窗、内联提示不可用。
      gate.complete(const <double>[]);
      await tester.pumpAndSettle();
      expect(find.byKey(_openKey), findsOneWidget);
      expect(find.byType(SubtitleWaveformZoomView), findsNothing);
      expect(find.text(t.video_subtitle_waveform_unavailable), findsOneWidget);
    },
  );

  testWidgets(
    'TODO-1315: closing zoom view releases envelope; re-open re-probes',
    (WidgetTester tester) async {
      int loads = 0;
      await tester.pumpWidget(
        _host(
          cues: <AudioCue>[_cue(1000, 2000)],
          loadWaveform: () async {
            loads++;
            return <double>[-60, -20, -40, -10, -30, -5];
          },
          onCommitDelay: (int _) async {},
        ),
      );
      await tester.pumpAndSettle();
      await _openZoom(tester);
      expect(loads, 1);
      expect(find.byType(SubtitleWaveformZoomView), findsOneWidget);
      await tester.tap(
        find.descendant(
          of: find.byType(SubtitleWaveformZoomView),
          matching: find.byIcon(FushiIcons.close),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(SubtitleWaveformZoomView), findsNothing);
      await _openZoom(tester);
      expect(loads, 2);
      expect(find.byType(SubtitleWaveformZoomView), findsOneWidget);
    },
  );

  testWidgets('TODO-1316: zoom auto-align button calls onAutoAlign + commits', (
    WidgetTester tester,
  ) async {
    final List<int> committed = <int>[];
    int autoCalls = 0;
    await tester.pumpWidget(
      _host(
        cues: <AudioCue>[_cue(1000, 2000)],
        loadWaveform: () async => <double>[-60, -20, -40, -10, -30, -5],
        onCommitDelay: (int ms) async => committed.add(ms),
        onAutoAlign: () async {
          autoCalls++;
          return 250;
        },
      ),
    );
    await tester.pumpAndSettle();
    await _openZoom(tester);
    expect(_zoomPainter(tester).previewDelayMs, 0);
    expect(_autoAlignButton, findsOneWidget);
    await tester.ensureVisible(_autoAlignButton);
    await tester.pumpAndSettle();
    await tester.tap(_autoAlignButton);
    await tester.pumpAndSettle();
    expect(autoCalls, 1);
    expect(committed, <int>[250]);
    expect(_zoomPainter(tester).previewDelayMs, 250);
  });

  testWidgets(
    'TODO-1316: auto-align low confidence (null) => hint, no commit',
    (WidgetTester tester) async {
      final List<int> committed = <int>[];
      await tester.pumpWidget(
        _host(
          cues: <AudioCue>[_cue(1000, 2000)],
          loadWaveform: () async => <double>[-60, -20, -40, -10, -30, -5],
          onCommitDelay: (int ms) async => committed.add(ms),
          onAutoAlign: () async => null,
        ),
      );
      await tester.pumpAndSettle();
      await _openZoom(tester);
      await tester.ensureVisible(_autoAlignButton);
      await tester.pumpAndSettle();
      await tester.tap(_autoAlignButton);
      await tester.pumpAndSettle();
      expect(committed, isEmpty);
      expect(_zoomPainter(tester).previewDelayMs, 0);
      expect(
        find.text(t.video_subtitle_auto_align_low_confidence),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'TODO-1316: no onAutoAlign => no auto-align button in zoom view',
    (WidgetTester tester) async {
      await tester.pumpWidget(
        _host(
          cues: <AudioCue>[_cue(1000, 2000)],
          loadWaveform: () async => <double>[-60, -20, -40, -10, -30, -5],
          onCommitDelay: (int _) async {},
        ),
      );
      await tester.pumpAndSettle();
      await _openZoom(tester);
      expect(find.byType(SubtitleWaveformZoomView), findsOneWidget);
      expect(_autoAlignButton, findsNothing);
    },
  );

  testWidgets('zoom view +50 step writes back _delayMs via onCommitDelay', (
    WidgetTester tester,
  ) async {
    final List<int> committed = <int>[];
    await tester.pumpWidget(
      _host(
        cues: <AudioCue>[_cue(1000, 2000)],
        loadWaveform: () async => <double>[-60, -20, -40, -10, -30, -5],
        onCommitDelay: (int ms) async => committed.add(ms),
      ),
    );
    await tester.pumpAndSettle();
    await _openZoom(tester);
    expect(_zoomPainter(tester).previewDelayMs, 0);
    final Finder plus = find.descendant(
      of: find.byType(SubtitleWaveformZoomView),
      matching: find.byIcon(FushiIcons.chevronRight),
    );
    await tester.ensureVisible(plus);
    await tester.pumpAndSettle();
    await tester.tap(plus);
    await tester.pumpAndSettle();
    expect(committed, <int>[50]);
    expect(_zoomPainter(tester).previewDelayMs, 50);
  });

  testWidgets('horizontal scan drag over waveform does NOT change delay', (
    WidgetTester tester,
  ) async {
    final List<int> committed = <int>[];
    await tester.pumpWidget(
      _host(
        cues: <AudioCue>[_cue(1000, 2000)],
        loadWaveform: () async => <double>[
          -60,
          -20,
          -40,
          -10,
          -30,
          -5,
          -50,
          -12,
        ],
        onCommitDelay: (int ms) async => committed.add(ms),
      ),
    );
    await tester.pumpAndSettle();
    await _openZoom(tester);
    final int before = _zoomPainter(tester).previewDelayMs;
    await tester.drag(
      find.byKey(const ValueKey<String>('subtitle-waveform-hscroll')),
      const Offset(-160, 0),
    );
    await tester.pumpAndSettle();
    expect(committed, isEmpty);
    expect(_zoomPainter(tester).previewDelayMs, before);
  });

  testWidgets('TODO-1244: zoom view shows cue text on the aligned strip', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      _host(
        cues: <AudioCue>[
          _cue(1000, 2000, text: 'ohayou'),
          _cue(3000, 4000, text: 'konbanwa'),
        ],
        loadWaveform: () async => <double>[-60, -20, -40, -10, -30, -5],
      ),
    );
    await tester.pumpAndSettle();
    await _openZoom(tester);
    // 文本同时出现在波形文本条与新加的字幕列表里（各一处）。
    expect(find.text('ohayou'), findsWidgets);
    expect(find.text('konbanwa'), findsWidgets);
  });

  testWidgets('TODO-1244: empty-text cues render no strip chip', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      _host(
        cues: <AudioCue>[_cue(1000, 2000)],
        loadWaveform: () async => <double>[-60, -20, -40, -10, -30, -5],
      ),
    );
    await tester.pumpAndSettle();
    await _openZoom(tester);
    expect(find.byIcon(FushiIcons.playCircle), findsNothing);
  });

  testWidgets('TODO-1244: tapping a cue chip seeks+plays that line (delay 0)', (
    WidgetTester tester,
  ) async {
    final List<int> played = <int>[];
    await tester.pumpWidget(
      _host(
        cues: <AudioCue>[_cue(1000, 2000, text: 'ohayou')],
        loadWaveform: () async => <double>[-60, -20, -40, -10, -30, -5],
        onPlayCue: (int startMs) async => played.add(startMs),
      ),
    );
    await tester.pumpAndSettle();
    await _openZoom(tester);
    expect(find.byIcon(FushiIcons.playCircle), findsWidgets);
    // 文本条与列表都渲染该句；点第一处（波形文本条 chip）即 seek+play。
    await tester.tap(find.text('ohayou').first);
    await tester.pumpAndSettle();
    expect(played, <int>[1000]);
  });

  testWidgets(
    'TODO-1244: per-cue play seeks to shifted time (start + preview delay)',
    (WidgetTester tester) async {
      final List<int> played = <int>[];
      await tester.pumpWidget(
        _host(
          cues: <AudioCue>[_cue(1000, 2000, text: 'ohayou')],
          loadWaveform: () async => <double>[-60, -20, -40, -10, -30, -5],
          initialDelayMs: 200,
          onCommitDelay: (int _) async {},
          onPlayCue: (int startMs) async => played.add(startMs),
        ),
      );
      await tester.pumpAndSettle();
      await _openZoom(tester);
      expect(_zoomPainter(tester).previewDelayMs, 200);
      await tester.tap(find.text('ohayou').first);
      await tester.pumpAndSettle();
      expect(played, <int>[1200]);
    },
  );

  testWidgets('cue list: shows all non-empty cues; empty-text cue is skipped', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      _host(
        cues: <AudioCue>[
          _cue(1000, 2000, text: 'ohayou'),
          _cue(2500, 3000), // 空文本：列表与文本条都跳过。
          _cue(3000, 4000, text: 'konbanwa'),
        ],
        loadWaveform: () async => <double>[-60, -20, -40, -10, -30, -5],
        onPlayCue: (int _) async {},
      ),
    );
    await tester.pumpAndSettle();
    await _openZoom(tester);
    final Finder list = find.byKey(
      const ValueKey<String>('subtitle-waveform-cue-list'),
    );
    expect(list, findsOneWidget);
    // 列表里两句都在（文本条另有一份，故用 descendant 限定到列表内各一处）。
    expect(
      find.descendant(of: list, matching: find.text('ohayou')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: list, matching: find.text('konbanwa')),
      findsOneWidget,
    );
  });

  testWidgets('cue list: tapping a list row seeks+plays that line', (
    WidgetTester tester,
  ) async {
    final List<int> played = <int>[];
    await tester.pumpWidget(
      _host(
        cues: <AudioCue>[
          _cue(1000, 2000, text: 'ohayou'),
          _cue(5000, 6000, text: 'konbanwa'),
        ],
        loadWaveform: () async => <double>[-60, -20, -40, -10, -30, -5],
        onPlayCue: (int startMs) async => played.add(startMs),
      ),
    );
    await tester.pumpAndSettle();
    await _openZoom(tester);
    final Finder list = find.byKey(
      const ValueKey<String>('subtitle-waveform-cue-list'),
    );
    final Finder row = find.descendant(
      of: list,
      matching: find.text('konbanwa'),
    );
    await tester.ensureVisible(row);
    await tester.pumpAndSettle();
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(played, <int>[5000]);
  });

  testWidgets('no cue list section when all cues are empty-text', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      _host(
        cues: <AudioCue>[_cue(1000, 2000)],
        loadWaveform: () async => <double>[-60, -20, -40, -10, -30, -5],
      ),
    );
    await tester.pumpAndSettle();
    await _openZoom(tester);
    expect(
      find.byKey(const ValueKey<String>('subtitle-waveform-cue-list')),
      findsNothing,
    );
  });

  testWidgets('play/pause button: hidden without callbacks, shown + toggles', (
    WidgetTester tester,
  ) async {
    // 无 isPlaying/onTogglePlayPause：不显示播放/暂停按钮。
    await tester.pumpWidget(
      _host(
        cues: <AudioCue>[_cue(1000, 2000, text: 'ohayou')],
        loadWaveform: () async => <double>[-60, -20, -40, -10, -30, -5],
      ),
    );
    await tester.pumpAndSettle();
    await _openZoom(tester);
    expect(find.byIcon(FushiIcons.pause), findsNothing);
    // 关掉再用带回调的宿主重开。
    await tester.tap(
      find.descendant(
        of: find.byType(SubtitleWaveformZoomView),
        matching: find.byIcon(FushiIcons.close),
      ),
    );
    await tester.pumpAndSettle();

    bool playing = true;
    int toggles = 0;
    await tester.pumpWidget(
      _host(
        cues: <AudioCue>[_cue(1000, 2000, text: 'ohayou')],
        loadWaveform: () async => <double>[-60, -20, -40, -10, -30, -5],
        isPlaying: () => playing,
        onTogglePlayPause: () async {
          toggles++;
          playing = !playing;
        },
      ),
    );
    await tester.pumpAndSettle();
    await _openZoom(tester);
    // 播放中显示暂停图标。
    expect(find.byIcon(FushiIcons.pause), findsOneWidget);
    await tester.tap(find.byIcon(FushiIcons.pause));
    await tester.pumpAndSettle();
    expect(toggles, 1);
    // 暂停后图标翻成播放。
    expect(find.byIcon(FushiIcons.play), findsWidgets);
  });

  testWidgets(
    'playhead ticker: currentPositionMs drives painter live (~30fps)',
    (WidgetTester tester) async {
      int posMs = 1500;
      await tester.pumpWidget(
        _host(
          cues: <AudioCue>[_cue(1000, 2000, text: 'ohayou')],
          loadWaveform: () async => <double>[-60, -20, -40, -10, -30, -5],
          currentPositionMs: () => posMs,
        ),
      );
      await tester.pumpAndSettle();
      await _openZoom(tester);
      expect(_zoomPainter(tester).currentPositionMs, 1500);
      // 位置推进但 controller 未通知（模拟句中）：自驱 ticker 仍在 ~33ms 后刷新播放头。
      posMs = 1750;
      await tester.pump(const Duration(milliseconds: 40));
      expect(_zoomPainter(tester).currentPositionMs, 1750);
      // 关闭放大视图，停掉 ticker（避免 pending timer 泄漏）。
      await tester.tap(
        find.descendant(
          of: find.byType(SubtitleWaveformZoomView),
          matching: find.byIcon(FushiIcons.close),
        ),
      );
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'keyboard shortcuts: space binding fires inside the zoom dialog',
    (WidgetTester tester) async {
      int spaceHits = 0;
      final Map<ShortcutActivator, VoidCallback> shortcuts =
          <ShortcutActivator, VoidCallback>{
            const SingleActivator(LogicalKeyboardKey.space): () => spaceHits++,
          };
      await tester.pumpWidget(
        _host(
          cues: <AudioCue>[_cue(1000, 2000, text: 'ohayou')],
          loadWaveform: () async => <double>[-60, -20, -40, -10, -30, -5],
          keyboardShortcuts: shortcuts,
        ),
      );
      await tester.pumpAndSettle();
      await _openZoom(tester);
      // 弹窗自动聚焦 → 空格冒泡到 CallbackShortcuts 命中绑定（视频页快捷键在弹窗夺焦后收不到）。
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      expect(spaceHits, 1);
    },
  );

  testWidgets(
    'BUG-918: typing the offset commits live (no Enter) via debounce, '
    'without clobbering the typed text',
    (WidgetTester tester) async {
      final List<int> committed = <int>[];
      await tester.pumpWidget(
        _host(
          cues: <AudioCue>[_cue(1000, 2000)],
          loadWaveform: () async => <double>[-60, -20, -40, -10, -30, -5],
          onCommitDelay: (int ms) async => committed.add(ms),
        ),
      );
      await tester.pumpAndSettle();
      await _openZoom(tester);
      final Finder field = find.descendant(
        of: find.byType(SubtitleWaveformZoomView),
        matching: find.byType(CupertinoTextField),
      );
      expect(field, findsOneWidget);
      await tester.ensureVisible(field);
      await tester.pumpAndSettle();

      // 键入偏移值但**不按回车**：去抖窗口内还未提交。
      await tester.enterText(field, '1230');
      await tester.pump();
      expect(committed, isEmpty);

      // 停手过了去抖窗口 → 无需回车即落到延迟（onCommitDelay 收到键入值）。
      await tester.pump(const Duration(milliseconds: 400));
      expect(committed, <int>[1230]);

      // 去抖提交走 syncField:false，不回写输入框文本：用户键入的字符仍在，
      // 光标不被弹到行尾（保证随后退格 / 继续编辑不错位）。
      expect(find.text('1230'), findsWidgets);
    },
  );

  testWidgets(
    'BUG-918: erasing a digit re-commits the shortened value live (no Enter)',
    (WidgetTester tester) async {
      final List<int> committed = <int>[];
      await tester.pumpWidget(
        _host(
          cues: <AudioCue>[_cue(1000, 2000)],
          loadWaveform: () async => <double>[-60, -20, -40, -10, -30, -5],
          initialDelayMs: 1230,
          onCommitDelay: (int ms) async => committed.add(ms),
        ),
      );
      await tester.pumpAndSettle();
      await _openZoom(tester);
      final Finder field = find.descendant(
        of: find.byType(SubtitleWaveformZoomView),
        matching: find.byType(CupertinoTextField),
      );
      await tester.ensureVisible(field);
      await tester.pumpAndSettle();

      // 模拟退格删掉末位 0：文本从 1230 → 123，不按回车。
      await tester.enterText(field, '123');
      await tester.pump(const Duration(milliseconds: 400));
      expect(committed, <int>[123]);
    },
  );

  testWidgets(
    'BUG-918: partial input (empty / lone sign) does not commit or revert',
    (WidgetTester tester) async {
      final List<int> committed = <int>[];
      await tester.pumpWidget(
        _host(
          cues: <AudioCue>[_cue(1000, 2000)],
          loadWaveform: () async => <double>[-60, -20, -40, -10, -30, -5],
          onCommitDelay: (int ms) async => committed.add(ms),
        ),
      );
      await tester.pumpAndSettle();
      await _openZoom(tester);
      final Finder field = find.descendant(
        of: find.byType(SubtitleWaveformZoomView),
        matching: find.byType(CupertinoTextField),
      );
      await tester.ensureVisible(field);
      await tester.pumpAndSettle();

      // 清空 + 只留正负号：解析失败 → 不提交、不回退（保留中间态可继续键入）。
      await tester.enterText(field, '');
      await tester.pump(const Duration(milliseconds: 400));
      await tester.enterText(field, '-');
      await tester.pump(const Duration(milliseconds: 400));
      expect(committed, isEmpty);
      expect(find.text('-'), findsWidgets);
    },
  );

  testWidgets('waveform tap seeks the playhead to the tapped time', (
    WidgetTester tester,
  ) async {
    final List<int> seeks = <int>[];
    await tester.pumpWidget(
      _host(
        cues: <AudioCue>[_cue(1000, 2000, text: 'ohayou')],
        loadWaveform: () async => <double>[-60, -20, -40, -10, -30, -5],
        onSeek: (int ms) async => seeks.add(ms),
      ),
    );
    await tester.pumpAndSettle();
    await _openZoom(tester);
    // 点波形近左缘 → seek 到接近 0 的时间；只验证 tap→seek 接线（几何精度不苛求）。
    final Rect r = tester.getRect(
      find.byKey(const ValueKey<String>('subtitle-waveform-hscroll')),
    );
    await tester.tapAt(Offset(r.left + 2, r.top + 20));
    await tester.pumpAndSettle();
    expect(seeks, hasLength(1));
    expect(seeks.single, inInclusiveRange(0, 60000));
    expect(seeks.single, lessThan(1000)); // 近左缘 → 时间很小
  });

  testWidgets(
    'cue strip drag: sliding the subtitle strip right commits a larger delay',
    (WidgetTester tester) async {
      final List<int> committed = <int>[];
      await tester.pumpWidget(
        _host(
          cues: <AudioCue>[
            _cue(1000, 2000, text: 'ohayou'),
            _cue(30000, 31000, text: 'konbanwa'),
          ],
          loadWaveform: () async => <double>[
            -60,
            -20,
            -40,
            -10,
            -30,
            -5,
            -50,
            -12,
          ],
          onCommitDelay: (int ms) async => committed.add(ms),
        ),
      );
      await tester.pumpAndSettle();
      await _openZoom(tester);
      expect(_zoomPainter(tester).previewDelayMs, 0);
      expect(find.byKey(_stripKey), findsOneWidget);
      // 字幕条铺满整条时间轴、宽超视口，其几何中心在视口外；改用视口内、落在底部字幕条
      // 高度上的点起拖（波形容器上部是波形区、底部 56px 是字幕条）。
      final Rect box = tester.getRect(find.byKey(_hscrollKey));
      final Offset start = Offset(box.left + 60, box.bottom - 18);
      await tester.dragFrom(start, const Offset(140, 0));
      await tester.pumpAndSettle();
      // 向右拖字幕块 → 延迟增大（正），松手落盘一次。
      expect(committed, hasLength(1));
      expect(committed.single, greaterThan(0));
      expect(_zoomPainter(tester).previewDelayMs, committed.single);
    },
  );

  /// 波形区横向 [ScrollPosition]（放大视图里唯一的横向滚动区）。
  ScrollPosition hscrollPosition(WidgetTester tester) {
    return tester
        .state<ScrollableState>(
          find.descendant(
            of: find.byKey(_hscrollKey),
            matching: find.byType(Scrollable),
          ),
        )
        .position;
  }

  testWidgets(
    'BUG-1214: mouse wheel pans the timeline horizontally (no delay change)',
    (WidgetTester tester) async {
      final List<int> committed = <int>[];
      await tester.pumpWidget(
        _host(
          cues: <AudioCue>[_cue(1000, 2000, text: 'ohayou')],
          loadWaveform: () async => <double>[
            -60,
            -20,
            -40,
            -10,
            -30,
            -5,
            -50,
            -12,
          ],
          onCommitDelay: (int ms) async => committed.add(ms),
        ),
      );
      await tester.pumpAndSettle();
      await _openZoom(tester);

      final ScrollPosition position = hscrollPosition(tester);
      expect(position.pixels, 0);
      // 前提：内容确实超出视口（否则本用例什么都没测）。
      expect(position.maxScrollExtent, greaterThan(0));

      // 物理滚轮发的是 (0, dy)；横向 Scrollable 只吃 dx，故裸滚轮本来毫无反应
      // （回归判据：删掉 WheelToHorizontalScroll 后 pixels 恒为 0）。
      final Rect box = tester.getRect(find.byKey(_hscrollKey));
      final TestPointer wheel = TestPointer(1, PointerDeviceKind.mouse);
      wheel.hover(Offset(box.left + 20, box.top + 20));
      await tester.sendEventToBinding(wheel.scroll(const Offset(0, 120)));
      await tester.pumpAndSettle();
      expect(position.pixels, 120);

      // 反向滚回去，且不越过左端（clamp 生效）。
      await tester.sendEventToBinding(wheel.scroll(const Offset(0, -400)));
      await tester.pumpAndSettle();
      expect(position.pixels, 0);

      // 平移视图**不得**动延迟——滚轮只滚，不是「拖字幕块调轴」。
      expect(committed, isEmpty);
      expect(_zoomPainter(tester).previewDelayMs, 0);
    },
  );

  testWidgets(
    'BUG-1214: non-mouse (trackpad) vertical scroll is left to the outer '
    'scrollable',
    (WidgetTester tester) async {
      await tester.pumpWidget(
        _host(
          cues: <AudioCue>[_cue(1000, 2000, text: 'ohayou')],
          loadWaveform: () async => <double>[
            -60,
            -20,
            -40,
            -10,
            -30,
            -5,
            -50,
            -12,
          ],
        ),
      );
      await tester.pumpAndSettle();
      await _openZoom(tester);

      final ScrollPosition position = hscrollPosition(tester);
      final Rect box = tester.getRect(find.byKey(_hscrollKey));
      // 触控板两个轴都能给（横向分量本来就被 Scrollable 直接吃掉），翻轴只对物理
      // 鼠标做——与 Flutter 自身 pointerAxisModifiers 的取舍同源。
      final TestPointer pad = TestPointer(1, PointerDeviceKind.trackpad);
      pad.hover(Offset(box.left + 20, box.top + 20));
      await tester.sendEventToBinding(pad.scroll(const Offset(0, 120)));
      await tester.pumpAndSettle();
      expect(position.pixels, 0);
    },
  );

  testWidgets(
    'cue strip drag: read-only (no onCommitDelay) => no align-drag gesture',
    (WidgetTester tester) async {
      await tester.pumpWidget(
        _host(
          cues: <AudioCue>[_cue(1000, 2000, text: 'ohayou')],
          loadWaveform: () async => <double>[-60, -20, -40, -10, -30, -5],
        ),
      );
      await tester.pumpAndSettle();
      await _openZoom(tester);
      // 无 onCommitDelay：字幕条只读，不挂对轴拖动手势（key 不存在）。
      expect(find.byKey(_stripKey), findsNothing);
    },
  );

  // ---------------------------------------------------------------------
  // BUG-1486：波形字幕条（上）与字幕列表（下）必须锚在同一时间——两块是同一份 cue 的
  // 两个视图，用户拿它们互相对照「这段波形是哪句话」。历史上只有列表跟随播放头、波形横向
  // 滚动恒停在 offset 0，于是上面显示片头几句、下面高亮当前句，上下字幕对不上。
  // ---------------------------------------------------------------------

  /// 一分钟、每秒一句的 cue 列表（S0..S59），用来把「上下锚点」拉开到肉眼可见。
  List<AudioCue> secondlyCues() => <AudioCue>[
    for (int i = 0; i < 60; i++) _cue(i * 1000, i * 1000 + 800, text: 'S$i'),
  ];

  Finder stripText(String text) =>
      find.descendant(of: find.byKey(_stripKey), matching: find.text(text));

  Finder listText(String text) => find.descendant(
    of: find.byKey(const ValueKey<String>('subtitle-waveform-cue-list')),
    matching: find.text(text),
  );

  /// 关掉放大视图，停掉 30fps ticker（避免 pending timer 泄漏）。
  Future<void> closeZoom(WidgetTester tester) async {
    await tester.tap(
      find.descendant(
        of: find.byType(SubtitleWaveformZoomView),
        matching: find.byIcon(FushiIcons.close),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'BUG-1486: opening mid-video anchors BOTH the waveform strip and the '
    'cue list to the playhead',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1200, 1600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        _host(
          cues: secondlyCues(),
          loadWaveform: () async => <double>[-60, -20, -40, -10, -30, -5],
          onCommitDelay: (int _) async {},
          onPlayCue: (int _) async {},
          // 暂停打开：跟随不生效，全靠开场锚定；不锚就是上下都停在片头。
          isPlaying: () => false,
          currentPositionMs: () => 30000,
        ),
      );
      await tester.pumpAndSettle();
      await _openZoom(tester);

      // 上（字幕条）与下（列表）显示同一句：播放头所在的 S30。
      expect(stripText('S30'), findsOneWidget);
      expect(listText('S30'), findsOneWidget);
      // 上面不再停在片头（历史 bug 的症状）。
      expect(stripText('S0'), findsNothing);
      await closeZoom(tester);
    },
  );

  testWidgets(
    'BUG-1486: while playing, the waveform strip follows the playhead '
    'together with the cue list',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1200, 1600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      int posMs = 1500;
      await tester.pumpWidget(
        _host(
          cues: secondlyCues(),
          loadWaveform: () async => <double>[-60, -20, -40, -10, -30, -5],
          onCommitDelay: (int _) async {},
          onPlayCue: (int _) async {},
          isPlaying: () => true,
          currentPositionMs: () => posMs,
        ),
      );
      await tester.pumpAndSettle();
      await _openZoom(tester);
      // 开场：上下都在片头（播放头就在那儿）。
      expect(stripText('S1'), findsOneWidget);

      // 播到 45s：30fps 自驱 ticker 推进 → 当前句变化 → 上下一起跟随。
      posMs = 45000;
      for (int i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 40));
      }
      await tester.pumpAndSettle();

      expect(stripText('S45'), findsOneWidget);
      expect(listText('S45'), findsOneWidget);
      // 上面没有把片头那几句一起留着（说明真的滚过去了，不是靠裁剪余量蒙对）。
      expect(stripText('S1'), findsNothing);
      await closeZoom(tester);
    },
  );

  // ---------------------------------------------------------------------
  // BUG-1729：时间重叠的 cue（.ass 同屏双行/注音天然存在）在波形文本条上必须竖排
  // 分行显示，不得叠画。历史实现每个 chip 都是 top: 0 / bottom: 0（占满条带全高）、
  // x 只由时间决定，重叠句直接叠成一团。
  // ---------------------------------------------------------------------

  testWidgets('BUG-1729: time-overlapping cues land on different strip lanes', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      _host(
        cues: <AudioCue>[
          _cue(1000, 3000, text: 'ohayou'),
          _cue(1500, 3500, text: 'konbanwa'),
        ],
        loadWaveform: () async => <double>[-60, -20, -40, -10, -30, -5],
        onCommitDelay: (int _) async {},
      ),
    );
    await tester.pumpAndSettle();
    await _openZoom(tester);
    final Rect a = tester.getRect(stripText('ohayou'));
    final Rect b = tester.getRect(stripText('konbanwa'));
    // 竖排分行：两 chip 文本 top 不同、矩形互不相交（历史 bug：同 top 且水平叠画）。
    expect(a.top, isNot(closeTo(b.top, 0.5)));
    expect(a.overlaps(b), isFalse);
  });

  group('BUG-1729: layoutCueStripChips greedy lane assignment (pure)', () {
    List<CueStripSlot?> layout(
      List<AudioCue> cues, {
      double contentWidth = 7200,
      int maxLanes = 3,
    }) {
      return layoutCueStripChips(
        cues: cues,
        delayMs: 0,
        windowEndMs: 60000,
        contentWidth: contentWidth,
        minChipWidth: 48,
        maxLanes: maxLanes,
      );
    }

    test('time-overlapping cues get different lanes', () {
      final List<CueStripSlot?> slots = layout(<AudioCue>[
        _cue(1000, 3000, text: 'a'),
        _cue(1500, 3500, text: 'b'),
      ]);
      expect(slots[0]!.lane, 0);
      expect(slots[1]!.lane, 1);
    });

    test(
      'pixel fake-overlap (min chip width at low zoom) also splits lanes',
      () {
        // 两句时间不重叠（0-100ms / 200-300ms），但低缩放下每句真实像素宽 ~1px，
        // 被 minChipWidth=48 撑宽后像素区间重叠 → 仍要分行（按像素判、不按时间判）。
        final List<CueStripSlot?> slots = layout(<AudioCue>[
          _cue(0, 100, text: 'a'),
          _cue(200, 300, text: 'b'),
        ], contentWidth: 600);
        expect(slots[0]!.lane, 0);
        expect(slots[1]!.lane, 1);
      },
    );

    test('non-overlapping cues all stay on lane 0', () {
      final List<CueStripSlot?> slots = layout(<AudioCue>[
        _cue(1000, 2000, text: 'a'),
        _cue(3000, 4000, text: 'b'),
        _cue(5000, 6000, text: 'c'),
      ]);
      expect(slots.map((CueStripSlot? s) => s!.lane), everyElement(0));
    });

    test(
      'lane cap: 4 mutually overlapping cues cap at 3 lanes (last shared)',
      () {
        final List<CueStripSlot?> slots = layout(<AudioCue>[
          _cue(1000, 9000, text: 'a'),
          _cue(1100, 9000, text: 'b'),
          _cue(1200, 9000, text: 'c'),
          _cue(1300, 9000, text: 'd'),
        ]);
        expect(slots[0]!.lane, 0);
        expect(slots[1]!.lane, 1);
        expect(slots[2]!.lane, 2);
        // 封顶：第 4 句挤进最后一行（接受叠画），不再开第 4 行。
        expect(slots[3]!.lane, 2);
      },
    );

    test('empty-text cue gets no slot and reserves no lane', () {
      final List<CueStripSlot?> slots = layout(<AudioCue>[
        _cue(1000, 3000), // 空文本：不上墙、不占 lane。
        _cue(1500, 3500, text: 'b'),
      ]);
      expect(slots[0], isNull);
      expect(slots[1]!.lane, 0);
    });
  });

  // ---------------------------------------------------------------------
  // 反馈 EUvw-RjUE4：波形对轴视图只显示到约 20:17，24 分钟的一集后面拉不过去——视图
  // 沿用了自动对轴的 20 分钟探测上界。现在时间窗 = 片长全程，包络按段懒抽：点开只抽
  // 播放头所在段，滚到片尾才抽末段。
  // ---------------------------------------------------------------------
  group('EUvw-RjUE4: full-duration window with lazy segments', () {
    const int duration = 24 * 60 * 1000;

    Widget fullHost(SubtitleWaveformSegmentLoader loader) => MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 400,
            child: SubtitleWaveformAlignPanel(
              initialDelayMs: 0,
              cues: <AudioCue>[
                _cue(1000, 2000, text: 'first'),
                _cue(23 * 60000, 23 * 60000 + 1500, text: 'last'),
              ],
              durationMs: duration,
              loadWaveformSegment: loader,
            ),
          ),
        ),
      ),
    );

    ScrollController hscroll(WidgetTester tester) => tester
        .widget<SingleChildScrollView>(
          find.descendant(
            of: find.byKey(_hscrollKey),
            matching: find.byType(SingleChildScrollView),
          ),
        )
        .controller!;

    testWidgets(
      'window end = full duration; open loads only the anchor segment',
      (WidgetTester tester) async {
        final List<(int, int)> requested = <(int, int)>[];
        await tester.pumpWidget(
          fullHost((int start, int end) async {
            requested.add((start, end));
            return <double>[-60, -20, -40, -10];
          }),
        );
        await tester.pumpAndSettle();
        await _openZoom(tester);

        expect(_zoomPainter(tester).windowEndMs, duration);
        expect(
          _zoomPainter(tester).windowEndMs,
          greaterThan(kSubtitleAutoAlignProbeLimitMs),
        );
        // 视口在片头：只抽第 0 段，不会一打开就把整集抽下来。
        expect(requested, <(int, int)>[(0, kSubtitleWaveformSegmentMs)]);
      },
    );

    testWidgets(
      'scrolling to the end loads the last segment (with loading state)',
      (WidgetTester tester) async {
        final List<int> requestedStarts = <int>[];
        final Completer<List<double>> lastGate = Completer<List<double>>();
        const int lastStart = 22 * 60 * 1000;
        await tester.pumpWidget(
          fullHost((int start, int end) {
            requestedStarts.add(start);
            if (start == lastStart) return lastGate.future;
            return Future<List<double>>.value(<double>[-60, -20, -40, -10]);
          }),
        );
        await tester.pumpAndSettle();
        await _openZoom(tester);
        expect(requestedStarts, <int>[0]);

        final ScrollController controller = hscroll(tester);
        controller.jumpTo(controller.position.maxScrollExtent);
        await tester.pump(); // 重建：帧末按新视口请求段
        await tester.pump(); // 段进入 loading，遮罩上墙

        // 滚到片尾才抽末段 [22:00, 24:00)，中间各段一段都没抽。
        expect(requestedStarts, <int>[0, lastStart]);
        const Key loadingKey = ValueKey<String>(
          'subtitle-waveform-segment-loading-11',
        );
        expect(find.byKey(loadingKey), findsOneWidget);
        expect(
          find.text(t.video_subtitle_waveform_segment_loading),
          findsOneWidget,
        );

        lastGate.complete(<double>[-60, -10, -30, -5]);
        await tester.pumpAndSettle();
        expect(find.byKey(loadingKey), findsNothing);
        expect(requestedStarts, <int>[0, lastStart]);
      },
    );
  });

  test(
    'waveformViewportRangeMs maps scroll position to a padded time range',
    () {
      // 整条 24 分钟铺在 144000px 上（0.1px/ms，1px = 10ms），视口 600px 在最右端。
      const int windowEnd = 24 * 60 * 1000;
      const double content = 144000;
      final ({int startMs, int endMs}) atEnd = waveformViewportRangeMs(
        scrollOffset: content - 600,
        viewportWidth: 600,
        contentWidth: content,
        windowEndMs: windowEnd,
      );
      expect(atEnd.endMs, windowEnd);
      // 视口 600px = 6000ms，左边再放半个视口宽（300px = 3000ms）的预取余量。
      expect(atEnd.startMs, windowEnd - 6000 - 3000);
      final ({int startMs, int endMs}) atStart = waveformViewportRangeMs(
        scrollOffset: 0,
        viewportWidth: 600,
        contentWidth: content,
        windowEndMs: windowEnd,
      );
      expect(atStart.startMs, 0);
      expect(atStart.endMs, 9000);
    },
  );

  // ---------------------------------------------------------------------
  // 字幕波形对轴全平台化：放大视图在手机竖屏 / 横屏（看视频的常态）逻辑尺寸下完整
  // 可用——不溢出、调轴控件与关闭按钮都在树里。此前移动端根本拿不到波形、从未打开过
  // 这个弹窗，布局只在桌面尺寸下被验证过。
  // ---------------------------------------------------------------------
  for (final Size size in const <Size>[Size(360, 640), Size(800, 360)]) {
    testWidgets('zoom view lays out without overflow at phone size $size', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SubtitleWaveformZoomView(
              segments: SubtitleWaveformSegments(
                durationMs: 60000,
                loadSegment: (int start, int end) async =>
                    List<double>.generate(
                      3000,
                      (int i) => i.isEven ? -60.0 : -12.0,
                    ),
              ),
              cues: <AudioCue>[
                for (int s = 0; s < 60; s++)
                  _cue(s * 1000, s * 1000 + 800, text: 'S$s'),
              ],
              initialDelayMs: 0,
              onCommitDelay: (int _) async {},
              onAutoAlign: () async => null,
              onSnapDelayToCue: ({required bool next}) => null,
              onPlayCue: (int _) async {},
              isPlaying: () => false,
              onTogglePlayPause: () async {},
              onSeek: (int _) async {},
              currentPositionMs: () => 0,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byIcon(FushiIcons.close), findsOneWidget);
      expect(find.byType(CupertinoTextField), findsWidgets);
    });
  }
}
