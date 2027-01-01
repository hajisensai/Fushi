import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/manga/manga_reader_preferences.dart';
import 'package:fushi/src/media/manga/manga_swipe_thresholds.dart';
import 'package:fushi/src/media/manga/manga_view_prefs.dart';
import 'package:fushi/src/media/manga/reader/manga_reader_settings_panel_kit.dart';
import 'package:fushi/src/media/manga/reader/manga_reader_settings_sheet.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';

void main() {
  test('descriptor list gates device settings and preserves every mode', () {
    final List<MangaReaderPreferenceDescriptor> descriptors =
        mangaReaderPreferenceDescriptors(<String>{});
    expect(
      descriptors.any(
        (MangaReaderPreferenceDescriptor d) => d.key == 'fullscreen',
      ),
      isFalse,
    );
    final MangaReaderPreferenceDescriptor mode = descriptors.firstWhere(
      (MangaReaderPreferenceDescriptor d) => d.key == 'mode',
    );
    expect(
      mode.choices,
      containsAll(<String>[
        'spread',
        'paged_vertical',
        'webtoon',
        'webtoon_gaps',
      ]),
    );
    expect(
      mangaReaderPreferenceDescriptors(<String>{
        'fullscreen',
      }).any((MangaReaderPreferenceDescriptor d) => d.key == 'fullscreen'),
      isTrue,
    );
  });

  test('only chapter-navigation switches the reader honours are exposed', () {
    // skipFiltered / alwaysShowChapterTransition 没有任何读取方：没有章节过滤
    // 可跳、没有章节过渡页。显示了却不生效的开关不得回到面板上。
    final Set<String> keys = <String>{
      for (final MangaReaderPreferenceDescriptor d
          in mangaReaderPreferenceDescriptors(<String>{}))
        d.key,
    };
    expect(keys, containsAll(<String>['skipRead', 'skipDuplicate']));
    expect(keys, contains('downloadAhead'));
    expect(keys, isNot(contains('skipFiltered')));
    expect(keys, isNot(contains('alwaysShowChapterTransition')));
  });

  test('OCR 进度浮标三选一（完整 / 贴边 / 隐藏）出现在设置面板（IpdWk54b_G）', () {
    final MangaReaderPreferenceDescriptor badge =
        mangaReaderPreferenceDescriptors(<String>{}).firstWhere(
          (MangaReaderPreferenceDescriptor d) => d.key == 'ocrProgressBadge',
        );
    expect(badge.kind, MangaReaderPreferenceKind.choice);
    expect(badge.choices, <String>['full', 'edge', 'hidden']);
  });

  Widget host(MangaReaderSettingsSheet sheet, {double? width = 400}) =>
      MaterialApp(
        home: Scaffold(
          body: width == null ? sheet : SizedBox(width: width, child: sheet),
        ),
      );

  Finder tabLabel(int tab) =>
      find.byKey(ValueKey<String>('manga_settings_tab_label_$tab'));

  Finder tabScrollable(int tab) => find
      .descendant(
        of: find.byKey(PageStorageKey<String>('manga_settings_tab_$tab')),
        matching: find.byType(Scrollable),
      )
      .first;

  testWidgets('download-ahead switch persists a sparse override', (
    WidgetTester tester,
  ) async {
    Map<String, Object?> saved = <String, Object?>{};
    await tester.pumpWidget(
      host(
        MangaReaderSettingsSheet(
          globalDefaults: const MangaReaderPreferences(),
          overrides: saved,
          onChanged: (Map<String, Object?> next) async => saved = next,
        ),
      ),
    );
    await tester.pumpAndSettle();
    final Finder row = find.text('Download next chapter while reading');
    await tester.scrollUntilVisible(row, 200, scrollable: tabScrollable(0));
    await tester.pumpAndSettle();
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(saved, <String, Object?>{'downloadAhead': false});
  });

  testWidgets('sheet shows inherited state and reset clears sparse override', (
    WidgetTester tester,
  ) async {
    Map<String, Object?> saved = <String, Object?>{'showPageNumber': false};
    await tester.pumpWidget(
      host(
        MangaReaderSettingsSheet(
          globalDefaults: const MangaReaderPreferences(),
          overrides: saved,
          onChanged: (Map<String, Object?> next) async => saved = next,
        ),
        width: null,
      ),
    );
    await tester.pumpAndSettle();
    final Finder restore = find.byKey(
      const ValueKey<String>('manga_reader_restore'),
    );
    expect(restore, findsOneWidget);
    await tester.tap(restore);
    await tester.pumpAndSettle();
    expect(saved, isEmpty);
    expect(find.text('Use global default'), findsOneWidget);
  });

  testWidgets('tabs expose filters and persist values without closing', (
    WidgetTester tester,
  ) async {
    Map<String, Object?> saved = <String, Object?>{};
    await tester.pumpWidget(
      host(
        MangaReaderSettingsSheet(
          globalDefaults: const MangaReaderPreferences(),
          overrides: saved,
          onChanged: (Map<String, Object?> next) async => saved = next,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(DraggableScrollableSheet), findsNothing);
    await tester.tap(tabLabel(2));
    await tester.pumpAndSettle();
    // 滤镜页顶是实时预览卡。
    expect(find.byType(MangaPanelFilterPreview), findsOneWidget);
    await tester.tap(find.text('Invert colors'));
    await tester.pumpAndSettle();
    expect(saved['invertColors'], true);
    expect(find.byType(MangaReaderSettingsSheet), findsOneWidget);
    final MangaPanelFilterPreview preview = tester
        .widget<MangaPanelFilterPreview>(find.byType(MangaPanelFilterPreview));
    expect(preview.invert, isTrue);
  });

  testWidgets(
    'changes made while a save is in flight are queued, not dropped',
    (WidgetTester tester) async {
      // 保存一次要整窗重载：早先保存中直接 return，键盘 / 滑条在这段时间里的改动
      // 被静默丢掉。第一笔卡住时再改一项，放行后两项都必须落库。
      final List<Map<String, Object?>> calls = <Map<String, Object?>>[];
      final Completer<void> firstSave = Completer<void>();
      await tester.pumpWidget(
        host(
          MangaReaderSettingsSheet(
            globalDefaults: const MangaReaderPreferences(),
            overrides: const <String, Object?>{},
            onChanged: (Map<String, Object?> next) async {
              calls.add(next);
              if (calls.length == 1) await firstSave.future;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(tabLabel(2));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Invert colors'));
      await tester.pump();
      await tester.tap(find.text('Grayscale'));
      await tester.pump();
      expect(calls, hasLength(1));
      firstSave.complete();
      await tester.pumpAndSettle();
      expect(calls, hasLength(2));
      expect(calls.last, <String, Object?>{
        'invertColors': true,
        'grayscale': true,
      });
    },
  );

  testWidgets('out-of-range synced slider values are clamped, not asserted', (
    WidgetTester tester,
  ) async {
    // 偏好解析允许 readerHideThreshold 取 0（同步 / 旧版本写入），滑条下限是 1。
    await tester.pumpWidget(
      host(
        MangaReaderSettingsSheet(
          globalDefaults: const MangaReaderPreferences(),
          overrides: const <String, Object?>{'readerHideThreshold': 0},
          onChanged: (Map<String, Object?> next) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(tabLabel(1));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.textContaining('Reader hide threshold (px)'),
      200,
      scrollable: tabScrollable(1),
    );
    expect(tester.takeException(), isNull);
    final Finder row = find.byWidgetPredicate(
      (Widget w) =>
          w is AdaptiveSettingsSliderRow &&
          w.title == 'Reader hide threshold (px)',
    );
    expect(row, findsOneWidget);
    final AdaptiveSettingsSliderRow slider = tester
        .widget<AdaptiveSettingsSliderRow>(row);
    expect(slider.value, 1);
    expect(slider.readout, '1');
  });

  testWidgets('failed reset restores overrides and reports failure', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      host(
        MangaReaderSettingsSheet(
          globalDefaults: const MangaReaderPreferences(),
          overrides: const <String, Object?>{'showPageNumber': false},
          onChanged: (Map<String, Object?> next) async =>
              throw StateError('write failed'),
        ),
        width: null,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey<String>('manga_reader_restore')),
    );
    await tester.pumpAndSettle();
    // 回滚后仍是「当前作品」覆盖态：副标题不是「使用全局默认」。
    expect(find.text('Use global default'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('every descriptor is reachable on some tab of a narrow sheet', (
    WidgetTester tester,
  ) async {
    // 视口拉高，让每页 ListView 一次建出全部行（懒加载不会漏掉屏外的行）。
    tester.view.physicalSize = const Size(320, 6000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      host(
        MangaReaderSettingsSheet(
          globalDefaults: const MangaReaderPreferences(),
          // 纵向分页：只对它生效的「显示页间距」也要出现（见下一条测试）。
          // 台词文字条开着：只在它开着时才有意义的「文字条字号」也要出现。
          // 桌面放大触发选「停留」：只在它下才有意义的「停留时长」也要出现（默认是按住 Ctrl）。
          overrides: const <String, Object?>{
            'mode': 'paged_vertical',
            'bubbleTextStrip': true,
            'bubbleZoomHover': 'dwell',
          },
          onChanged: (Map<String, Object?> next) async {},
        ),
        width: null,
      ),
    );
    await tester.pumpAndSettle();
    final Set<String> seen = <String>{};
    final List<MangaReaderPreferenceDescriptor> all =
        mangaReaderPreferenceDescriptors(const <String>{});
    for (int tab = 0; tab < 4; tab++) {
      // 窄于四段最小宽度时页签栏整排横滑（不压扁文字）：像用户一样先把
      // 页签滑进视口再点，且它必须真能被点中。
      await tester.ensureVisible(tabLabel(tab));
      await tester.pumpAndSettle();
      expect(
        tabLabel(tab).hitTestable(),
        findsOneWidget,
        reason: 'tab $tab label not reachable',
      );
      await tester.tap(tabLabel(tab));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'tab $tab overflowed');
      for (final MangaReaderPreferenceDescriptor d in all) {
        final Finder title = find.descendant(
          of: find.byKey(PageStorageKey<String>('manga_settings_tab_$tab')),
          matching: find.textContaining(d.title),
        );
        if (title.evaluate().isNotEmpty) seen.add(d.key);
      }
    }
    expect(seen, <String>{
      for (final MangaReaderPreferenceDescriptor d in all) d.key,
    });
  });

  testWidgets('page-gap switch only shows in paged-vertical mode (BUG-3749)', (
    WidgetTester tester,
  ) async {
    // 长条漫的间距由「条漫 / 带间距长条漫」两个模式本身决定，开关只剩纵向分页
    // 在用；其它模式下还摆着它，会让人以为它控制条漫的黑缝。
    tester.view.physicalSize = const Size(400, 6000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final String gaps = mangaReaderPreferenceDescriptors(const <String>{})
        .firstWhere(
          (MangaReaderPreferenceDescriptor d) => d.key == 'showPageGaps',
        )
        .title;
    for (final (String mode, bool shown) in <(String, bool)>[
      ('webtoon', false),
      ('webtoon_gaps', false),
      ('spread', false),
      ('paged_vertical', true),
    ]) {
      await tester.pumpWidget(
        host(
          MangaReaderSettingsSheet(
            key: ValueKey<String>(mode),
            globalDefaults: const MangaReaderPreferences(),
            overrides: <String, Object?>{'mode': mode},
            onChanged: (Map<String, Object?> next) async {},
          ),
          width: null,
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.text(gaps),
        shown ? findsOneWidget : findsNothing,
        reason: 'mode $mode',
      );
    }
  });

  testWidgets('gamma switch is disabled until quality scaling is on', (
    WidgetTester tester,
  ) async {
    // Gamma 校正只在画质缩放开着时参与转码（MangaFitQuality.fromPreferences）：
    // 主开关关着时子开关还能拨，拨了也没有任何效果。
    tester.view.physicalSize = const Size(400, 6000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final List<MangaReaderPreferenceDescriptor> descriptors =
        mangaReaderPreferenceDescriptors(const <String>{});
    String titleOf(String key) => descriptors
        .firstWhere((MangaReaderPreferenceDescriptor d) => d.key == key)
        .title;
    AdaptiveSettingsSwitchRow rowOf(String key) =>
        tester.widget<AdaptiveSettingsSwitchRow>(
          find.ancestor(
            of: find.text(titleOf(key)),
            matching: find.byType(AdaptiveSettingsSwitchRow),
          ),
        );
    // 画质缩放默认开：本作品先关掉它。
    Map<String, Object?> saved = <String, Object?>{'enhancedScaling': false};
    await tester.pumpWidget(
      host(
        MangaReaderSettingsSheet(
          globalDefaults: const MangaReaderPreferences(),
          overrides: saved,
          onChanged: (Map<String, Object?> next) async => saved = next,
        ),
        width: null,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(tabLabel(2));
    await tester.pumpAndSettle();
    expect(rowOf('enhancedScaling').onChanged, isNotNull);
    expect(rowOf('gammaCorrectScaling').onChanged, isNull);
    await tester.tap(find.text(titleOf('enhancedScaling')));
    await tester.pumpAndSettle();
    expect(saved['enhancedScaling'], true);
    expect(rowOf('gammaCorrectScaling').onChanged, isNotNull);
    await tester.tap(find.text(titleOf('gammaCorrectScaling')));
    await tester.pumpAndSettle();
    // 拨一下就是把默认值取反（文字感知 Gamma 校正默认开）。
    expect(
      saved['gammaCorrectScaling'],
      !const MangaReaderPreferences().gammaCorrectScaling,
    );
  });

  testWidgets('list leaves room for the floating scope bar', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      host(
        MangaReaderSettingsSheet(
          globalDefaults: const MangaReaderPreferences(),
          overrides: const <String, Object?>{},
          onChanged: (Map<String, Object?> next) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    final ListView list = tester.widget<ListView>(
      find.byKey(const PageStorageKey<String>('manga_settings_tab_0')),
    );
    final EdgeInsets padding = list.padding! as EdgeInsets;
    final Rect bar = tester.getRect(
      find.byKey(const ValueKey<String>('manga_reader_scope')),
    );
    final Rect sheet = tester.getRect(find.byType(MangaReaderSettingsSheet));
    expect(padding.bottom, greaterThanOrEqualTo(sheet.bottom - bar.top));
  });

  testWidgets('global scope writes a sparse patch and leaves overrides alone', (
    WidgetTester tester,
  ) async {
    final List<Map<String, Object?>> overrides = <Map<String, Object?>>[];
    final List<Map<String, Object?>> patches = <Map<String, Object?>>[];
    await tester.pumpWidget(
      host(
        MangaReaderSettingsSheet(
          globalDefaults: const MangaReaderPreferences(),
          overrides: const <String, Object?>{},
          onChanged: (Map<String, Object?> next) async => overrides.add(next),
          onGlobalChanged: (Map<String, Object?> patch) async =>
              patches.add(patch),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Global'));
    await tester.pumpAndSettle();
    await tester.tap(tabLabel(2));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Invert colors'));
    await tester.pumpAndSettle();
    expect(patches, <Map<String, Object?>>[
      <String, Object?>{'invertColors': true},
    ]);
    expect(overrides, isEmpty);
  });

  // 反馈 YFy_VDxXbL：「本作品停用」文字识别只在当前作品作用域给出、只写本书覆盖。
  testWidgets('OCR can be turned off for this title only', (
    WidgetTester tester,
  ) async {
    final List<Map<String, Object?>> overrides = <Map<String, Object?>>[];
    await tester.pumpWidget(
      host(
        MangaReaderSettingsSheet(
          globalDefaults: const MangaReaderPreferences(),
          overrides: const <String, Object?>{},
          onChanged: (Map<String, Object?> next) async => overrides.add(next),
          onGlobalChanged: (Map<String, Object?> patch) async =>
              fail('must not touch the global default'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    // 页签行可横滚：靠后的页签在窄面板里落在屏外，先滚进来再点。
    await tester.ensureVisible(tabLabel(3));
    await tester.pumpAndSettle();
    await tester.tap(tabLabel(3));
    await tester.pumpAndSettle();
    final Finder off = find.text('Off for this title');
    await tester.scrollUntilVisible(off, 200, scrollable: tabScrollable(3));
    await tester.pumpAndSettle();
    await tester.tap(off);
    await tester.pumpAndSettle();
    expect(overrides, <Map<String, Object?>>[
      <String, Object?>{'ocrTrigger': 'off'},
    ]);

    await tester.tap(find.text('Global'));
    await tester.pumpAndSettle();
    expect(find.text('OCR trigger'), findsOneWidget);
    expect(off, findsNothing);
  });

  // 反馈 lIoB_rGP7l：「保持屏幕常亮」在全局作用域下必须可改（它的全局值就是
  // 阅读器全局偏好 keep_screen_awake），不再显示「只能按作品设置」。
  testWidgets('keep-screen-on is editable in global scope', (
    WidgetTester tester,
  ) async {
    final List<Map<String, Object?>> overrides = <Map<String, Object?>>[];
    final List<Map<String, Object?>> patches = <Map<String, Object?>>[];
    await tester.pumpWidget(
      host(
        MangaReaderSettingsSheet(
          globalDefaults: const MangaReaderPreferences(),
          overrides: const <String, Object?>{},
          onChanged: (Map<String, Object?> next) async => overrides.add(next),
          onGlobalChanged: (Map<String, Object?> patch) async =>
              patches.add(patch),
          supportedDeviceKeys: const <String>{'fullscreen', 'keepScreenOn'},
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Global'));
    await tester.pumpAndSettle();
    await tester.tap(tabLabel(1));
    await tester.pumpAndSettle();
    final Finder row = find.text('Keep screen on');
    await tester.scrollUntilVisible(row, 200, scrollable: tabScrollable(1));
    await tester.pumpAndSettle();
    // 全屏仍只能按作品设置，常亮不再是。
    expect(find.text('Can only be set per title'), findsOneWidget);
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(patches, <Map<String, Object?>>[
      <String, Object?>{'keepScreenOn': false},
    ]);
    expect(overrides, isEmpty);
  });

  test('global patch routes keepScreenOn to the reader-wide preference', () {
    final ({Map<String, Object?> mangaPatch, bool? keepScreenAwake}) split =
        splitMangaGlobalPatch(<String, Object?>{
          'keepScreenOn': false,
          'invertColors': true,
        });
    expect(split.keepScreenAwake, isFalse);
    expect(split.mangaPatch, <String, Object?>{'invertColors': true});

    final ({Map<String, Object?> mangaPatch, bool? keepScreenAwake}) plain =
        splitMangaGlobalPatch(<String, Object?>{'grayscale': true});
    expect(plain.keepScreenAwake, isNull);
    expect(plain.mangaPatch, <String, Object?>{'grayscale': true});
  });

  test('old animateTransitions toggle is merged into the page-turn choice', () {
    // 「过渡动画」布尔开关并进了「翻页动画」四选一，不再作为一行露出。
    expect(
      mangaReaderPreferenceDescriptors(const <String>{}).any(
        (MangaReaderPreferenceDescriptor d) => d.key == 'animateTransitions',
      ),
      isFalse,
    );
  });

  testWidgets('reading-mode tab offers the four-way page-turn animation, '
      'speed and follow-drag', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(400, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final List<MangaPageTurnSettings> writes = <MangaPageTurnSettings>[];
    await tester.pumpWidget(
      host(
        MangaReaderSettingsSheet(
          globalDefaults: const MangaReaderPreferences(),
          overrides: const <String, Object?>{},
          onChanged: (Map<String, Object?> next) async {},
          pageTurn: const MangaPageTurnSettings(),
          onPageTurnChanged: (MangaPageTurnSettings v) async => writes.add(v),
        ),
        width: null,
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final Finder tab0 = find.byKey(
      const PageStorageKey<String>('manga_settings_tab_0'),
    );
    Finder inTab(Finder f) => find.descendant(of: tab0, matching: f);
    // 旧开关不再出现，四选一出现在「阅读模式」页。
    expect(inTab(find.text('Animate page transitions')), findsNothing);
    for (final String k in <String>['none', 'slide', 'cover', 'fade']) {
      expect(
        inTab(find.byKey(ValueKey<String>('manga_page_turn_animation_$k'))),
        findsOneWidget,
        reason: k,
      );
    }
    expect(
      inTab(find.byKey(const ValueKey<String>('manga_page_turn_speed'))),
      findsOneWidget,
    );
    expect(
      inTab(find.byKey(const ValueKey<String>('manga_page_turn_follow_drag'))),
      findsOneWidget,
    );

    await tester.tap(
      find.byKey(const ValueKey<String>('manga_page_turn_animation_cover')),
    );
    await tester.pumpAndSettle();
    expect(writes.last.animation, MangaPageAnimation.cover);

    await tester.tap(
      find.byKey(const ValueKey<String>('manga_page_turn_speed_slow')),
    );
    await tester.pumpAndSettle();
    expect(writes.last.speed, PageTurnAnimationSpeed.slow);
    expect(writes.last.animation, MangaPageAnimation.cover);

    // 淡入淡出：跟手与效果无关，开关仍在（BUG-3624）；速度保留。
    await tester.tap(
      find.byKey(const ValueKey<String>('manga_page_turn_animation_fade')),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('manga_page_turn_follow_drag')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('manga_page_turn_speed')),
      findsOneWidget,
    );
    // 无动画：速度收起，跟手开关仍在。
    await tester.tap(
      find.byKey(const ValueKey<String>('manga_page_turn_animation_none')),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('manga_page_turn_speed')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey<String>('manga_page_turn_follow_drag')),
      findsOneWidget,
    );
    expect(writes.last.animation, MangaPageAnimation.none);
    expect(tester.takeException(), isNull);
  });
  testWidgets('swipe page-turn sensitivity slider writes the global setting '
      'on release (R721ZgWVSB)', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(400, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final List<MangaPageTurnSettings> writes = <MangaPageTurnSettings>[];
    await tester.pumpWidget(
      host(
        MangaReaderSettingsSheet(
          globalDefaults: const MangaReaderPreferences(),
          overrides: const <String, Object?>{},
          onChanged: (Map<String, Object?> next) async {},
          pageTurn: const MangaPageTurnSettings(followDrag: false),
          onPageTurnChanged: (MangaPageTurnSettings v) async => writes.add(v),
        ),
        width: null,
      ),
    );
    await tester.pumpAndSettle();
    final Finder row = find.byKey(
      const ValueKey<String>('manga_swipe_page_turn_sensitivity'),
    );
    expect(row, findsOneWidget);
    AdaptiveSettingsSliderRow slider() =>
        tester.widget<AdaptiveSettingsSliderRow>(row);
    expect(slider().value, kMangaSwipePageTurnSensitivityDefault);
    expect(slider().min, kMangaSwipePageTurnSensitivityMin);
    expect(slider().max, kMangaSwipePageTurnSensitivityMax);

    // 拖动中只改草稿（读数跟手），不写偏好。
    slider().onChanged(2.2);
    await tester.pump();
    expect(writes, isEmpty);
    expect(slider().readout, '2.2');

    // 松手写一次，其余翻页设置原样带上。
    slider().onChangeEnd!(2.2);
    await tester.pumpAndSettle();
    expect(writes, hasLength(1));
    expect(writes.single.swipeSensitivity, closeTo(2.2, 1e-9));
    expect(writes.single.followDrag, isFalse);
    expect(slider().value, closeTo(2.2, 1e-9));
    expect(tester.takeException(), isNull);
  });
}
