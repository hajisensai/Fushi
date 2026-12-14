import 'dart:io';

import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/platform/platform_providers.dart';
import 'package:fushi/src/media/audiobook/audiobook_controller.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/media/audiobook/audiobook_bridge.dart';
import 'package:fushi/src/media/audiobook/audiobook_play_bar.dart';
import 'package:fushi/src/reader/reader_navigation_widgets.dart';
import 'package:fushi/src/reader/reader_panel_chrome_kit.dart';
import 'package:fushi/src/media/audiobook/reader_quick_settings_sheet.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi/src/settings/theme_preset_card.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi_core/fushi_core.dart';

import 'package:fushi/src/media/media_source.dart';
import '../../helpers/test_platform_services.dart';
import '../../helpers/glass_unwrap.dart';
import '../../helpers/theme_fixture.dart';

AppModel _testAppModel({FushiDatabase? database}) {
  final FushiDatabase db =
      database ??
      FushiDatabase.forTesting(DatabaseConnection(NativeDatabase.memory()));
  final ThemeNotifier themeNotifier = ThemeNotifier(db, () => const TextTheme())
    ..loadFromPrefsSnapshot(<String, String>{
      'design_system': PrefCodec.encode('material'),
      'app_theme_key': PrefCodec.encode('system-theme'),
      'brightness_mode': PrefCodec.encode('system'),
      'custom_theme_seed': PrefCodec.encode(0xFF1F4959),
    });
  // 阅读器快捷设置里已有在 visible/value 里读偏好的条目（查词瞬时滚动步长），
  // 生产路径抽屉只在 initialise() 之后打开、偏好必已就绪；夹具同样装上。
  final PreferencesRepository prefsRepo = PreferencesRepository(db);
  final Directory tmpDir = Directory.systemTemp.createTempSync(
    'fushi_play_bar_theme_chip_',
  );
  final AppModel appModel = AppModel(testPlatformServices())
    ..themeNotifier = themeNotifier
    ..wireLocalAudioForTesting(prefsRepo: prefsRepo, databaseDirectory: tmpDir);
  // 快捷设置里的阅读器条目读来源偏好：来源接同一份库（生产由 AppModel 的库会话接上）。
  MediaSource.setDatabase(db);
  addTearDown(() async {
    MediaSource.clearDatabase(db);
    themeNotifier.dispose();
    await db.close();
    tmpDir.deleteSync(recursive: true);
  });
  return appModel;
}

void main() {
  for (final bool lyricsMode in <bool>[false, true]) {
    testWidgets('320 宽${lyricsMode ? '歌词' : '正文'}设置主题下可切换日间、跟随系统和夜间', (
      WidgetTester tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(320, 720));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final FushiDatabase db = FushiDatabase.forTesting(
        DatabaseConnection(NativeDatabase.memory()),
      );
      final AppModel model = _testAppModel(database: db);
      final ReaderSettings? previousSettings = ReaderFushiSource.readerSettings;
      final VoidCallback? previousLive =
          ReaderFushiSource.onSettingsChangedLive;
      ReaderFushiSource.readerSettings = ReaderSettings(db)
        ..applyPrefsSnapshot(const <String, String>{});
      int liveChanges = 0;
      int styleChanges = 0;
      int themeChanges = 0;
      ReaderFushiSource.onSettingsChangedLive = () => liveChanges++;
      addTearDown(() {
        ReaderFushiSource.readerSettings = previousSettings;
        ReaderFushiSource.onSettingsChangedLive = previousLive;
      });

      await tester.pumpWidget(
        ProviderScope(
          overrides: <Override>[
            platformServicesProvider.overrideWithValue(testPlatformServices()),
            appProvider.overrideWith((Ref ref) => model),
          ],

          child: MaterialApp(
            theme: ThemeData(useMaterial3: true),
            home: Scaffold(
              body: Align(
                alignment: Alignment.centerRight,
                child: SizedBox(
                  width: 272,
                  child: Consumer(
                    builder: (context, ref, _) => ReaderQuickSettingsSheet(
                      controller: null,
                      toc: const [],
                      readerProgress: const (1, 3),
                      onJumpSection: (_, __) async {},
                      onExitReader: () {},
                      ref: ref,
                      isFushiReader: true,
                      lyricsMode: lyricsMode,
                      // 主题与明暗住在「主题与字体」页（歌词模式默认落「歌词模式」页）。
                      initialSideSheetTab: 'appearance',
                      presentation:
                          ReaderQuickSettingsPresentation.sideSheetAppearance,
                      onStyleChanged: () async => styleChanges++,
                      onThemeChanged: () async => themeChanges++,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final Finder brightnessRow = find.byWidgetPredicate(
        (Widget widget) =>
            widget is AdaptiveSettingsSegmentedRow<String> &&
            widget.title == t.dark_mode,
      );
      expect(brightnessRow, findsOneWidget);
      expect(
        tester.getTopLeft(brightnessRow).dy,
        greaterThan(tester.getTopLeft(find.text(t.reader_theme)).dy),
      );
      // 272 宽抽屉里三段图标条放不进行宽 55%，按分段行的唯一判据
      // （settingsSegmentedPlacement）换到标题下方并撑满整行：整条须完整落在
      // 抽屉内（左侧保留 48px 点外关闭区），三个选项都能直接点到。
      final Finder strip = find.descendant(
        of: brightnessRow,
        matching: find.byWidgetPredicate((Widget w) => w is SegmentedButton),
      );
      // 2026-10 M3E 主题预设卡（FushiThemePresetCard）比旧色块高得多，720 高的
      // 视窗里「明暗」行被推到首屏以下——像用户一样先滚到它。
      await tester.ensureVisible(strip);
      await tester.pumpAndSettle();
      expect(strip.hitTestable(), findsOneWidget);
      expect(tester.getRect(strip).left, greaterThanOrEqualTo(48));
      expect(tester.getRect(strip).right, lessThanOrEqualTo(320));

      const List<String> order = <String>['light', 'system', 'dark'];
      for (final (String, String) choice in <(String, String)>[
        ('dark', t.dark_mode_dark),
        ('light', t.dark_mode_light),
        ('system', t.dark_mode_system),
      ]) {
        final int liveBefore = liveChanges;
        final int styleBefore = styleChanges;
        final int themeBefore = themeChanges;
        // 三段等宽（轨道内边距 4）：点选中项所在那一段的中心。
        final Rect track = tester.getRect(strip).deflate(4);
        final double cell = track.width / order.length;
        await tester.tapAt(
          Offset(
            track.left + cell * (order.indexOf(choice.$1) + 0.5),
            track.center.dy,
          ),
        );
        await tester.pumpAndSettle();

        expect(model.themeNotifier.brightnessMode, choice.$1);
        expect(
          await db.getPref('brightness_mode'),
          PrefCodec.encode(choice.$1),
        );
        expect(
          tester
              .widget<AdaptiveSettingsSegmentedRow<String>>(brightnessRow)
              .selected,
          choice.$1,
        );
        expect(
          ReaderFushiSource.instance.readerTheme,
          model.themeNotifier.appThemeKey,
        );
        expect(liveChanges, greaterThan(liveBefore));
        expect(styleChanges, styleBefore + 1);
        expect(themeChanges, themeBefore + 1);
        expect(tester.takeException(), isNull);
      }
    });
  }

  testWidgets('手机 320 宽设置抽屉复用布局显示内容且无溢出', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final AppModel model = _testAppModel();
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          platformServicesProvider.overrideWithValue(testPlatformServices()),
          appProvider.overrideWith((Ref ref) => model),
        ],

        child: MaterialApp(
          theme: ThemeData(useMaterial3: true),
          home: Scaffold(
            body: Align(
              alignment: Alignment.centerRight,
              // 与真实路由一致，320 宽窗口保留 48px 的点外关闭区域。
              child: SizedBox(
                width: 272,
                child: Consumer(
                  builder: (context, ref, _) => ReaderQuickSettingsSheet(
                    controller: null,
                    toc: const [],
                    readerProgress: const (1, 3),
                    onJumpSection: (_, __) async {},
                    onExitReader: () {},
                    ref: ref,
                    isFushiReader: true,
                    presentation:
                        ReaderQuickSettingsPresentation.sideSheetAppearance,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text(t.reader_theme), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('fushi_side_sheet_tabs')),
      findsOneWidget,
    );
    final Finder close = find.byKey(
      const ValueKey<String>('fushi_side_sheet_close'),
    );
    expect(tester.getRect(close).right, lessThanOrEqualTo(320));

    // 272 宽放不下全部页签时进入「前 N 段 + 更多」溢出档：「查词」页签可能
    // 收进末尾的「更多」菜单，从菜单里同样能切过去。
    final Finder tabs = find.byKey(
      const ValueKey<String>('fushi_side_sheet_tabs'),
    );
    final Finder lookupTab = find.descendant(
      of: tabs,
      matching: find.text(t.settings_destination_lookup),
    );
    if (lookupTab.hitTestable().evaluate().isEmpty) {
      await tester.tap(
        find.descendant(of: tabs, matching: find.byIcon(Icons.expand_more)),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(t.settings_destination_lookup).last);
    } else {
      await tester.tap(lookupTab);
    }
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text(t.auto_read_on_lookup), findsOneWidget);
  });

  testWidgets('audiobook play bar keeps lyrics mode out of bottom bar', (
    tester,
  ) async {
    final controller = AudiobookPlayerController();
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AudiobookPlayBar(controller: controller, onOpenSettings: () {}),
        ),
      ),
    );

    expect(find.byIcon(Icons.lyrics), findsNothing);
    expect(find.byIcon(Icons.auto_stories), findsNothing);
  });

  testWidgets('in-book settings sheet uses adaptive settings rows', (
    tester,
  ) async {
    // 窄窗：< 640 走单列内联 + push（本用例的语义）。宽窗 master-detail 由
    // 单独的 wide 用例覆盖。
    await tester.binding.setSurfaceSize(const Size(420, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          platformServicesProvider.overrideWithValue(testPlatformServices()),
          appProvider.overrideWith((Ref ref) => _testAppModel()),
        ],

        child: MaterialApp(
          theme: ThemeData(useMaterial3: true),
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) => ReaderQuickSettingsSheet(
                controller: null,
                toc: const [],
                readerProgress: const (1, 3),
                onJumpSection: (_, __) async {},
                onExitReader: () {},
                ref: ref,
                isFushiReader: true,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.byType(AdaptiveSettingsNavigationRow), findsWidgets);
    // TODO-725（手机/窄窗折叠）：主页只剩「进度 + 分类导航行 + 动作行」。
    // TODO-802：外观分类整组删除，主页不再有「外观」导航行。
    expect(find.text(t.settings_destination_appearance), findsNothing);
    expect(find.text(t.section_layout), findsOneWidget);
    expect(find.text(t.settings_destination_reading_controls), findsOneWidget);
    expect(find.text(t.settings_destination_lookup), findsOneWidget);
    expect(find.text(t.section_navigation), findsOneWidget);
    // 主页不渲染内联「排版设置」卡标题 / 主题选择器 / 字号步进（都在 layout 子页）。
    expect(find.text(t.display_settings), findsNothing);
    expect(find.text(t.reader_theme), findsNothing);
    // 2026-10 M3E：主题色卡由 FushiSchemeSwatch 换成预设卡 FushiThemePresetCard。
    expect(find.byType(FushiThemePresetCard), findsNothing);
    expect(find.text(t.reader_font_size), findsNothing);
    expect(find.byType(ListTile), findsNothing);

    await tester.ensureVisible(find.text(t.settings_destination_lookup));
    await tester.tap(find.text(t.settings_destination_lookup));
    await tester.pumpAndSettle();

    expect(find.text(t.auto_read_on_lookup), findsOneWidget);
    expect(find.text(t.pause_on_lookup), findsOneWidget);

    await tester.tap(find.byIcon(FushiIcons.back));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text(t.section_layout));
    await tester.tap(find.text(t.section_layout));
    await tester.pumpAndSettle();

    // TODO-802：主题选择器并入「布局与显示」子页顶部（外观组已删）。
    expect(find.text(t.reader_theme), findsOneWidget);
    expect(find.byType(FushiThemePresetCard), findsWidgets);
    // TODO-774：字号/行高（schema 投影）也在 layout 子页。
    expect(find.text(t.reader_font_size), findsOneWidget);
    expect(find.text(t.reader_line_height), findsOneWidget);
    // TODO-725：翻页/滚动（view_mode）现归「布局与显示」组，进 layout 子页可见。
    expect(find.text(t.reader_view_mode_label), findsOneWidget);
    // Schema-projected segmented items render as AdaptiveSettingsSegmentedRow
    // with the renderer's erased <Object> type arg, not the bespoke <String>.
    expect(find.byType(AdaptiveSettingsSegmentedRow<Object>), findsWidgets);
    expect(find.byType(AdaptiveSettingsStepperRow), findsWidgets);
    expect(find.byType(ListTile), findsNothing);
  });

  // BUG-2166 批：桌面 ッツ 形态把书内设置从「宽窗 master-detail」改成了左右
  // 抽屉（2026-09-27 起有声书面板在手机上也走侧栏，路由由
  // reader_quick_settings_sheet_static_test 的源码守卫钉住）。原来这两条测试是
  // 直接 pump ReaderQuickSettingsSheet 绕过路由、硬造了一个生产里不存在的组合。
  //
  // 这里把它们换成对**新形态**的覆盖（此前 sideSheet* 在 test/ 下零覆盖）。BUG-096 的「固定头 + 可滚内容」原
  // 不变式另有 master_detail_settings_sheet_test 与
  // video_player_settings_master_detail_guard_test 两处仍在守。
  testWidgets('桌面「设置」抽屉：三组标签页同屏、无 push 返回箭头', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          platformServicesProvider.overrideWithValue(testPlatformServices()),
          appProvider.overrideWith((Ref ref) => _testAppModel()),
        ],

        child: MaterialApp(
          theme: ThemeData(useMaterial3: true),
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) => ReaderQuickSettingsSheet(
                controller: null,
                toc: const [],
                readerProgress: const (1, 3),
                onJumpSection: (_, __) async {},
                onExitReader: () {},
                ref: ref,
                isFushiReader: true,
                presentation:
                    ReaderQuickSettingsPresentation.sideSheetAppearance,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    // 「设置」抽屉：标题下一条标签栏把分类摊平同屏切换（导航 / 有声书不在这里，
    // 它们各有自己的 presentation），默认落在第一组「布局显示」上。不再用分段条。
    expect(find.byType(FushiSegmentedStrip<String>), findsNothing);
    final TabBar tabBar = tester.widget<TabBar>(
      glassUnwrap<TabBar>(
        find.descendant(
          of: find.byKey(const ValueKey<String>('fushi_side_sheet_tabs')),
          matching: find.byType(TabBar),
        ),
      ),
    );
    // 2026-10 侧板重设计：按任务分组（主题与字体 / 排版 / 翻页与手势 / 有声书 /
    // 查词），默认落「主题与字体」。
    expect(tabBar.tabs, hasLength(5));
    expect(tabBar.controller!.index, 0);
    expect(find.text(t.reader_panel_tab_appearance), findsWidgets);
    // 导航分类被排除（它是 sideSheetNavigation 的地盘）。
    expect(find.text(t.reading_progress), findsNothing);
    // 抽屉是同屏切换、没有 push：既无返回箭头，也不该出现带 chevron 的导航行
    // （歌词模式那一行是唯一例外，它在 layout 组末尾且是「切模式」而非 push）。
    expect(find.byIcon(FushiIcons.back), findsNothing);
    // 默认组即 layout：主题行直接可见，不需要再点一层。
    expect(find.text(t.reader_theme), findsOneWidget);
    expect(find.byType(AdaptiveSettingsSegmentedRow<Object>), findsWidgets);
  });

  testWidgets('桌面「设置」抽屉：恢复记住的标签页，点击 / 滑动切换都回写', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final List<String> changes = <String>[];
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          platformServicesProvider.overrideWithValue(testPlatformServices()),
          appProvider.overrideWith((Ref ref) => _testAppModel()),
        ],

        child: MaterialApp(
          theme: ThemeData(useMaterial3: true),
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) => ReaderQuickSettingsSheet(
                controller: null,
                toc: const [],
                readerProgress: const (1, 3),
                onJumpSection: (_, __) async {},
                onExitReader: () {},
                ref: ref,
                isFushiReader: true,
                initialSideSheetTab: 'lookup',
                onSideSheetTabChanged: changes.add,
                presentation:
                    ReaderQuickSettingsPresentation.sideSheetAppearance,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 上次停在「查词」：直接落在该页，不回写。
    expect(find.text(t.auto_read_on_lookup), findsOneWidget);
    expect(find.text(t.reader_theme), findsNothing);
    expect(changes, isEmpty);

    // 点击标签：动画开始 / 结束两次通知只回写一次。
    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey<String>('fushi_side_sheet_tabs')),
        matching: find.text(t.reader_panel_tab_appearance),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text(t.reader_theme), findsOneWidget);
    expect(find.text(t.auto_read_on_lookup), findsNothing);
    expect(changes, <String>['appearance']);

    // 向左滑到下一页「排版」。
    await tester.fling(
      find.byKey(
        const PageStorageKey<String>('fushi_side_sheet_tab_appearance'),
      ),
      const Offset(-600, 0),
      2000,
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text(t.reader_theme), findsNothing);
    expect(changes, <String>['appearance', 'layout']);
  });

  testWidgets('reader exit is deferred and only scheduled once', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(420, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    int exitCount = 0;
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          platformServicesProvider.overrideWithValue(testPlatformServices()),
          appProvider.overrideWith((Ref ref) => _testAppModel()),
        ],

        child: MaterialApp(
          theme: ThemeData(useMaterial3: true),
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) => ReaderQuickSettingsSheet(
                controller: null,
                toc: const [],
                readerProgress: const (1, 3),
                onJumpSection: (_, __) async {},
                onExitReader: () {
                  exitCount += 1;
                },
                ref: ref,
                isFushiReader: true,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    await tester.ensureVisible(find.text(t.action_exit));
    final Finder exitButton = find.ancestor(
      of: find.text(t.action_exit),
      matching: find.byType(InkWell),
    );
    expect(exitButton, findsOneWidget);
    final Offset exitButtonCenter = tester.getCenter(exitButton);
    await tester.tapAt(exitButtonCenter);
    await tester.tapAt(exitButtonCenter);

    expect(exitCount, 0);

    await tester.pump();
    expect(exitCount, 1);

    await tester.pump();
    expect(exitCount, 1);
  });

  testWidgets('桌面「导航」抽屉：标题栏固定，章节内容独立滚动（BUG-096 语义）', (tester) async {
    // 原用例锁的是宽窗 master-detail 的「左父菜单不跟着右详情滚」。BUG-2166 批
    // 把那个形态删了（宽窗一律走抽屉），BUG-096 的外壳级不变式仍由
    // master_detail_settings_sheet_test / video_player_settings_master_detail
    // 两处守着。这里把同一条语义搬到新宿主：抽屉的标题栏是固定头，内容区滚动
    // 时它必须纹丝不动。
    await tester.binding.setSurfaceSize(const Size(1000, 760));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          platformServicesProvider.overrideWithValue(testPlatformServices()),
          appProvider.overrideWith((Ref ref) => _testAppModel()),
        ],

        child: MaterialApp(
          theme: ThemeData(useMaterial3: true),
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) => ReaderQuickSettingsSheet(
                controller: null,
                toc: const [],
                readerProgress: const (1, 3),
                onJumpSection: (_, __) async {},
                onExitReader: () {},
                ref: ref,
                isFushiReader: true,
                presentation:
                    ReaderQuickSettingsPresentation.sideSheetNavigation,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final Finder header = find.text(t.section_navigation);
    expect(header, findsOneWidget, reason: '导航抽屉必须有固定标题栏');
    final Offset headerBefore = tester.getTopLeft(header);

    // 在内容区向上拖：内容滚动，标题栏不得跟着走。
    await tester.dragFrom(const Offset(850, 500), const Offset(0, -160));
    await tester.pump();

    expect(
      tester.getTopLeft(header),
      headerBefore,
      reason: '抽屉标题栏必须固定，不能跟随内容一块滚（BUG-096 语义）',
    );
  });

  testWidgets('in-book navigation lists avoid legacy Material tiles', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          platformServicesProvider.overrideWithValue(testPlatformServices()),
          appProvider.overrideWith((Ref ref) => _testAppModel()),
        ],

        child: MaterialApp(
          theme: ThemeData(useMaterial3: true),
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) => ReaderQuickSettingsSheet(
                controller: null,
                toc: const [
                  TtuTocEntry(index: 0, label: 'Opening'),
                  TtuTocEntry(index: 1, label: 'Chapter 1'),
                ],
                readerProgress: const (1, 2),
                onJumpSection: (_, __) async {},
                onExitReader: () {},
                ref: ref,
                favoriteSentences: [
                  FavoriteSentence(
                    text: 'A highlighted sentence from the current book.',
                    bookTitle: 'Current Book',
                    chapterLabel: 'Chapter 1',
                    sectionIndex: 1,
                    normCharOffset: 120,
                    createdAt: DateTime(2026, 5, 25, 12),
                  ),
                ],
                onJumpToFavorite: (_) async {},
                onDeleteFavorite: (_) async {},
                isFushiReader: true,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    await tester.ensureVisible(find.text(t.section_navigation));
    await tester.tap(find.text(t.section_navigation));
    await tester.pumpAndSettle();

    expect(find.text('Opening'), findsOneWidget);
    expect(find.textContaining('A highlighted sentence'), findsOneWidget);
    expect(find.byType(ListTile), findsNothing);
    expect(find.byType(ExpansionTile), findsNothing);
    // 2026-10 导航重做：目录是 M3E 分层行（ReaderTocRow），收藏是引文卡。
    expect(find.byType(ReaderTocRow), findsWidgets);
    expect(find.byType(ReaderQuoteCard), findsWidgets);
  });
}
