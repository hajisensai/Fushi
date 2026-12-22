import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_coverage.dart';
import 'package:fushi_engine/tts/render/tts_render_queue.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_workbench_page.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart'
    show FushiGlassMaterial;
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_script.dart';
import 'package:fushi_engine/tts/render/tts_cast.dart';
import 'package:material_ui/material_ui.dart';

// 2026-11-20 反馈 #4：有声漫画工作台复用「制作有声书」的步骤外壳（左边步骤栏 +
// 底部主按钮），原菜单那排有声按钮拆进四步。

const String _p = MangaAudioWorkbenchView.keyPrefix;

const MangaAudioWorkbenchSnapshot _midway = MangaAudioWorkbenchSnapshot(
  pageCount: 180,
  ocrPages: 160,
  blockCount: 900,
  annotatedPages: 40,
  lineCount: 128,
  speakerCount: 6,
  assignedSpeakers: 4,
  preview: <MangaAudioWorkbenchLine>[
    (speaker: 'そよ', text: '雨、やまないね'),
    (speaker: '爱音', text: '傘、持ってる？'),
  ],
);

Future<List<String>> _pump(
  WidgetTester tester, {
  required Size size,
  MangaAudioWorkbenchSnapshot snapshot = _midway,
  MangaAudioWorkbenchStep selected = MangaAudioWorkbenchStep.recognize,
  bool glass = false,
  TtsRenderJob? job,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final List<String> calls = <String>[];
  MangaAudioWorkbenchStep step = selected;
  await tester.pumpWidget(
    MaterialApp(
      theme: buildFushiThemeData(
        scheme: ColorScheme.fromSeed(seedColor: Colors.indigo),
        textTheme: Typography.material2021().black,
        glass: glass ? FushiGlassMaterial.premium : FushiGlassMaterial.off,
        glassDesign: glass,
      ),
      home: FushiGlassScope(
        child: Scaffold(
          body: StatefulBuilder(
            builder: (BuildContext context, StateSetter setState) =>
                MangaAudioWorkbenchView(
                  snapshot: snapshot,
                  job: job,
                  voiceLabel: (String? v) =>
                      v == 'irodori' ? '本机 Irodori' : '—',
                  onOpenReviewPage: (int page) => calls.add('review:$page'),
                  selected: step,
                  onSelect: (MangaAudioWorkbenchStep s) {
                    calls.add('select:${s.name}');
                    setState(() => step = s);
                  },
                  onRecognize: () => calls.add('recognize'),
                  onOpenScript: () => calls.add('script'),
                  onOpenStudio: () => calls.add('studio'),
                  onImport: () => calls.add('import'),
                  onOpenAudiobookSource: () => calls.add('source'),
                  onOpenDramaTrack: () => calls.add('drama'),
                  onExportPackage: () => calls.add('export-package'),
                  onImportPackage: () => calls.add('import-package'),
                ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return calls;
}

bool _focusInside(Finder finder) {
  final BuildContext? focused = FocusManager.instance.primaryFocus?.context;
  if (focused == null) return false;
  final Element target = finder.evaluate().single;
  bool inside = identical(focused, target);
  (focused as Element).visitAncestorElements((Element e) {
    if (identical(e, target)) inside = true;
    return !inside;
  });
  return inside;
}

void main() {
  setUp(() => LocaleSettings.setLocale(AppLocale.zhCn));

  for (final bool glass in <bool>[false, true]) {
    testWidgets('宽屏（${glass ? 'Apple' : 'MD3'}）：步骤栏四步 + 副行 + 侧栏底部主按钮', (
      WidgetTester tester,
    ) async {
      final List<String> calls = await _pump(
        tester,
        size: const Size(1280, 800),
        glass: glass,
      );
      expect(find.byKey(const ValueKey<String>('$_p-sidebar')), findsOneWidget);
      for (final MangaAudioWorkbenchStep s in MangaAudioWorkbenchStep.values) {
        expect(
          find.byKey(ValueKey<String>('$_p-step-${s.name}')),
          findsOneWidget,
        );
      }
      expect(find.text('1. 识别台词'), findsOneWidget);
      expect(find.text('已识别 160/180 页 · 900 个气泡'), findsWidgets);
      expect(find.text('6 个角色 · 已指派 4'), findsOneWidget);
      final Finder primary = find.byKey(const ValueKey<String>('$_p-primary'));
      expect(primary, findsOneWidget);
      await tester.tap(primary);
      await tester.pumpAndSettle();
      expect(calls, <String>['recognize']);

      // 第 2 步：主按钮打开演出稿，正文列出演出稿开头几句。
      await tester.tap(find.byKey(const ValueKey<String>('$_p-step-script')));
      await tester.pumpAndSettle();
      expect(find.text('雨、やまないね'), findsOneWidget);
      await tester.tap(primary);
      await tester.pumpAndSettle();
      expect(calls.last, 'script');

      // 第 4 步：导入成品 / 有声书音源 / 广播剧三种来源。
      await tester.tap(find.byKey(const ValueKey<String>('$_p-step-render')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey<String>('$_p-import')));
      await tester.pumpAndSettle();
      expect(calls.last, 'import');

      // 有声漫画包：导出（本卷有演出稿就能导）/ 导入。
      expect(find.byKey(const ValueKey<String>('$_p-package')), findsOneWidget);
      for (final String id in <String>['export-package', 'import-package']) {
        final Finder row = find.byKey(ValueKey<String>('$_p-$id'));
        await tester.ensureVisible(row);
        await tester.pumpAndSettle();
        await tester.tap(row);
        await tester.pumpAndSettle();
        expect(calls.last, id);
      }
    });
  }

  testWidgets('窄屏：顶部步骤选择片 + 底部固定条放主按钮', (WidgetTester tester) async {
    await _pump(tester, size: const Size(400, 800));
    expect(find.byKey(const ValueKey<String>('$_p-step-tabs')), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('$_p-bottom-bar')),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey<String>('$_p-bottom-bar')),
        matching: find.byKey(const ValueKey<String>('$_p-primary')),
      ),
      findsOneWidget,
    );
  });

  testWidgets('Tab 与方向键能把焦点走到第 1 步，Enter 选中', (WidgetTester tester) async {
    final List<String> calls = await _pump(
      tester,
      size: const Size(1280, 800),
      selected: MangaAudioWorkbenchStep.voices,
    );
    final Finder step1 = find.byKey(
      const ValueKey<String>('$_p-step-recognize'),
    );
    int presses = 0;
    while (!_focusInside(step1) && presses < 12) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      presses++;
    }
    expect(_focusInside(step1), isTrue, reason: 'Tab $presses 次仍没到第 1 步');
    // 方向键在步骤之间走：下到第 2 步再上回第 1 步。
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(
      _focusInside(find.byKey(const ValueKey<String>('$_p-step-script'))),
      isTrue,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    expect(_focusInside(step1), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(calls, contains('select:recognize'));
  });

  testWidgets('在线章节：顶部说明不能做，主按钮不可点', (WidgetTester tester) async {
    await _pump(
      tester,
      size: const Size(1280, 800),
      snapshot: const MangaAudioWorkbenchSnapshot(unsupportedReason: '暂不支持'),
    );
    expect(
      find.byKey(const ValueKey<String>('$_p-unsupported')),
      findsOneWidget,
    );
    final Finder button = find.descendant(
      of: find.byKey(const ValueKey<String>('$_p-primary')),
      matching: find.byWidgetPredicate((Widget w) => w is ButtonStyleButton),
    );
    expect(tester.widget<ButtonStyleButton>(button.first).enabled, isFalse);
  });

  testWidgets('生成一步：有字却没进演出稿的页给出提示，步骤标成要注意', (WidgetTester tester) async {
    await _pump(
      tester,
      size: const Size(1280, 800),
      snapshot: const MangaAudioWorkbenchSnapshot(
        pageCount: 182,
        ocrPages: 171,
        annotatedPages: 50,
        unscriptedPages: 121,
        lineCount: 128,
      ),
      selected: MangaAudioWorkbenchStep.render,
    );
    expect(
      find.byKey(const ValueKey<String>('$_p-notice-render')),
      findsOneWidget,
    );
    expect(find.text('121 页有文字但没有演出稿，生成后这些页不会念'), findsOneWidget);
    expect(find.textContaining('121 页没有演出稿'), findsWidgets);
  });

  group('mangaAudioWorkbenchSnapshotOf', () {
    MokuroBlock bubble(String text) => MokuroBlock(
      rectangle: MokuroRect.fromLTRB(10, 10, 50, 200),
      isVertical: true,
      fontSize: 30,
      zIndex: 0,
      lines: <String>[text],
    );
    final MokuroPayload payload = MokuroPayload(
      images: <MokuroImage>[
        for (final String text in <String>['おはよう', 'ドーン', 'またね'])
          MokuroImage(
            url: '$text.jpg',
            size: MokuroSize(100, 200),
            blocks: <MokuroBlock>[bubble(text)],
          ),
      ],
    );

    test('没进句子的台词块按内容语言认：英文卷的漏念照样报', () {
      final MokuroPayload english = MokuroPayload(
        images: <MokuroImage>[
          MokuroImage(
            url: '1.jpg',
            size: MokuroSize(100, 200),
            blocks: <MokuroBlock>[bubble('WAIT FOR ME!')],
          ),
        ],
      );
      int speechBlocks(String? language) => mangaAudioWorkbenchSnapshotOf(
        english,
        MangaAudioScript(annotatedPages: <int>{0}),
        language: language,
        speakers: const <String>[],
        stale: false,
        hasAudio: false,
      ).coverage.speechBlocks;
      expect(speechBlocks('en'), 1);
      expect(speechBlocks(null), 1);
      expect(speechBlocks('ja'), 0);
    });

    test('没进稿的页数用同一份判据；演出稿过期时不报', () {
      MangaAudioScript script() => MangaAudioScript(
        annotatedPages: <int>{1},
        lines: <MangaScriptLine>[
          MangaScriptLine(
            page: 1,
            blocks: const <int>[0],
            speaker: kTtsUnknown,
            kind: CastLineKind.spoken,
          ),
        ],
      );
      expect(
        mangaAudioWorkbenchSnapshotOf(
          payload,
          script(),
          language: null,
          speakers: const <String>[],
          stale: false,
          hasAudio: false,
        ).unscriptedPages,
        2,
      );
      expect(
        mangaAudioWorkbenchSnapshotOf(
          payload,
          script(),
          language: null,
          speakers: const <String>[],
          stale: true,
          hasAudio: false,
        ).unscriptedPages,
        0,
      );
    });
  });

  // 真实事故：本机 Irodori 起不来，整卷 1300 句里 730 句成了静音占位，任务却显示完成；
  // 另有 48 个台词气泡在已标注的页上没进任何一句，从来不会念，也没有任何提示。
  const MangaAudioWorkbenchSnapshot gaps = MangaAudioWorkbenchSnapshot(
    pageCount: 10,
    ocrPages: 10,
    annotatedPages: 10,
    lineCount: 40,
    renderedLines: 37,
    silentLines: 3,
    silentCauses: <TtsUnvoicedCause>[
      TtsUnvoicedCause(voice: 'irodori', code: 'tts_serverError', lines: 3),
    ],
    hasAudio: true,
    coverage: MangaScriptCoverage(<MangaUncoveredPage>[
      MangaUncoveredPage(
        page: 4,
        blocks: <MangaUncoveredBlock>[
          MangaUncoveredBlock(
            page: 4,
            block: 1,
            text: '待って！',
            kind: MangaUncoveredKind.speech,
          ),
          MangaUncoveredBlock(
            page: 4,
            block: 2,
            text: '12',
            kind: MangaUncoveredKind.digits,
          ),
        ],
      ),
      MangaUncoveredPage(
        page: 6,
        blocks: <MangaUncoveredBlock>[
          MangaUncoveredBlock(
            page: 6,
            block: 0,
            text: '……',
            kind: MangaUncoveredKind.symbols,
          ),
        ],
      ),
    ]),
  );

  for (final bool glass in <bool>[false, true]) {
    testWidgets('演出稿一步（${glass ? 'Apple' : 'MD3'}）：列出没进稿的台词块所在的页，点开复核停在那页', (
      WidgetTester tester,
    ) async {
      final List<String> calls = await _pump(
        tester,
        size: const Size(1280, 900),
        snapshot: gaps,
        selected: MangaAudioWorkbenchStep.script,
        glass: glass,
      );
      expect(
        find.byKey(const ValueKey<String>('$_p-uncovered')),
        findsOneWidget,
      );
      expect(find.text('1 个像台词的文字块没进任何一句'), findsWidgets);
      expect(find.text('第 5 页：1 块'), findsOneWidget);
      expect(find.text('「待って！」'), findsOneWidget);
      // 只有杂讯的页不单列，杂讯只给个数。
      expect(
        find.byKey(const ValueKey<String>('$_p-uncovered-page-6')),
        findsNothing,
      );
      expect(find.text('另有 2 块像杂讯（页码、符号、拟声碎片）'), findsOneWidget);
      final Finder row = find.byKey(
        const ValueKey<String>('$_p-uncovered-page-4'),
      );
      await tester.ensureVisible(row);
      await tester.pumpAndSettle();
      await tester.tap(row);
      await tester.pumpAndSettle();
      expect(calls.last, 'review:4');
    });
  }

  testWidgets('生成一步：成品里的静音占位与按声音的来由，给打开制作台去补回', (WidgetTester tester) async {
    final List<String> calls = await _pump(
      tester,
      size: const Size(1280, 900),
      snapshot: gaps,
      selected: MangaAudioWorkbenchStep.render,
    );
    expect(find.text('有声版已就绪 · 3 句静音'), findsWidgets);
    final Finder notice = find.byKey(const ValueKey<String>('$_p-silent'));
    expect(notice, findsOneWidget);
    expect(
      find.descendant(
        of: notice,
        matching: find.textContaining('本机 Irodori：3 句'),
      ),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey<String>('$_p-silent-open')));
    await tester.pumpAndSettle();
    expect(calls.last, 'studio');
  });

  testWidgets('生成一步：上次因某个声音一直失败而停下，说清停下与原因、旧音频保留', (WidgetTester tester) async {
    await _pump(
      tester,
      size: const Size(1280, 900),
      snapshot: const MangaAudioWorkbenchSnapshot(
        ocrPages: 10,
        annotatedPages: 10,
        lineCount: 40,
        hasAudio: true,
      ),
      selected: MangaAudioWorkbenchStep.render,
      job: TtsRenderJob(
        id: 'j',
        bookKey: 'k',
        title: '第1巻',
        presetId: 'v',
        sections: const <int>[],
        verify: false,
        createdAt: 1,
        updatedAt: 1,
        kind: TtsRenderJobKind.manga,
        status: TtsRenderJobStatus.failed,
        error: 'voice_failing',
        errorDetail: 'irodori',
        unvoicedCauses: const <TtsUnvoicedCause>[
          TtsUnvoicedCause(
            voice: 'irodori',
            code: 'tts_serverError',
            lines: 12,
          ),
        ],
      ),
    );
    final Finder notice = find.byKey(
      const ValueKey<String>('$_p-render-failed'),
    );
    expect(notice, findsOneWidget);
    expect(
      find.descendant(of: notice, matching: find.textContaining('原有音频保留')),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: notice,
        matching: find.textContaining('本机 Irodori：12 句'),
      ),
      findsOneWidget,
    );
  });

  group('菜单副行 mangaAudioWorkbenchStatusText', () {
    test('没开始 / 做不了 → null（菜单显示「把漫画做成有声版」）', () {
      expect(
        mangaAudioWorkbenchStatusText(
          const MangaAudioWorkbenchSnapshot(ocrPages: 10, pageCount: 10),
        ),
        isNull,
      );
      expect(
        mangaAudioWorkbenchStatusText(
          const MangaAudioWorkbenchSnapshot(unsupportedReason: 'x'),
        ),
        isNull,
      );
      expect(t.manga_audio_workbench_not_started, '把漫画做成有声版');
    });

    test('标注中 / 生成了一部分 / 已就绪', () {
      expect(mangaAudioWorkbenchStatusText(_midway), '已标注 40/160 页 · 128 句');
      expect(
        mangaAudioWorkbenchStatusText(
          const MangaAudioWorkbenchSnapshot(
            ocrPages: 10,
            annotatedPages: 10,
            lineCount: 128,
            renderedLines: 96,
          ),
        ),
        '128 句台词 · 已生成 96/128 句',
      );
      expect(
        mangaAudioWorkbenchStatusText(
          const MangaAudioWorkbenchSnapshot(lineCount: 128, hasAudio: true),
        ),
        '有声版已就绪 · 128 句台词',
      );
      expect(mangaAudioWorkbenchStatusText(gaps), '有声版已就绪 · 40 句台词 · 3 句静音');
    });

    test('有字却没进演出稿的页接在状态后面（生成前就看得到）', () {
      expect(
        mangaAudioWorkbenchStatusText(
          const MangaAudioWorkbenchSnapshot(
            ocrPages: 171,
            annotatedPages: 50,
            unscriptedPages: 121,
            lineCount: 128,
          ),
        ),
        '已标注 50/171 页 · 128 句 · 121 页没有演出稿',
      );
      expect(
        mangaAudioWorkbenchStatusText(
          const MangaAudioWorkbenchSnapshot(
            lineCount: 128,
            unscriptedPages: 3,
            hasAudio: true,
          ),
        ),
        '有声版已就绪 · 128 句台词 · 3 页没有演出稿',
      );
    });

    test('一进来停在第一个没做完的步骤', () {
      expect(
        const MangaAudioWorkbenchSnapshot().suggestedStep,
        MangaAudioWorkbenchStep.recognize,
      );
      expect(_midway.suggestedStep, MangaAudioWorkbenchStep.voices);
      expect(
        const MangaAudioWorkbenchSnapshot(
          ocrPages: 3,
          lineCount: 5,
          hasAudio: true,
        ).suggestedStep,
        MangaAudioWorkbenchStep.render,
      );
    });
  });
}
