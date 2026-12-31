import 'dart:async';

import 'package:flutter/rendering.dart' show RenderParagraph, SemanticsNode;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/audiobook/mining_sentence_draft.dart';
import 'package:fushi/src/media/range_playback.dart';
import 'package:fushi/src/mining/advanced_mining/advanced_mining_capabilities.dart';
import 'package:fushi/src/mining/advanced_mining/advanced_mining_dialog.dart';
import 'package:fushi/src/mining/advanced_mining/advanced_mining_layout.dart';
import 'package:fushi/src/mining/advanced_mining/advanced_mining_layout_editor.dart';
import 'package:fushi/src/mining/advanced_mining/advanced_mining_manga_panels.dart';
import 'package:fushi/src/mining/advanced_mining/advanced_mining_sections.dart'
    show AdvancedMiningPreviewButton, formatAdvancedMiningStepSize;
import 'package:fushi/src/mining/advanced_mining/manga_crop_selector.dart';
import 'package:fushi/src/reader/reader_desktop_chrome.dart'
    show readerSideSheetWidth;
import 'package:fushi/src/stats/study_cover_tracker.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi_anki/fushi_anki_core.dart';
import 'package:fushi_engine/mining/immersion_mining_request.dart'
    show VideoMiningImageMode;
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart'
    show GlassModalSheet;
import 'package:material_ui/material_ui.dart';

import '../../helpers/glass_unwrap.dart';
import 'advanced_mining_test_host.dart';

/// 「高级制卡」对话框的行为测试：分区按能力渲染、宽 / 窄两种布局、从原「调整上下文」
/// 对话框迁移过来的修复（BUG-2627 / 922 / 3211、取消还原快照、编辑锁）、确认产出
/// 的覆盖项，以及焦点驱动可达。
void main() {
  late FakeAdvancedMiningHost host;
  final GlobalKey<NavigatorState> navKey = GlobalKey<NavigatorState>();

  setUp(() => host = FakeAdvancedMiningHost());

  Future<void> open(
    WidgetTester tester,
    AdvancedMiningCapabilities caps, {
    Size size = const Size(1400, 900),
    List<NavigatorObserver> observers = const <NavigatorObserver>[],
    bool glass = false,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    // BUG-2627：失败提示走 FushiToast 的自绘 overlay，要经 navigatorKey 找 overlay。
    FushiToast.navigatorKey = navKey;
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navKey,
        navigatorObservers: observers,
        theme: ThemeData(
          extensions: <ThemeExtension<dynamic>>[
            FushiGlassTheme(FushiGlassMaterial.off, glassDesign: glass),
          ],
        ),
        home: Scaffold(
          body: Builder(
            builder: (BuildContext ctx) => Center(
              child: TextButton(
                onPressed: () => unawaited(
                  showAdvancedMiningDialog(context: ctx, capabilities: caps),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  String confirmLabel([String deck = '日语::挖矿']) =>
      t.popup_advanced_mining_confirm_to_deck(deck: deck);

  Future<void> confirm(WidgetTester tester, [String? label]) async {
    await tester.tap(find.text(label ?? confirmLabel()));
    await tester.pumpAndSettle();
  }

  Finder chevrons() => find.byIcon(FushiIcons.chevronRight);

  group('分区按能力渲染', () {
    testWidgets('只有卡组：不渲染句子 / 音频 / 图片', (WidgetTester tester) async {
      await open(tester, host.capabilities(deck: host.deck()));
      expect(find.text(t.popup_advanced_mining_title), findsOneWidget);
      expect(find.text(t.popup_advanced_mining_deck_section), findsOneWidget);
      expect(find.text(t.popup_advanced_mining_sentence_section), findsNothing);
      expect(find.text(t.popup_advanced_mining_audio_section), findsNothing);
      expect(find.text(t.popup_advanced_mining_image_section), findsNothing);
      expect(find.text(confirmLabel()), findsOneWidget);
    });

    testWidgets('没有卡组分区：主按钮退回「确认制卡」', (WidgetTester tester) async {
      await open(tester, host.capabilities(sentence: host.sentence()));
      expect(find.text(t.popup_ctx_confirm), findsOneWidget);
      expect(find.text(t.popup_advanced_mining_deck_section), findsNothing);
    });

    testWidgets('卡组列表为空：只显示默认名 + 连 Anki 提示', (WidgetTester tester) async {
      await open(
        tester,
        host.capabilities(deck: host.deck(decks: const <String>[])),
      );
      expect(find.text('日语::挖矿'), findsOneWidget);
      expect(
        find.text(t.popup_advanced_mining_deck_unavailable),
        findsOneWidget,
      );
      expect(find.text(t.popup_advanced_mining_deck_set_default), findsNothing);
    });

    testWidgets('describe 为 null：显示无音频、不给微调', (WidgetTester tester) async {
      host.audioAvailable = false;
      await open(
        tester,
        host.capabilities(sentence: host.sentence(), audio: host.audio()),
      );
      expect(
        find.text(t.popup_advanced_mining_audio_unavailable),
        findsOneWidget,
      );
      expect(find.text('+0.25s'), findsNothing);
    });
  });

  group('宽屏双栏', () {
    testWidgets('句子在左、卡组 / 音频 / 图片在右，无折叠摘要行', (WidgetTester tester) async {
      await open(tester, host.videoPage());
      final double sentenceX = tester
          .getTopLeft(find.text(t.popup_advanced_mining_sentence_section))
          .dx;
      final double deckX = tester
          .getTopLeft(find.text(t.popup_advanced_mining_deck_section))
          .dx;
      expect(deckX, greaterThan(sentenceX + 300));
      expect(chevrons(), findsNothing);
      // 当前句 + 前后文 + 计数（3 句 · 3.0 s）
      expect(find.textContaining('諦め', findRichText: true), findsWidgets);
      expect(
        find.textContaining(t.popup_advanced_mining_sentence_count(count: 3)),
        findsOneWidget,
      );
      expect(find.text(t.popup_advanced_mining_reset), findsOneWidget);
    });

    testWidgets('句子音频区间条：拖起点，途中不问宿主、松手 describe 一次', (
      WidgetTester tester,
    ) async {
      await open(tester, host.videoPage());
      final Finder handle = find.byKey(
        const ValueKey<String>('advancedMiningRangeStart'),
      );
      expect(handle, findsOneWidget);
      // 句子音频可能排在对话框可视区以下：先滚进视口，指针才落得到把手上。
      await tester.ensureVisible(handle);
      await tester.pumpAndSettle();
      final int before = host.describeCalls.length;
      final TestGesture g = await tester.startGesture(tester.getCenter(handle));
      for (int i = 0; i < 6; i++) {
        await g.moveBy(const Offset(8, 0));
        await tester.pump();
      }
      expect(host.describeCalls.length, before, reason: '拖动途中只做乐观更新');
      await g.up();
      await tester.pumpAndSettle();
      expect(host.describeCalls.length, before + 1);
      expect(host.describeCalls.last[0], greaterThan(0));
      expect(host.describeCalls.last[1], 0);
    });

    testWidgets('漫画：左栏是裁切工作区，右栏有卡片预览', (WidgetTester tester) async {
      await open(tester, host.mangaPage());
      expect(find.byType(MangaCropSelector), findsOneWidget);
      expect(find.text(t.popup_advanced_mining_crop_preview), findsOneWidget);
      expect(find.text(t.popup_advanced_mining_crop_panel), findsOneWidget);
      expect(find.text(t.popup_advanced_mining_crop_no_model), findsNothing);
    });

    testWidgets('截屏识字截图（反馈 mOe5HjBtuG）：不提分镜，「整页」叫「整张截图」', (
      WidgetTester tester,
    ) async {
      await open(
        tester,
        host.capabilities(
          deck: host.deck(),
          manga: AdvancedMiningMangaImageSection(
            loadPage: () async => null,
            loadSuggestions: () async => const MangaCropSuggestions(
              pageIndex: 0,
              pageSize: Size(1200, 800),
              textRect: Rect.fromLTRB(0.08, 0.12, 0.58, 0.38),
              textAreaRect: Rect.fromLTRB(0.03, 0.05, 0.63, 0.45),
            ),
            panelModelAvailable: false,
            source: AdvancedMiningCropSource.screenshot,
          ),
        ),
      );
      expect(find.byType(MangaCropSelector), findsOneWidget);
      expect(find.text(t.popup_advanced_mining_crop_no_model), findsNothing);
      expect(find.text(t.popup_advanced_mining_crop_panel), findsNothing);
      expect(
        find.text(t.popup_advanced_mining_crop_legend_panels),
        findsNothing,
      );
      expect(find.text(t.popup_advanced_mining_crop_hint), findsNothing);
      expect(
        find.text(t.popup_advanced_mining_crop_hint_no_panels),
        findsOneWidget,
      );
      expect(
        find.text(t.popup_advanced_mining_crop_whole_screenshot),
        findsOneWidget,
      );
      expect(find.text(t.popup_advanced_mining_crop_whole_page), findsNothing);
      await confirm(tester);
      final MiningImageCrop crop = host.confirms.single.crop!;
      expect(crop.pageIndex, 0);
      expect(crop.left, closeTo(0.03, 1e-9));
    });

    testWidgets('漫画无模型：显示提示与下载入口，默认文字周围', (WidgetTester tester) async {
      await open(tester, host.mangaPage(modelAvailable: false));
      expect(find.text(t.popup_advanced_mining_crop_no_model), findsOneWidget);
      expect(find.textContaining('9.3 MB'), findsOneWidget);
      await confirm(tester);
      final MiningImageCrop crop = host.confirms.single.crop!;
      expect(crop.left, closeTo(0.55, 1e-9));
      expect(crop.pageIndex, 46);
    });
  });

  group('自定义布局（反馈 aZ99bm9R6K）', () {
    const AdvancedMiningPanelId deckId = AdvancedMiningPanelId.deck;
    const AdvancedMiningPanelId audioId = AdvancedMiningPanelId.sentenceAudio;
    const AdvancedMiningPanelId imageId = AdvancedMiningPanelId.image;
    final Set<AdvancedMiningPanelId> videoPresent = <AdvancedMiningPanelId>{
      deckId,
      audioId,
      imageId,
    };

    Offset topLeftOf(WidgetTester tester, String title) =>
        tester.getTopLeft(find.text(title));

    Future<void> openEditor(WidgetTester tester) async {
      await tester.tap(
        find.byKey(const ValueKey<String>('advanced-mining-layout-button')),
      );
      await tester.pumpAndSettle();
      expect(find.byType(AdvancedMiningLayoutEditor), findsOneWidget);
    }

    Future<void> closeEditor(WidgetTester tester) async {
      await tester.tap(find.text(t.popup_advanced_mining_crop_done).last);
      await tester.pumpAndSettle();
      expect(find.byType(AdvancedMiningLayoutEditor), findsNothing);
    }

    testWidgets('默认：句子音频在左栏、紧跟句子，卡组仍在右栏', (WidgetTester tester) async {
      await open(tester, host.videoPage());
      final Offset sentence = topLeftOf(
        tester,
        t.popup_advanced_mining_sentence_section,
      );
      final Offset audio = topLeftOf(
        tester,
        t.popup_advanced_mining_audio_section,
      );
      final Offset deck = topLeftOf(
        tester,
        t.popup_advanced_mining_deck_section,
      );
      expect(audio.dx, closeTo(sentence.dx, 1));
      expect(audio.dy, greaterThan(sentence.dy));
      expect(deck.dx, greaterThan(sentence.dx + 300));
    });

    testWidgets('记住的布局：句子音频放回右栏', (WidgetTester tester) async {
      host.layout = AdvancedMiningLayout.defaults.withColumn(
        audioId,
        AdvancedMiningColumn.right,
      );
      await open(tester, host.videoPage());
      final double sentenceX = topLeftOf(
        tester,
        t.popup_advanced_mining_sentence_section,
      ).dx;
      final double audioX = topLeftOf(
        tester,
        t.popup_advanced_mining_audio_section,
      ).dx;
      expect(audioX, greaterThan(sentenceX + 300));
    });

    testWidgets('隐藏卡组：不渲染卡组分区，照常进默认卡组、不带覆盖项', (WidgetTester tester) async {
      host.layout = AdvancedMiningLayout.defaults.withHidden(deckId, true);
      await open(tester, host.videoPage());
      expect(find.text(t.popup_advanced_mining_deck_section), findsNothing);
      await confirm(tester);
      expect(host.confirms.single.isEmpty, isTrue);
    });

    testWidgets('分区全摆到左栏：退回单栏摘要行，不留空右栏', (WidgetTester tester) async {
      host.layout = AdvancedMiningLayout.defaults
          .withColumn(deckId, AdvancedMiningColumn.left)
          .withColumn(imageId, AdvancedMiningColumn.left);
      await open(tester, host.videoPage());
      expect(chevrons(), findsNWidgets(3));
    });

    testWidgets('窄屏摘要行跟布局的顺序与显隐', (WidgetTester tester) async {
      host.layout = AdvancedMiningLayout.defaults
          .reorderAmong(videoPresent, 1, 0)
          .withHidden(imageId, true);
      await open(tester, host.videoPage(), size: const Size(800, 900));
      expect(chevrons(), findsNWidgets(2));
      expect(
        topLeftOf(tester, t.popup_advanced_mining_audio_section).dy,
        lessThan(topLeftOf(tester, t.popup_advanced_mining_deck_section).dy),
      );
    });

    testWidgets('编辑器：隐藏卡组即时生效并记住，恢复默认布局一键回去', (WidgetTester tester) async {
      await open(tester, host.videoPage());
      await openEditor(tester);
      await tester.tap(
        find.byKey(
          const ValueKey<String>('advanced-mining-layout-visibility-deck'),
        ),
      );
      await tester.pumpAndSettle();
      expect(host.setLayoutCalls.last.isHidden(deckId), isTrue);
      await closeEditor(tester);
      expect(find.text(t.popup_advanced_mining_deck_section), findsNothing);
      await openEditor(tester);
      await tester.tap(find.text(t.popup_advanced_mining_layout_reset));
      await tester.pumpAndSettle();
      expect(host.setLayoutCalls.last, AdvancedMiningLayout.defaults);
      await closeEditor(tester);
      expect(find.text(t.popup_advanced_mining_deck_section), findsOneWidget);
    });

    for (final bool glass in <bool>[false, true]) {
      testWidgets('编辑器：句子音频切到右栏即时换栏（${glass ? 'Apple' : 'MD3'}）', (
        WidgetTester tester,
      ) async {
        await open(tester, host.videoPage(), glass: glass);
        await openEditor(tester);
        await tester.tap(
          find.descendant(
            of: find.byKey(
              const ValueKey<String>(
                'advanced-mining-layout-column-sentenceAudio',
              ),
            ),
            matching: find.text(t.popup_advanced_mining_layout_right),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          host.setLayoutCalls.last.slotOf(audioId).column,
          AdvancedMiningColumn.right,
        );
        await closeEditor(tester);
        final double sentenceX = topLeftOf(
          tester,
          t.popup_advanced_mining_sentence_section,
        ).dx;
        final double audioX = topLeftOf(
          tester,
          t.popup_advanced_mining_audio_section,
        ).dx;
        expect(audioX, greaterThan(sentenceX + 300));
      });
    }

    testWidgets('编辑器：把手菜单「下移」重排（键盘 / 读屏路径）', (WidgetTester tester) async {
      await open(tester, host.videoPage());
      await openEditor(tester);
      await tester.tap(
        find.byKey(
          const ValueKey<String>('advanced-mining-layout-handle-deck'),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(t.move_down).last);
      await tester.pumpAndSettle();
      expect(
        host.setLayoutCalls.last.visible(videoPresent),
        <AdvancedMiningPanelId>[audioId, deckId, imageId],
      );
    });

    testWidgets('手机底部面板的编辑器不给栏位选择', (WidgetTester tester) async {
      await open(tester, host.videoPage(), size: const Size(390, 844));
      await openEditor(tester);
      expect(find.text(t.popup_advanced_mining_layout_right), findsNothing);
      expect(
        find.text(t.popup_advanced_mining_layout_hint_single),
        findsOneWidget,
      );
    });
  });

  group('BUG-3994：高级制卡属于阅读，盖在学习页上不停学习计时', () {
    for (final (String name, Size size) in <(String, Size)>[
      ('宽屏对话框', const Size(1400, 900)),
      ('手机底部面板', const Size(390, 844)),
    ]) {
      testWidgets(name, (WidgetTester tester) async {
        final StudyCoverTracker tracker = StudyCoverTracker();
        final List<bool> changes = <bool>[];
        late final StudyCoverWatch watch;
        watch = StudyCoverWatch(
          tracker: tracker,
          onChanged: () => changes.add(watch.covered),
        );
        addTearDown(watch.dispose);
        await open(
          tester,
          host.videoPage(),
          size: size,
          observers: <NavigatorObserver>[tracker],
        );
        expect(find.text(t.popup_advanced_mining_title), findsOneWidget);
        // 学习页 = 首页路由；高级制卡是压在它上面的唯一一条路由。
        expect(tracker.debugStack, hasLength(2));
        watch.attach(tracker.debugStack.first);
        expect(isStudyClockTransparent(tracker.debugStack.last), isTrue);
        expect(tracker.covers(tracker.debugStack.first), isFalse);
        expect(watch.covered, isFalse);
        expect(changes, isEmpty);
      });
    }
  });

  group('贴右面板（拍板台 1svmxWOCYT-preview：画面让到左边）', () {
    final Finder panel = find.byKey(
      const ValueKey<String>('fushi_reader_side_sheet'),
    );
    setUp(() => host.sidePanelOpen = false);

    testWidgets('宽屏贴右整高、单栏，打开期间通知页面让位，关闭归还', (WidgetTester tester) async {
      await open(tester, host.videoPage());
      expect(host.sidePanelOpen, isTrue);
      expect(
        tester.getRect(panel),
        Rect.fromLTWH(1400 - readerSideSheetWidth(1400), 0, 400, 900),
      );
      expect(chevrons(), findsNWidgets(3), reason: '与窄屏同一套折叠摘要行');
      expect(tester.takeException(), isNull);
      await tester.tap(find.text(t.popup_ctx_cancel));
      await tester.pumpAndSettle();
      expect(panel, findsNothing);
      expect(host.sidePanelOpen, isFalse);
      expect(host.closedCalls, 1);
    });

    testWidgets('点左边的画面不关面板、不丢编辑；Esc 照常取消并还原', (WidgetTester tester) async {
      await open(tester, host.videoPage());
      await tester.tap(find.text(t.popup_ctx_next_plus));
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(200, 450));
      await tester.pumpAndSettle();
      expect(panel, findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(panel, findsNothing);
      expect(host.setContextCalls.last, <int>[1, 1]);
      expect(host.sidePanelOpen, isFalse);
    });

    testWidgets('Enter 确认制卡，画面归还', (WidgetTester tester) async {
      await open(tester, host.videoPage());
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(host.confirms, hasLength(1));
      expect(panel, findsNothing);
      expect(host.sidePanelOpen, isFalse);
    });

    for (final (String name, Size size) in <(String, Size)>[
      ('窄窗', const Size(800, 600)),
      ('竖屏平板', const Size(900, 1200)),
      ('手机', const Size(390, 844)),
    ]) {
      testWidgets('$name：仍是原来的对话框 / 底部面板，不让画面', (WidgetTester tester) async {
        await open(tester, host.videoPage(), size: size);
        expect(panel, findsNothing);
        expect(host.sidePanelOpen, isFalse);
        expect(find.text(t.popup_advanced_mining_title), findsOneWidget);
      });
    }
  });

  group('窄屏', () {
    testWidgets('窄对话框：卡组 / 音频 / 图片折叠成摘要行，点开就地展开', (WidgetTester tester) async {
      await open(tester, host.videoPage(), size: const Size(800, 900));
      expect(chevrons(), findsNWidgets(3));
      expect(find.text('+0.25s'), findsNothing);
      expect(find.text('日语::挖矿'), findsOneWidget, reason: '卡组摘要');
      await tester.tap(find.text(t.popup_advanced_mining_audio_section));
      await tester.pumpAndSettle();
      expect(find.text('+0.25s'), findsNWidgets(2));
    });

    testWidgets('手机宽度走底部面板，主按钮通栏', (WidgetTester tester) async {
      await open(tester, host.videoPage(), size: const Size(390, 844));
      expect(find.byType(GlassModalSheet), findsOneWidget);
      expect(chevrons(), findsNWidgets(3));
      final double button = tester.getSize(find.text(confirmLabel())).width;
      expect(button, greaterThan(0));
      await tester.tap(find.text(t.popup_ctx_cancel));
      await tester.pumpAndSettle();
      expect(find.byType(GlassModalSheet), findsNothing);
      expect(host.closedCalls, 1);
    });

    testWidgets('手机漫画：图片行进入全屏框选，「完成」保留、× 放弃', (WidgetTester tester) async {
      await open(tester, host.mangaPage(), size: const Size(390, 844));
      expect(find.byType(MangaCropSelector), findsNothing);
      await tester.tap(find.text(t.popup_advanced_mining_image_section));
      await tester.pumpAndSettle();
      expect(find.byType(MangaCropSelector), findsOneWidget);
      expect(
        find.text(t.popup_advanced_mining_crop_page_title),
        findsOneWidget,
      );
      // BUG-3410：「完成」贴顶栏行尾（只隔页边距），不能被页面自带的尾部
      // Padding 挤到左边。2026-11-15 起顶栏是现行页头的一行（不装动作胶囊）。
      final Finder done = find.text(t.popup_advanced_mining_crop_done);
      final Rect doneButton = tester.getRect(
        find.ancestor(of: done, matching: find.byType(FushiFilledButton)),
      );
      final Rect bar = tester.getRect(
        find.ancestor(of: done, matching: find.byType(AppBar)),
      );
      expect(doneButton.right, lessThanOrEqualTo(bar.right));
      expect(bar.right - doneButton.right, lessThanOrEqualTo(24.5));
      await tester.tap(find.text(t.popup_advanced_mining_crop_whole_page).last);
      await tester.pumpAndSettle();
      await tester.tap(find.text(t.popup_advanced_mining_crop_done));
      await tester.pumpAndSettle();
      expect(find.byType(MangaCropSelector), findsNothing);
      expect(
        find.textContaining(t.popup_advanced_mining_crop_whole_page),
        findsOneWidget,
      );
      await confirm(tester);
      expect(host.confirms.single.crop!.isWholePage, isTrue);
    });

    for (final AppLocale locale in <AppLocale>[AppLocale.en, AppLocale.zhCn]) {
      // 截屏识字的截图模式「整页」叫「整张截图」（Whole screenshot），比漫画的
      // 「Whole page」长，是 360 宽下最容易被截断的那一段，两种模式都要过。
      for (final AdvancedMiningCropSource source
          in AdvancedMiningCropSource.values) {
        testWidgets('360 宽全屏框选：取景分段文字完整、不溢出（${locale.name} · ${source.name}）', (
          WidgetTester tester,
        ) async {
          LocaleSettings.setLocale(locale);
          addTearDown(() => LocaleSettings.setLocale(AppLocale.en));
          await open(
            tester,
            host.mangaPage(modelAvailable: false, source: source),
            size: const Size(360, 780),
          );
          // 图片摘要行在句子区下面，矮屏要先滚到可见再点。
          await tester.ensureVisible(
            find.text(t.popup_advanced_mining_image_section),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.text(t.popup_advanced_mining_image_section));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull, reason: '不许有 RenderFlex 溢出');
          final Finder bar = find.byType(MangaCropChoiceSegments);
          expect(bar, findsOneWidget);
          final bool screenshot = source == AdvancedMiningCropSource.screenshot;
          expect(
            find.descendant(
              of: bar,
              matching: find.text(
                screenshot
                    ? t.popup_advanced_mining_crop_whole_page
                    : t.popup_advanced_mining_crop_whole_screenshot,
              ),
            ),
            findsNothing,
          );
          for (final String label in <String>[
            if (screenshot)
              t.popup_advanced_mining_crop_whole_screenshot
            else
              t.popup_advanced_mining_crop_whole_page,
            t.popup_advanced_mining_crop_text_area,
            t.popup_advanced_mining_crop_custom,
            t.popup_advanced_mining_image_none,
          ]) {
            final Finder text = find.descendant(
              of: bar,
              matching: find.text(label),
            );
            expect(text, findsOneWidget, reason: '「$label」整段文字原样渲染');
            final RenderParagraph p = tester.renderObject<RenderParagraph>(
              text,
            );
            expect(p.didExceedMaxLines, isFalse, reason: '「$label」不得被截断');
            // FittedBox 缩小后，文字画出来的范围必须落在自己那一段里。
            final Rect drawn = tester.getRect(text);
            final Rect seg = tester.getRect(
              find
                  .ancestor(of: text, matching: find.byType(AnimatedContainer))
                  .first,
            );
            expect(drawn.left, greaterThanOrEqualTo(seg.left - 0.5));
            expect(drawn.right, lessThanOrEqualTo(seg.right + 0.5));
          }
          expect(
            find.descendant(of: bar, matching: find.textContaining('…')),
            findsNothing,
          );
        });
      }
    }

    testWidgets('BUG-922：矮窗里句子卡仍有真实高度（整块滚动，不塌）', (WidgetTester tester) async {
      host.prevCount = 3;
      host.nextCount = 3;
      await open(tester, host.videoPage(), size: const Size(700, 360));
      final Finder current = find.textContaining('諦め', findRichText: true);
      expect(current, findsWidgets);
      expect(tester.getSize(current.first).height, greaterThan(10));
      // 主按钮固定在底部、始终可点。
      expect(tester.getBottomLeft(find.text(confirmLabel())).dy, lessThan(360));
    });
  });

  group('确认产出覆盖项', () {
    testWidgets('未改动：覆盖项为空', (WidgetTester tester) async {
      await open(tester, host.videoPage());
      await confirm(tester);
      expect(host.confirms.single.isEmpty, isTrue);
      expect(host.closedCalls, 1);
    });

    testWidgets('不要音频：视频片段置灰 + 提示，确认带 omitAudio', (WidgetTester tester) async {
      await open(tester, host.videoPage());
      // 英文下音频与图片的「不要」同为 None；音频分区（默认左栏、句子卡下方）先建，
      // 先滚到可见再点。
      await tester.ensureVisible(
        find.text(t.popup_advanced_mining_audio_none).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(t.popup_advanced_mining_audio_none).first);
      await tester.pumpAndSettle();
      expect(
        find.text(t.popup_advanced_mining_image_clip_needs_audio),
        findsOneWidget,
      );
      final ChoiceChip clip = tester.widget<ChoiceChip>(
        glassUnwrap<ChoiceChip>(
          find.ancestor(
            of: find.text(t.popup_advanced_mining_image_mode_clip),
            matching: find.byWidgetPredicate((Widget w) => w is ChoiceChip),
          ),
        ),
      );
      expect(clip.onSelected, isNull);
      await confirm(tester);
      expect(host.confirms.single.omitAudio, isTrue);
    });

    testWidgets('网页视频：只有「跟随 / 不要」与图片方式，不画试听、不报无音频', (
      WidgetTester tester,
    ) async {
      await open(
        tester,
        host.capabilities(
          sentence: host.sentence(),
          audio: const AdvancedMiningAudioSection.keepOrOmit(),
          video: const AdvancedMiningVideoImageSection.modesOnly(
            modes: <VideoMiningImageMode>[VideoMiningImageMode.gif],
            defaultMode: VideoMiningImageMode.gif,
          ),
        ),
      );
      expect(
        find.text(t.popup_advanced_mining_audio_unavailable),
        findsNothing,
      );
      expect(find.byType(AdvancedMiningPreviewButton), findsNothing);
      for (final Finder none in <Finder>[
        find.text(t.popup_advanced_mining_audio_none).first,
        find.text(t.popup_advanced_mining_image_none).last,
      ]) {
        await tester.ensureVisible(none);
        await tester.pumpAndSettle();
        await tester.tap(none);
        await tester.pumpAndSettle();
      }
      // 没有卡组分区：主按钮是「确认制卡」。
      await confirm(tester, t.popup_ctx_confirm);
      expect(host.confirms.single.omitAudio, isTrue);
      expect(host.confirms.single.omitImage, isTrue);
    });

    testWidgets('音频终点 +0.25s：重新 describe，偏移进覆盖项', (WidgetTester tester) async {
      await open(tester, host.videoPage());
      await tester.ensureVisible(find.text('+0.25s').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('+0.25s').last);
      await tester.pumpAndSettle();
      expect(host.describeCalls.last, <int>[0, 250]);
      await confirm(tester);
      expect(host.confirms.single.audioEndDeltaMs, 250);
    });

    testWidgets('换步长 0.1s（反馈 3_VB7kAeHj）：按钮按新步长挪，偏移进覆盖项', (
      WidgetTester tester,
    ) async {
      await open(tester, host.videoPage());
      await tester.ensureVisible(find.text('0.1s').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('0.1s').last);
      await tester.pumpAndSettle();
      expect(find.text('+0.25s'), findsNothing);
      await tester.ensureVisible(find.text('+0.1s').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('+0.1s').last);
      await tester.pumpAndSettle();
      expect(host.describeCalls.last, <int>[0, 100]);
      await confirm(tester);
      expect(host.confirms.single.audioEndDeltaMs, 100);
    });

    test('步长文案去尾零', () {
      expect(formatAdvancedMiningStepSize(50), '0.05s');
      expect(formatAdvancedMiningStepSize(100), '0.1s');
      expect(formatAdvancedMiningStepSize(250), '0.25s');
      expect(formatAdvancedMiningStepSize(1000), '1s');
      expect(normalizeAdvancedMiningAudioNudgeStepMs(123), 250);
      expect(normalizeAdvancedMiningAudioNudgeStepMs(null), 250);
    });

    testWidgets('换卡组 + 设为默认：先持久化默认再制卡', (WidgetTester tester) async {
      await open(tester, host.videoPage());
      await tester.tap(find.text('日语::挖矿').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('日语::听力').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text(t.popup_advanced_mining_deck_set_default));
      await tester.pumpAndSettle();
      await confirm(tester, confirmLabel('日语::听力'));
      expect(host.setDefaultDeckCalls, <String>['日语::听力']);
      expect(host.confirms.single.deckName, '日语::听力');
    });

    testWidgets('「恢复默认」：所有选择与句子快照归位', (WidgetTester tester) async {
      await open(tester, host.videoPage());
      await tester.tap(find.text(t.popup_ctx_prev_plus));
      await tester.pumpAndSettle();
      await tester.ensureVisible(
        find.text(t.popup_advanced_mining_image_none).last,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(t.popup_advanced_mining_image_none).last);
      await tester.pumpAndSettle();
      await tester.tap(find.text(t.popup_advanced_mining_reset));
      await tester.pumpAndSettle();
      expect(host.setContextCalls.last, <int>[1, 1]);
      await confirm(tester);
      expect(host.confirms.single.isEmpty, isTrue);
    });
  });

  group('迁移自「调整上下文」的行为', () {
    testWidgets('BUG-2627：默认等回点自动关窗，不能重复提交或编辑', (WidgetTester tester) async {
      host.confirmGate = Completer<bool>();
      await open(tester, host.videoPage());
      await tester.tap(find.text(confirmLabel()));
      await tester.pump();
      expect(find.text(t.popup_advanced_mining_title), findsOneWidget);
      await tester.tap(find.text(confirmLabel()));
      await tester.tap(find.text(t.popup_ctx_next_plus));
      await tester.pump();
      expect(host.confirms, hasLength(1));
      expect(host.setContextCalls, isEmpty);
      expect(find.text(t.popup_advanced_mining_title), findsOneWidget);
      host.confirmGate!.complete(true);
      await tester.pumpAndSettle();
      expect(find.text(t.popup_advanced_mining_title), findsNothing);
      expect(find.text(t.popup_ctx_confirm_failed), findsNothing);
    });

    for (final String via in ['×', 'Back', 'Escape', 'swipe']) {
      testWidgets('提交后 $via 可关窗，资源保留到接管，随后成功且不还原草稿', (
        WidgetTester tester,
      ) async {
        final AdvancedMiningSubmission handoff = AdvancedMiningSubmission(
          () => true,
        );
        host.handoff = handoff;
        host.confirmGate = Completer<bool>();
        await open(
          tester,
          host.videoPage(),
          size: via == 'swipe' ? const Size(390, 844) : const Size(1400, 900),
        );
        await tester.tap(find.text(t.popup_ctx_next_plus));
        await tester.pumpAndSettle();
        expect(host.nextCount, 2);
        await tester.tap(find.text(confirmLabel()));
        await tester.pump();
        expect(host.confirms, hasLength(1));
        switch (via) {
          case '×':
            await tester.tap(
              find.byWidgetPredicate(
                (Widget w) =>
                    w is FushiIconButtonControl &&
                    w.tooltip == t.popup_ctx_cancel,
              ),
            );
          case 'Escape':
            await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          case 'Back':
            await tester.binding.handlePopRoute();
          case 'swipe':
            await tester.fling(
              find.text(t.popup_advanced_mining_title),
              const Offset(0, 640),
              1800,
            );
        }
        await tester.pumpAndSettle();
        expect(find.byType(AdvancedMiningDialog), findsNothing);
        expect(handoff.detached, isTrue);
        expect(host.closedCalls, 0);
        handoff.captured();
        await tester.pump();
        expect(host.closedCalls, 1);
        expect(host.nextCount, 2);
        host.confirmGate!.complete(true);
        await tester.pumpAndSettle();
        expect(host.completed, 1);
        expect(host.closedCalls, 1);
        expect(find.text(t.popup_ctx_confirm_failed), findsNothing);
      });
    }

    testWidgets('旧请求失败只提示一次，不能关闭下一张的窗口', (WidgetTester tester) async {
      host.confirmGate = Completer<bool>();
      await open(tester, host.videoPage());
      await tester.tap(find.text(confirmLabel()));
      await tester.pump();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      host.confirmGate!.complete(false);
      await tester.pumpAndSettle();
      expect(find.byType(AdvancedMiningDialog), findsOneWidget);
      expect(find.text(t.popup_ctx_confirm_failed), findsOneWidget);
      await tester.pump(const Duration(seconds: 10));
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
    });

    testWidgets('BUG-2627：没点到制卡按钮 → 关窗并如实提示', (WidgetTester tester) async {
      host.confirmResult = false;
      await open(tester, host.videoPage());
      await confirm(tester);
      expect(find.text(t.popup_advanced_mining_title), findsNothing);
      expect(find.text(t.popup_ctx_confirm_failed), findsOneWidget);
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets('锁定上下文：立即生效、句子改不动，取消不撤销锁定', (WidgetTester tester) async {
      host.contextLocked = false;
      await open(tester, host.videoPage());
      await tester.tap(find.text(t.popup_ctx_prev_plus));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text(t.popup_ctx_lock));
      await tester.pumpAndSettle();
      await tester.tap(find.text(t.popup_ctx_lock));
      await tester.pumpAndSettle();
      expect(host.contextLocked, isTrue);
      expect(find.text(t.popup_ctx_locked_hint), findsOneWidget);

      final int before = host.setContextCalls.length;
      await tester.ensureVisible(find.text(t.popup_ctx_prev_plus));
      await tester.pumpAndSettle();
      await tester.tap(find.text(t.popup_ctx_prev_plus), warnIfMissed: false);
      await tester.pumpAndSettle();
      await tester.tap(find.text(t.popup_ctx_cancel));
      await tester.pumpAndSettle();
      expect(host.setContextCalls.length, before);
      expect(host.contextLocked, isTrue);
    });

    testWidgets('旧宿主的预览没有 locked：不画锁定开关', (WidgetTester tester) async {
      await open(tester, host.videoPage());
      expect(find.text(t.popup_ctx_lock), findsNothing);
    });

    testWidgets('取消：上下文还原到打开时的快照，试听停止', (WidgetTester tester) async {
      await open(tester, host.videoPage());
      await tester.tap(find.text(t.popup_ctx_next_plus));
      await tester.pumpAndSettle();
      // 句子音频区默认挪到左栏（24b3690ddc）后，试听按钮在测试视口下方，先滚进视口再点。
      await tester.ensureVisible(
        find.byTooltip(t.popup_ctx_preview_audio).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip(t.popup_ctx_preview_audio).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text(t.popup_ctx_cancel));
      await tester.pumpAndSettle();
      expect(host.setContextCalls.last, <int>[1, 1]);
      expect(host.stopCalls, 1);
      expect(host.confirms, isEmpty);
    });

    testWidgets('BUG-3814：试听播完按钮自动回到「试听」，再点一次就重新播', (
      WidgetTester tester,
    ) async {
      await open(tester, host.videoPage());
      // 句子音频区默认挪到左栏（24b3690ddc）后，试听按钮在测试视口下方，先滚进视口再点。
      await tester.ensureVisible(
        find.byTooltip(t.popup_ctx_preview_audio).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip(t.popup_ctx_preview_audio).first);
      await tester.pumpAndSettle();
      expect(find.byTooltip(t.popup_ctx_preview_stop), findsWidgets);

      host.playbacks.single.finish(RangePlaybackEnd.reachedEnd);
      await tester.pumpAndSettle();
      expect(find.byTooltip(t.popup_ctx_preview_stop), findsNothing);

      // 句子音频区默认挪到左栏（24b3690ddc）后，试听按钮在测试视口下方，先滚进视口再点。
      await tester.ensureVisible(
        find.byTooltip(t.popup_ctx_preview_audio).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip(t.popup_ctx_preview_audio).first);
      await tester.pumpAndSettle();
      expect(host.previewCalls, hasLength(2), reason: '一次点击就重新试听');
      expect(host.stopCalls, 0);
      expect(find.byTooltip(t.popup_ctx_preview_stop), findsWidgets);
    });

    testWidgets('× 最外侧句 = 少要一句；中间句 = 删除线 + 恢复', (WidgetTester tester) async {
      host.prevCount = 2;
      await open(tester, host.videoPage());
      await tester.tap(find.byTooltip(t.popup_ctx_sentence_remove).at(1));
      await tester.pumpAndSettle();
      expect(host.removeCalls.single, <Object>[
        SentenceContextSlot.prev,
        1,
        true,
      ]);
      expect(find.byTooltip(t.popup_ctx_sentence_restore), findsOneWidget);
      await tester.tap(find.byTooltip(t.popup_ctx_sentence_remove).first);
      await tester.pumpAndSettle();
      expect(host.setContextCalls.last, <int>[1, 1]);
    });

    // 反馈 _RLnsVq_QZ：× 是删整句的唯一入口，命中区必须 ≥48（视觉仍 32）。
    for (final bool glass in <bool>[false, true]) {
      testWidgets('× 命中区 ≥48，点在按钮边缘也能触发（${glass ? 'Apple' : 'MD3'}）', (
        WidgetTester tester,
      ) async {
        host.prevCount = 2;
        await open(tester, host.videoPage(), glass: glass);
        final Finder remove = find.byWidgetPredicate(
          (Widget w) =>
              w is FushiIconButtonControl &&
              w.tooltip == t.popup_ctx_sentence_remove,
        );
        expect(remove, findsNWidgets(3));
        final Size size = tester.getSize(remove.at(1));
        expect(size.width, greaterThanOrEqualTo(48));
        expect(size.height, greaterThanOrEqualTo(48));
        final SemanticsHandle semantics = tester.ensureSemantics();
        // 按压缩放的外壳自己没有语义节点，读按钮本体的。
        final SemanticsNode node = tester.getSemantics(
          glass
              ? remove.at(1)
              : find.descendant(
                  of: remove.at(1),
                  matching: find.byType(IconButton),
                ),
        );
        expect(
          node.label == t.popup_ctx_sentence_remove ||
              node.tooltip == t.popup_ctx_sentence_remove,
          isTrue,
          reason: 'label=${node.label} tooltip=${node.tooltip}',
        );
        semantics.dispose();
        await tester.tapAt(
          tester.getCenter(remove.at(1)) + const Offset(20, 0),
        );
        await tester.pumpAndSettle();
        expect(host.removeCalls.single, <Object>[
          SentenceContextSlot.prev,
          1,
          true,
        ]);
        // 桌面主题默认 shrinkWrap 命中区（移动端默认 padded 会掩盖问题），按桌面跑。
      }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
    }

    Finder editorWith(String text) => find.byWidgetPredicate(
      (Widget w) => w is EditableText && w.controller.text == text,
    );

    testWidgets('清空前文确认 = 只去文字：占位说明、保留音频、不进删除线', (WidgetTester tester) async {
      await open(tester, host.videoPage());
      await tester.tap(find.byTooltip(t.popup_ctx_edit_start).first);
      await tester.pumpAndSettle();
      expect(find.text(t.popup_ctx_edit_clear_keeps_audio_hint), findsNothing);
      await tester.enterText(editorWith('まえ0。'), '');
      // 提示出现会让卡片长高（尺寸动画），等它落定再点确认。
      await tester.pumpAndSettle();
      expect(
        find.text(t.popup_ctx_edit_clear_keeps_audio_hint),
        findsOneWidget,
      );
      await tester.tap(find.text(t.popup_ctx_edit_confirm));
      await tester.pumpAndSettle();
      expect(host.editCalls.single, <Object>[SentenceContextSlot.prev, 0, '']);
      expect(host.removeCalls, isEmpty);
      expect(find.text(t.popup_ctx_sentence_text_cleared), findsOneWidget);
      expect(find.byTooltip(t.popup_ctx_sentence_restore), findsNothing);
    });

    // 旧宿主（不给 prevOriginal/nextOriginal）的 editSentence 把空白当「还原原句」，
    // 不能提示「清空保留音频」——与「恢复原文」入口同一口径按宿主能力隐藏。
    testWidgets('旧宿主清空前文：不提示保留音频，也没有恢复原文', (WidgetTester tester) async {
      host.sendOriginals = false;
      await open(tester, host.videoPage());
      await tester.tap(find.byTooltip(t.popup_ctx_edit_start).first);
      await tester.pumpAndSettle();
      await tester.enterText(editorWith('まえ0。'), '');
      await tester.pumpAndSettle();
      expect(find.text(t.popup_ctx_edit_clear_keeps_audio_hint), findsNothing);
      expect(find.text(t.popup_ctx_edit_restore_original), findsNothing);
    });

    // 清空文字与移除正交：清空后再移除中间句，卡片仍显示占位（叠删除线），不能变成
    // 只剩「恢复」按钮的空白卡。
    for (final bool glass in <bool>[false, true]) {
      testWidgets('清空后再移除中间句：占位 + 删除线 + 恢复（${glass ? 'Apple' : 'MD3'}）', (
        WidgetTester tester,
      ) async {
        // Apple 套件的图标按钮不挂 Tooltip 组件，按控件的 tooltip 字段找。
        Finder action(String tooltip) => find.byWidgetPredicate(
          (Widget w) => w is FushiIconButtonControl && w.tooltip == tooltip,
        );
        host.prevCount = 2;
        await open(tester, host.videoPage(), glass: glass);
        await tester.tap(action(t.popup_ctx_edit_start).at(1));
        await tester.pumpAndSettle();
        await tester.enterText(editorWith('まえ1。'), '');
        await tester.pumpAndSettle();
        await tester.tap(find.text(t.popup_ctx_edit_confirm));
        await tester.pumpAndSettle();
        expect(find.text(t.popup_ctx_sentence_text_cleared), findsOneWidget);
        await tester.tap(action(t.popup_ctx_sentence_remove).at(1));
        await tester.pumpAndSettle();
        expect(host.removeCalls.single, <Object>[
          SentenceContextSlot.prev,
          1,
          true,
        ]);
        expect(action(t.popup_ctx_sentence_restore), findsOneWidget);
        final Finder placeholder = find.text(t.popup_ctx_sentence_text_cleared);
        expect(placeholder, findsOneWidget);
        expect(
          tester.widget<Text>(placeholder).style?.decoration,
          TextDecoration.lineThrough,
        );
      });
    }

    testWidgets('改字后出现「恢复原文」（随输入实时出现），点击回到原句', (WidgetTester tester) async {
      await open(tester, host.videoPage());
      await tester.tap(find.byTooltip(t.popup_ctx_edit_start).first);
      await tester.pumpAndSettle();
      expect(find.text(t.popup_ctx_edit_restore_original), findsNothing);
      await tester.enterText(editorWith('まえ0。'), '直した。');
      await tester.pump();
      expect(find.text(t.popup_ctx_edit_restore_original), findsOneWidget);
      await tester.tap(find.text(t.popup_ctx_edit_restore_original));
      await tester.pump();
      expect(editorWith('まえ0。'), findsOneWidget);
      expect(find.text(t.popup_ctx_edit_restore_original), findsNothing);
      expect(host.editCalls, isEmpty);
    });

    testWidgets('编辑态锁住外层：主按钮禁用、快捷键不拦截', (WidgetTester tester) async {
      await open(tester, host.videoPage());
      await tester.tap(find.byTooltip(t.popup_ctx_edit_start).first);
      await tester.pumpAndSettle();
      final FilledButton primary = tester.widget<FilledButton>(
        find.ancestor(
          of: find.text(confirmLabel()),
          matching: find.byWidgetPredicate((Widget w) => w is FilledButton),
        ),
      );
      expect(primary.onPressed, isNull);
      await tester.sendKeyEvent(LogicalKeyboardKey.bracketLeft);
      await tester.pumpAndSettle();
      expect(host.setContextCalls, isEmpty);
      // 卡组下拉在 Android 上也是一个输入框，按句子原文认编辑器。
      await tester.enterText(
        find.byWidgetPredicate(
          (Widget w) => w is EditableText && w.controller.text == 'まえ0。',
        ),
        '直した。',
      );
      await tester.tap(find.text(t.popup_ctx_edit_confirm));
      await tester.pumpAndSettle();
      expect(host.editCalls.single.last, '直した。');
      expect(find.text('直した。'), findsOneWidget);
    });

    testWidgets('快捷键：[ 加前文、Shift+] 减后文', (WidgetTester tester) async {
      await open(tester, host.videoPage());
      await tester.sendKeyEvent(LogicalKeyboardKey.bracketLeft);
      await tester.pumpAndSettle();
      expect(host.setContextCalls.last, <int>[2, 1]);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.bracketRight);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pumpAndSettle();
      expect(host.setContextCalls.last, <int>[2, 0]);
    });
  });

  group('焦点驱动', () {
    testWidgets('打开即聚焦主按钮，Enter 确认', (WidgetTester tester) async {
      await open(tester, host.videoPage());
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(host.confirms, hasLength(1));
    });

    testWidgets('Tab 遍历能回到主按钮（焦点在对话框内闭环）', (WidgetTester tester) async {
      await open(
        tester,
        host.capabilities(
          deck: host.deck(),
          audio: host.audio(),
          sentence: host.sentence(),
        ),
      );
      // 先离开主按钮，再一路 Tab 直到焦点回到它身上。
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      bool reached = false;
      for (int i = 0; i < 60 && !reached; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        final BuildContext? focused =
            FocusManager.instance.primaryFocus?.context;
        reached =
            focused != null &&
            find
                .descendant(
                  of: find.byWidget(focused.widget),
                  matching: find.text(confirmLabel()),
                )
                .evaluate()
                .isNotEmpty;
      }
      expect(reached, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(host.confirms, hasLength(1));
    });
  });

  test('视频方式标签齐全', () {
    for (final VideoMiningImageMode m in VideoMiningImageMode.values) {
      expect(m.wireName, isNotEmpty);
    }
  });
}
