import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/audiobook/audiobook_bridge.dart'
    show TtuTocEntry;
import 'package:fushi/src/media/audiobook/audiobook_controller.dart';
import 'package:fushi/src/media/audiobook/tts/studio/audiobook_studio_availability.dart';
import 'package:fushi/src/reader/reader_audiobook_panel.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/misc/jump_history.dart' show JumpSource;
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart' show BookFormat;
import 'package:material_ui/material_ui.dart';

import '../helpers/source_guard.dart';

/// 模拟只合成了第 0、1 章的有声书控制器（第 2 章没有 cue）。
class _PartialAudiobookController extends AudiobookPlayerController {
  _PartialAudiobookController() {
    setAllBookCues(<AudioCue>[
      for (int i = 0; i < 4; i++)
        AudioCue()
          ..bookKey = 'novel-1'
          ..chapterHref = 'ch-${i ~/ 2}.xhtml'
          ..sentenceIndex = i
          ..textFragmentId = SubtitleRematchCodec.encodeHit(
            sectionIndex: i ~/ 2,
            normCharStart: (i % 2) * 10,
            normCharEnd: (i % 2) * 10 + 10,
          )
          ..text = 'Sentence $i'
          ..audioFileIndex = 0
          ..startMs = i * 1000
          ..endMs = (i + 1) * 1000,
    ]);
  }

  @override
  BestKnownPositionMs get globalPosition => const BestKnownPositionMs(0);

  @override
  AudioCue? get currentCue => allBookCuesSnapshot.first;

  @override
  Future<void> seekGlobalMs(
    int globalMs, {
    JumpSource jumpSource = JumpSource.progressBar,
    bool automatic = false,
  }) async {}

  @override
  Future<void> skipToCue(
    AudioCue cue, {
    bool callerPositionsReader = false,
    bool revealReader = false,
    JumpSource jumpSource = JumpSource.cue,
    bool automatic = false,
  }) async {}
}

/// #6286（Feedback: aHXqoGWiZ7）：用 TTS 工作室只合成几章有声书后，书挂上了那份
/// 不完整的有声书：
/// 1. 未合成章节必须还能直接切回 TTS 实时朗读（从当前位置朗读），同时保留工作室续合成入口；
/// 2. 已合成章节照常通过原盘/合成有声书播放；
/// 3. 停止实时 TTS 朗读（或启动失败）时，若本书存在已合成/录制有声书，自动恢复挂接（暂停态），
///    不把已合成章节弄丢。
void main() {
  setUpAll(() => LocaleSettings.setLocale(AppLocale.zhCn));

  const List<TtuTocEntry> toc = <TtuTocEntry>[
    TtuTocEntry(index: 0, label: '第一章'),
    TtuTocEntry(index: 1, label: '第二章'),
    TtuTocEntry(index: 2, label: '第三章（未合成）'),
  ];

  Future<void> openPanel(
    WidgetTester tester, {
    required AudiobookPlayerController controller,
    required int currentSection,
    VoidCallback? onStartTts,
    VoidCallback? onOpenStudio,
  }) async {
    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildFushiThemeData(
          scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
          textTheme: Typography.material2021().black,
          glass: FushiGlassMaterial.off,
          glassDesign: false,
          eink: false,
        ),
        home: Builder(
          builder: (BuildContext context) => Scaffold(
            body: Center(
              child: TextButton(
                key: const ValueKey<String>('open_panel'),
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => Scaffold(
                      body: SizedBox(
                        width: 420,
                        height: 900,
                        child: ReaderAudiobookPanel(
                          controller: controller,
                          toc: toc,
                          currentSection: currentSection,
                          onJumpSection: (_, __) async {},
                          title: 'Partial TTS Novel',
                          chapterLabel: toc[currentSection].label,
                          coverPath: null,
                          onStartTts: onStartTts,
                          onOpenAudiobookStudio: onOpenStudio,
                        ),
                      ),
                    ),
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey<String>('open_panel')));
    await tester.pumpAndSettle();
  }

  test('只合成几章的配对 TTS 有声书仍允许进入有声书工作室续合成', () {
    expect(
      audiobookStudioAvailable(
        format: BookFormat.epub,
        listeningEnabled: true,
        bookKey: 'novel-1',
        subtitleBookUid: 'srtbook_epub_novel-1',
      ),
      isTrue,
    );
  });

  testWidgets('未合成章节：有声书面板直接露出「从当前位置朗读」与「制作有声书」快捷芯片，点击收起面板并触发', (
    WidgetTester tester,
  ) async {
    final _PartialAudiobookController controller =
        _PartialAudiobookController();
    addTearDown(controller.dispose);
    int startedTts = 0;
    int openedStudio = 0;

    await openPanel(
      tester,
      controller: controller,
      currentSection: 2,
      onStartTts: () => startedTts++,
      onOpenStudio: () => openedStudio++,
    );

    final Finder ttsChip = find.byKey(
      const ValueKey<String>('fushi_audiobook_panel_unsynthesized_tts_chip'),
    );
    final Finder studioChip = find.byKey(
      const ValueKey<String>('fushi_audiobook_panel_unsynthesized_studio_chip'),
    );
    expect(ttsChip, findsOneWidget);
    expect(studioChip, findsOneWidget);

    await tester.tap(ttsChip);
    await tester.pumpAndSettle();
    expect(startedTts, 1);
    expect(openedStudio, 0);
    expect(find.byType(ReaderAudiobookPanel), findsNothing);
  });

  testWidgets('已合成章节：不显示未合成快捷芯片，但展开「音频与字幕」仍提供「从当前位置朗读」与「制作有声书」', (
    WidgetTester tester,
  ) async {
    final _PartialAudiobookController controller =
        _PartialAudiobookController();
    addTearDown(controller.dispose);
    int startedTts = 0;
    int openedStudio = 0;

    await openPanel(
      tester,
      controller: controller,
      currentSection: 0,
      onStartTts: () => startedTts++,
      onOpenStudio: () => openedStudio++,
    );

    expect(
      find.byKey(
        const ValueKey<String>('fushi_audiobook_panel_unsynthesized_tts_chip'),
      ),
      findsNothing,
      reason: '当前章节已有合成音频时正常播放，不额外堆叠未合成提示芯片',
    );

    await tester.tap(
      find.byKey(const ValueKey<String>('fushi_audiobook_source_toggle')),
    );
    await tester.pumpAndSettle();

    final Finder ttsAction = find.byKey(
      const ValueKey<String>('fushi_audiobook_panel_tts_start'),
    );
    final Finder studioAction = find.byKey(
      const ValueKey<String>('fushi_audiobook_panel_studio'),
    );
    expect(ttsAction, findsOneWidget);
    expect(studioAction, findsOneWidget);

    await tester.tap(ttsAction);
    await tester.pumpAndSettle();
    expect(startedTts, 1);
    expect(openedStudio, 0);
  });

  test('ReaderAudiobookPanel 提供从当前位置开始 TTS 朗读入口及未合成章节快捷切换', () {
    final String panelSrc = compactCode(
      maskComments(
        File('lib/src/reader/reader_audiobook_panel.dart').readAsStringSync(),
      ),
    );
    expect(
      panelSrc,
      contains('this.onStartTts,'),
      reason: '挂着部分合成有声书时，面板必须暴露 onStartTts 入口以切回 TTS 朗读',
    );
    expect(panelSrc, contains("'tts_start'"), reason: '底部来源操作必须包含「从当前位置朗读」');
    expect(
      panelSrc,
      contains('fushi_audiobook_panel_unsynthesized_tts_chip'),
      reason: '当前章节没有合成音频时，面板头部应直接露出切回 TTS 朗读的快捷入口',
    );

    final String sheetSrc = compactCode(
      maskComments(
        File(
          'lib/src/media/audiobook/reader_quick_settings_sheet.dart',
        ).readAsStringSync(),
      ),
    );
    expect(sheetSrc, contains('onStartTts:widget.onStartTts'));
  });

  test('阅读器挂接非 TTS 有声书时透传 onStartTts，且起停 TTS 正确初始化声音并恢复原书有声书', () {
    final String chromeSrc = compactCode(
      maskComments(
        File(
          'lib/src/pages/implementations/reader_fushi/chrome.part.dart',
        ).readAsStringSync(),
      ),
    );
    expect(
      chromeSrc,
      contains('onStartTts:_canStartTtsReading&&_ttsReadAlong==null'),
      reason: '已挂部分合成有声书（_ttsReadAlong == null）时仍须把 onStartTts 透传进有声书面板',
    );

    final String ttsSrc = File(
      'lib/src/pages/implementations/reader_fushi/tts.part.dart',
    ).readAsStringSync();
    final String startBody = compactCode(
      maskComments(methodBody(ttsSrc, 'Future<void> _startTtsReading(')),
    );
    expect(
      startBody,
      contains('seedBuiltinVoiceIfUnset()'),
      reason: '从有声书面板直接起 TTS 朗读时（不经 _openListenEntry），同样需要兜底内置声音',
    );

    final String stopBody = compactCode(
      maskComments(methodBody(ttsSrc, 'Future<void> _stopTtsReading(')),
    );
    expect(
      stopBody,
      contains('_resolveAudioSlot()'),
      reason: '停止 TTS 实时朗读后必须重新解析并挂回本书已有的合成有声书（暂停态），保证已合成章节照常可播',
    );
  });
}
