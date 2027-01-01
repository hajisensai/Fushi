import 'dart:io';

import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/reader/reader_panel_chrome_kit.dart';
import 'package:fushi/src/platform/platform_providers.dart';
import 'package:fushi/src/media/audiobook/reader_quick_settings_sheet.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi/src/utils/adaptive/legacy_design_compat.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi_core/fushi_core.dart';

import '../helpers/test_platform_services.dart';
import '../helpers/theme_fixture.dart';

/// 2026-10 阅读设置侧板：「歌词模式」专属分页——歌词模式下置首、按任务分三组、
/// 版式与边距默认折叠，「当前行高亮色」开关真写穿偏好并触发实时样式更新。
Future<AppModel> _testAppModel(WidgetTester tester, FushiDatabase db) async {
  final ThemeNotifier themeNotifier = ThemeNotifier(db, () => const TextTheme())
    ..loadFromPrefsSnapshot(<String, String>{
      'design_system': PrefCodec.encode('material'),
      'app_theme_key': PrefCodec.encode('system-theme'),
      'brightness_mode': PrefCodec.encode('system'),
      'custom_theme_seed': PrefCodec.encode(0xFF1F4959),
    });
  // 查词页的 schema 项可见性读 prefsRepo：给一份真实偏好仓库。
  final PreferencesRepository prefsRepo = PreferencesRepository(db);
  await tester.runAsync(prefsRepo.loadFromDb);
  final Directory tempDir = Directory.systemTemp.createTempSync('fushi_lyr_');
  final AppModel appModel = AppModel(testPlatformServices())
    ..wireLocalAudioForTesting(prefsRepo: prefsRepo, databaseDirectory: tempDir)
    ..wireDatabaseForTesting(db)
    ..themeNotifier = themeNotifier;
  addTearDown(() async {
    themeNotifier.dispose();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    await db.close();
  });
  return appModel;
}

void main() {
  testWidgets('歌词模式：歌词页置首、三组控件、版式默认折叠、高亮色写穿偏好', (WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final FushiDatabase db = FushiDatabase.forTesting(
      DatabaseConnection(NativeDatabase.memory()),
    );
    final AppModel model = await _testAppModel(tester, db);
    final ReaderSettings? previous = ReaderFushiSource.readerSettings;
    ReaderFushiSource.readerSettings = ReaderSettings(db)
      ..applyPrefsSnapshot(const <String, String>{});
    addTearDown(() => ReaderFushiSource.readerSettings = previous);
    int styleChanges = 0;

    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          platformServicesProvider.overrideWithValue(testPlatformServices()),
          appProvider.overrideWith((Ref ref) => model),
        ],

        child: MaterialApp(
          theme: ThemeData(useMaterial3: true),
          // 与生产三个入口同一装配：歌词高亮色的 flutter_colorpicker 仍是旧 SDK
          // Material（hex 输入框要旧 Material 祖先），靠根上的兼容桥读到主题。
          builder: (BuildContext context, Widget? child) =>
              LegacyDesignCompatibility(child: child!),
          home: Scaffold(
            body: Consumer(
              builder: (BuildContext context, WidgetRef ref, _) =>
                  ReaderQuickSettingsSheet(
                    controller: null,
                    toc: const [],
                    readerProgress: const (1, 3),
                    onJumpSection: (_, __) async {},
                    onExitReader: () {},
                    ref: ref,
                    isFushiReader: true,
                    lyricsMode: true,
                    onToggleLyricsMode: () {},
                    presentation:
                        ReaderQuickSettingsPresentation.sideSheetAppearance,
                    onStyleChanged: () async => styleChanges++,
                    onThemeChanged: () async {},
                  ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final ReaderPanelTabs<int> tabBar = tester.widget<ReaderPanelTabs<int>>(
      find.descendant(
        of: find.byKey(const ValueKey<String>('fushi_side_sheet_tabs')),
        matching: find.byType(ReaderPanelTabs<int>),
      ),
    );
    expect(tabBar.selected, 0);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey<String>('fushi_side_sheet_tabs')),
        matching: find.text(t.lyrics_mode),
      ),
      findsOneWidget,
      reason: '歌词模式下「歌词模式」页置首并默认选中',
    );
    expect(
      find.text(t.reader_panel_tab_layout),
      findsNothing,
      reason: '歌词页不读正文排版项',
    );

    // 模式切换行 + 三组。
    expect(
      find.byKey(const ValueKey<String>('fushi_lyrics_mode_toggle')),
      findsOneWidget,
    );
    expect(find.text(t.reader_panel_lyrics_section_text), findsOneWidget);
    expect(find.text(t.lyrics_font_size), findsOneWidget);
    expect(find.text(t.lyrics_text_color), findsOneWidget);
    expect(find.text(t.lyrics_highlight_color), findsOneWidget);
    expect(find.text(t.lyrics_blur), findsOneWidget);

    // 版式与边距默认折叠：边距行不入树，点标题展开。
    expect(find.text(t.margin_top), findsNothing);
    await tester.tap(find.text(t.reader_panel_lyrics_section_layout));
    await tester.pumpAndSettle();
    expect(find.text(t.margin_top), findsOneWidget);
    expect(find.text(t.lyrics_vertical_writing), findsOneWidget);

    // 当前行高亮色：开 = 写入不透明自定义色并触发实时样式更新；关 = 回哨兵 0。
    expect(ReaderFushiSource.instance.lyricsHighlightColor, 0);
    final Finder highlightSwitch = find.descendant(
      of: find.byKey(const ValueKey<String>('reader_lyrics_highlight_color')),
      matching: find.byWidgetPredicate((Widget w) => w is Switch),
    );
    await tester.ensureVisible(highlightSwitch.first);
    await tester.tap(highlightSwitch.first);
    await tester.pumpAndSettle();
    final int stored = ReaderFushiSource.instance.lyricsHighlightColor;
    expect(stored, isNot(0));
    expect(stored >>> 24, 0xFF, reason: '高亮色强制不透明');
    expect(styleChanges, greaterThan(0));

    await tester.tap(highlightSwitch.first);
    await tester.pumpAndSettle();
    expect(ReaderFushiSource.instance.lyricsHighlightColor, 0);

    // 逐字跟读渐变：默认开，关掉写穿偏好并触发实时样式更新。
    expect(ReaderFushiSource.instance.lyricsSweep, isTrue);
    final Finder sweepSwitch = find.descendant(
      of: find.byKey(const ValueKey<String>('reader_lyrics_sweep')),
      matching: find.byWidgetPredicate((Widget w) => w is Switch),
    );
    final int before = styleChanges;
    await tester.ensureVisible(sweepSwitch.first);
    await tester.tap(sweepSwitch.first);
    await tester.pumpAndSettle();
    expect(ReaderFushiSource.instance.lyricsSweep, isFalse);
    expect(styleChanges, greaterThan(before));
    expect(tester.takeException(), isNull);
  });

  testWidgets('有声书设置：当前句高亮组（底色 / 字色 / 逐字渐变）写穿偏好', (WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final FushiDatabase db = FushiDatabase.forTesting(
      DatabaseConnection(NativeDatabase.memory()),
    );
    final AppModel model = await _testAppModel(tester, db);
    final ReaderSettings? previous = ReaderFushiSource.readerSettings;
    ReaderFushiSource.readerSettings = ReaderSettings(db)
      ..applyPrefsSnapshot(const <String, String>{});
    addTearDown(() => ReaderFushiSource.readerSettings = previous);
    int styleChanges = 0;

    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          platformServicesProvider.overrideWithValue(testPlatformServices()),
          appProvider.overrideWith((Ref ref) => model),
        ],

        child: MaterialApp(
          theme: ThemeData(useMaterial3: true),
          builder: (BuildContext context, Widget? child) =>
              LegacyDesignCompatibility(child: child!),
          home: Scaffold(
            body: Consumer(
              builder: (BuildContext context, WidgetRef ref, _) =>
                  ReaderQuickSettingsSheet(
                    controller: null,
                    toc: const [],
                    readerProgress: const (1, 3),
                    onJumpSection: (_, __) async {},
                    onExitReader: () {},
                    ref: ref,
                    isFushiReader: true,
                    // 2026-10-09（#2024）起有声书面板不再有「设置」子页签，高亮组在
                    // 「阅读设置 › 有声书」页（与阅读器快捷键同一入口：直开 audiobook 子页）。
                    initialSubPage: 'audiobook',
                    onStyleChanged: () async => styleChanges++,
                    onThemeChanged: () async {},
                  ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(t.audiobook_highlight_section), findsOneWidget);
    Finder switchIn(String key) => find.descendant(
      of: find.byKey(ValueKey<String>(key)),
      matching: find.byWidgetPredicate((Widget w) => w is Switch),
    );

    // 底色：关 → 偏好落 false。
    expect(ReaderFushiSource.instance.audioHighlightBackground, isTrue);
    await tester.tap(switchIn('reader_audio_highlight_background').first);
    await tester.pumpAndSettle();
    expect(ReaderFushiSource.instance.audioHighlightBackground, isFalse);

    // 字色：开 → 写入不透明颜色；关 → 回哨兵 0。
    expect(ReaderFushiSource.instance.audioHighlightTextColor, 0);
    await tester.tap(switchIn('reader_audio_highlight_text_color').first);
    await tester.pumpAndSettle();
    final int stored = ReaderFushiSource.instance.audioHighlightTextColor;
    expect(stored, isNot(0));
    expect(stored >>> 24, 0xFF);
    await tester.tap(switchIn('reader_audio_highlight_text_color').first);
    await tester.pumpAndSettle();
    expect(ReaderFushiSource.instance.audioHighlightTextColor, 0);

    // 逐字渐变也在这一组。
    await tester.ensureVisible(switchIn('reader_lyrics_sweep').first);
    await tester.tap(switchIn('reader_lyrics_sweep').first);
    await tester.pumpAndSettle();
    expect(ReaderFushiSource.instance.lyricsSweep, isFalse);
    expect(styleChanges, greaterThanOrEqualTo(4));
    expect(tester.takeException(), isNull);
  });

  testWidgets('书籍模式：没有有声书时不出歌词页，默认落「主题与字体」并有实时预览', (WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final FushiDatabase db = FushiDatabase.forTesting(
      DatabaseConnection(NativeDatabase.memory()),
    );
    final AppModel model = await _testAppModel(tester, db);
    final ReaderSettings? previous = ReaderFushiSource.readerSettings;
    ReaderFushiSource.readerSettings = ReaderSettings(db)
      ..applyPrefsSnapshot(const <String, String>{});
    addTearDown(() => ReaderFushiSource.readerSettings = previous);

    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          platformServicesProvider.overrideWithValue(testPlatformServices()),
          appProvider.overrideWith((Ref ref) => model),
        ],

        child: MaterialApp(
          theme: ThemeData(useMaterial3: true),
          // 与生产三个入口同一装配：歌词高亮色的 flutter_colorpicker 仍是旧 SDK
          // Material（hex 输入框要旧 Material 祖先），靠根上的兼容桥读到主题。
          builder: (BuildContext context, Widget? child) =>
              LegacyDesignCompatibility(child: child!),
          home: Scaffold(
            body: Consumer(
              builder: (BuildContext context, WidgetRef ref, _) =>
                  ReaderQuickSettingsSheet(
                    controller: null,
                    toc: const [],
                    readerProgress: const (1, 3),
                    onJumpSection: (_, __) async {},
                    onExitReader: () {},
                    ref: ref,
                    isFushiReader: true,
                    onToggleLyricsMode: () {},
                    readerPaperColors: () => (
                      bg: const Color(0xFFF2E8D5),
                      fg: const Color(0xFF333333),
                    ),
                    presentation:
                        ReaderQuickSettingsPresentation.sideSheetAppearance,
                    onStyleChanged: () async {},
                    onThemeChanged: () async {},
                  ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    // 没有有声书（controller null）且不在歌词模式：歌词页不出现。
    expect(
      find.descendant(
        of: find.byKey(const ValueKey<String>('fushi_side_sheet_tabs')),
        matching: find.text(t.lyrics_mode),
      ),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey<String>('reader_settings_preview')),
      findsOneWidget,
    );
    expect(find.text(t.reader_theme), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('「查词」页顶上钉着弹窗预览，往下滚也不走，小节里不再重复一份', (WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final FushiDatabase db = FushiDatabase.forTesting(
      DatabaseConnection(NativeDatabase.memory()),
    );
    final AppModel model = await _testAppModel(tester, db);
    final ReaderSettings? previous = ReaderFushiSource.readerSettings;
    ReaderFushiSource.readerSettings = ReaderSettings(db)
      ..applyPrefsSnapshot(const <String, String>{});
    addTearDown(() => ReaderFushiSource.readerSettings = previous);
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          platformServicesProvider.overrideWithValue(testPlatformServices()),
          appProvider.overrideWith((Ref ref) => model),
        ],
        child: MaterialApp(
          theme: ThemeData(useMaterial3: true),
          builder: (BuildContext context, Widget? child) =>
              LegacyDesignCompatibility(child: child!),
          home: Scaffold(
            body: Consumer(
              builder: (BuildContext context, WidgetRef ref, _) =>
                  ReaderQuickSettingsSheet(
                    controller: null,
                    toc: const [],
                    readerProgress: const (1, 3),
                    onJumpSection: (_, __) async {},
                    onExitReader: () {},
                    ref: ref,
                    isFushiReader: true,
                    presentation:
                        ReaderQuickSettingsPresentation.sideSheetAppearance,
                    onStyleChanged: () async {},
                    onThemeChanged: () async {},
                  ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final Finder page = find.byKey(
      const PageStorageKey<String>('fushi_side_sheet_tab_lookup'),
    );
    final Finder tab = find.descendant(
      of: find.byKey(const ValueKey<String>('fushi_side_sheet_tabs')),
      matching: find.text(t.settings_destination_lookup),
    );
    await tester.ensureVisible(tab);
    await tester.pumpAndSettle();
    await tester.tap(tab);
    await tester.pumpAndSettle();
    expect(page, findsOneWidget);
    final Finder preview = find.byKey(
      const ValueKey<String>('lookup_popup_size_preview'),
    );
    expect(preview, findsOneWidget);
    final Rect before = tester.getRect(preview);
    await tester.drag(page, const Offset(0, -400));
    await tester.pumpAndSettle();
    expect(tester.getRect(preview), before);
    expect(tester.takeException(), isNull);
  });
}
