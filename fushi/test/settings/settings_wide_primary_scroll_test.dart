// BUG（见 docs/bugs 里的 settings-shared-scroll-controller）：桌面宽屏设置主从里，
// 首页给每个 tab 包的那层全平台继承的 PrimaryScrollController 被左栏分类列表与
// 右栏正文里没写 controller 的滚动视图同时认领 → 一个 controller 挂两个
// ScrollPosition，app 的常驻拇指 Scrollbar 在帧回调 / 淡入校验里反复报
// 「The provided ScrollController is attached to more than one ScrollPosition」。
//
// 修在共用的两栏版面 [MaterialSupportingPaneLayout] 上：辅助窗格（supporting）
// 整体不认页面主滚动控制器，主滚动只归主窗格。这里挂与首页 tab 同口径的全平台
// PrimaryScrollController + app 的滚动条主题，Windows 平台，MD3 与 Apple 两套，
// 覆盖「搜索中」（右栏是搜索结果）与逐个切换全部顶层分类两条路径：
// 不许有 FlutterError，树里任何一个 ScrollController 都只能挂一个滚动视图。
import 'dart:io';

import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/media/audiobook/tts/tts_two_pane_layout.dart';
import 'package:fushi/src/platform/platform_providers.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_home_page.dart';
import 'package:fushi/src/settings/settings_kit.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_m3e_misc_themes.dart';
import 'package:fushi/src/utils/components/fushi_scrollbar.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:material_ui/material_ui.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../helpers/memory_prefs.dart';
import '../helpers/test_platform_services.dart';
import '../helpers/theme_fixture.dart';

class _WideScrollAppModel extends AppModel {
  _WideScrollAppModel(this._dir) : super(testPlatformServices()) {
    wirePreferencesForTesting(fixedTestPrefs());
  }

  final Directory _dir;

  @override
  Locale get appLocale => const Locale('en', 'US');

  @override
  Directory get appDirectory => _dir;

  @override
  Directory get temporaryDirectory => _dir;

  @override
  PackageInfo get packageInfo => PackageInfo(
    appName: 'Fushi',
    packageName: 'jp.fushi.test',
    version: '1.0.0',
    buildNumber: '1',
  );
}

Future<AppModel> _buildAppModel() async {
  final FushiDatabase db = FushiDatabase.forTesting(
    DatabaseConnection(NativeDatabase.memory()),
  );
  addTearDown(db.close);
  final PreferencesRepository prefsRepo = PreferencesRepository(db);
  await prefsRepo.loadFromDb();
  final Directory tempDir = Directory.systemTemp.createTempSync(
    'fushi_settings_wide_scroll_',
  );
  addTearDown(() {
    try {
      tempDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  final ThemeNotifier themeNotifier = ThemeNotifier(db, () => const TextTheme())
    ..loadFromPrefsSnapshot(<String, String>{
      'design_system': PrefCodec.encode('auto'),
      'app_theme_key': PrefCodec.encode('system-theme'),
      'brightness_mode': PrefCodec.encode('light'),
      'custom_theme_seed': PrefCodec.encode(0xFF1F4959),
    });
  addTearDown(themeNotifier.dispose);

  final AppModel appModel = _WideScrollAppModel(tempDir)
    ..themeNotifier = themeNotifier
    ..wireLocalAudioForTesting(prefsRepo: prefsRepo, databaseDirectory: tempDir)
    ..wireDatabaseForTesting(db);
  // 搜索会建全部设置项，词典页的几项要读词典仓库（生产由 initialise 装载）。
  await appModel.dictRepo.loadFromDb();
  return appModel;
}

/// 与首页 tab 承载同一口径（home_page.dart 给每个 tab 包的那层）：全平台继承的
/// [PrimaryScrollController]——桌面上没写 controller 的竖向滚动视图也会挂上它；
/// 滚动行为与滚动条主题（常驻拇指）与 app 一致，Scrollbar 的校验路径同真 app。
Widget _wrap(
  AppModel appModel,
  ScrollController tabController, {
  required bool apple,
}) {
  final ColorScheme scheme = ColorScheme.fromSeed(
    seedColor: const Color(0xFF1F4959),
  );
  return ProviderScope(
    overrides: <Override>[
      appProvider.overrideWith((Ref ref) => appModel),
      platformServicesProvider.overrideWithValue(testPlatformServices()),
    ],
    child: TranslationProvider(
      child: MaterialApp(
        scrollBehavior: const FushiScrollBehavior(),
        theme: ThemeData(
          useMaterial3: true,
          colorScheme: scheme,
          scrollbarTheme: fushiM3eScrollbarTheme(cs: scheme, eink: false),
          extensions: <ThemeExtension<dynamic>>[
            FushiGlassTheme(FushiGlassMaterial.off, glassDesign: apple),
          ],
        ),
        home: Scaffold(
          body: PrimaryScrollController(
            controller: tabController,
            automaticallyInheritForPlatforms: TargetPlatform.values.toSet(),
            child: const SettingsHomePage(embedded: true),
          ),
        ),
      ),
    ),
  );
}

/// 树里被多个滚动视图同时认领的 ScrollController（每条 = 认领者的祖先链摘要）。
List<String> _sharedControllers(WidgetTester tester) {
  final Map<ScrollController, List<ScrollableState>> byController =
      <ScrollController, List<ScrollableState>>{};
  for (final ScrollableState state in tester.stateList<ScrollableState>(
    find.byType(Scrollable, skipOffstage: false),
  )) {
    final ScrollController? controller = state.widget.controller;
    if (controller == null) continue;
    (byController[controller] ??= <ScrollableState>[]).add(state);
  }
  final List<String> shared = <String>[];
  byController.forEach((
    ScrollController controller,
    List<ScrollableState> states,
  ) {
    if (states.length < 2) return;
    final List<String> owners = <String>[
      for (final ScrollableState state in states) _ancestry(state.context),
    ];
    shared.add('${states.length} scroll views: ${owners.join('  ||  ')}');
  });
  return shared;
}

String _ancestry(BuildContext context) {
  final List<String> chain = <String>[];
  context.visitAncestorElements((Element element) {
    final String name = element.widget.runtimeType.toString();
    if (!name.startsWith('_')) chain.add(name);
    return chain.length < 8;
  });
  return chain.join(' < ');
}

dynamic _navList(WidgetTester tester) => find
    .byWidgetPredicate(
      (Widget w) =>
          w.runtimeType.toString() == 'Md3SettingsNavList' ||
          w.runtimeType.toString() == 'GlassSettingsSidebarList',
    )
    .evaluate()
    .single
    .widget;

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  for (int i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// 断言做完后主动卸载：drift `.watch()` 的 StreamQueryStore 在 ProviderScope
/// dispose 时排一个零时长 Timer，留到测试结束会撞 `!timersPending` 不变式。
Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(Duration.zero);
  await tester.pump(const Duration(milliseconds: 10));
}

void main() {
  setUp(() => LocaleSettings.setLocale(AppLocale.en));

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('window_manager'), null);
  });

  // 共用两栏版面这一层的不变式（与设置页无关的最小复现）：外层全平台继承的
  // 页面主滚动控制器只归主窗格 / 内容栏，辅助窗格 / 侧栏里没写 controller 的
  // 滚动视图认领不到它。
  final Map<String, Widget Function(Widget side, Widget main)> layouts =
      <String, Widget Function(Widget side, Widget main)>{
        'MaterialSupportingPaneLayout': (Widget side, Widget main) =>
            MaterialSupportingPaneLayout(
              supportingSide: SupportingPaneSide.start,
              minSplitWidth: 600,
              supportingWidth: 300,
              supporting: side,
              primary: main,
            ),
        'TtsTwoPaneLayout': (Widget side, Widget main) => TtsTwoPaneLayout(
          sidebar: side,
          sidebarFooter: const SizedBox(height: 8),
          content: main,
        ),
      };
  for (final MapEntry<String, Widget Function(Widget, Widget)> layout
      in layouts.entries) {
    testWidgets('${layout.key}：页面主滚动控制器只归主窗格', (WidgetTester tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1400, 900);
      addTearDown(tester.view.reset);
      final ScrollController page = ScrollController();
      addTearDown(page.dispose);
      Widget list(String key) => ListView(
        key: ValueKey<String>(key),
        children: <Widget>[
          for (int i = 0; i < 60; i++) SizedBox(height: 40, child: Text('$i')),
        ],
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PrimaryScrollController(
              controller: page,
              automaticallyInheritForPlatforms: TargetPlatform.values.toSet(),
              child: layout.value(list('side'), list('main')),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(_sharedControllers(tester), isEmpty);
      expect(page.positions.length, 1);
      final ScrollableState owner = tester.state<ScrollableState>(
        find.descendant(
          of: find.byKey(const ValueKey<String>('main')),
          matching: find.byType(Scrollable),
        ),
      );
      expect(identical(owner.position, page.position), isTrue);
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
  }

  for (final bool apple in <bool>[false, true]) {
    final String design = apple ? 'Apple' : 'MD3';

    testWidgets('$design 桌面宽屏搜索中：搜索结果与左栏分类列表不共用 tab 主滚动控制器', (
      WidgetTester tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1400, 900);
      addTearDown(tester.view.reset);
      final ScrollController tabController = ScrollController();
      addTearDown(tabController.dispose);
      final AppModel appModel = await _buildAppModel();

      await tester.pumpWidget(_wrap(appModel, tabController, apple: apple));
      await _settle(tester);
      // 前提：确实是宽屏主从，且桌面滚动行为给滚动视图配了 Scrollbar。
      expect(find.byType(MaterialSupportingPaneLayout), findsOneWidget);

      await tester.enterText(find.byType(EditableText).first, 'language');
      await _settle(tester);
      // 前提：右栏换成了带结果的搜索结果视图（自带滚动）。
      expect(find.byType(SettingsSearchResultsView), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(SettingsSearchResultsView),
          matching: find.byType(Scrollable),
        ),
        findsOneWidget,
      );

      expect(tester.takeException(), isNull);
      expect(_sharedControllers(tester), isEmpty);
      // tab 主滚动只归主窗格：唯一的 position 是搜索结果那一个。
      expect(tabController.positions.length, 1);
      final ScrollableState owner = tester
          .stateList<ScrollableState>(find.byType(Scrollable))
          .singleWhere(
            (ScrollableState s) =>
                identical(s.position, tabController.position),
          );
      expect(
        find.ancestor(
          of: find.byWidget(owner.widget),
          matching: find.byType(SettingsSearchResultsView),
        ),
        findsOneWidget,
      );
      await _unmount(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

    // 逐个分类扫一遍只钉「共享」这一根因条件（与平台无关：全平台继承的
    // PrimaryScrollController 在哪个平台都被认领）。不挂 Windows 变体：桌面上
    // 「制卡」页会真去探 AnkiConnect，假时钟里等不到。
    testWidgets('$design 宽屏逐个切换全部顶层分类：没有 ScrollController 挂多个滚动视图', (
      WidgetTester tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1400, 900);
      addTearDown(tester.view.reset);
      final ScrollController tabController = ScrollController();
      addTearDown(tabController.dispose);
      final AppModel appModel = await _buildAppModel();

      await tester.pumpWidget(_wrap(appModel, tabController, apple: apple));
      await _settle(tester);
      _expectNoScrollControllerError(tester, 'initial');
      expect(_sharedControllers(tester), isEmpty);

      final List<SettingsDestination> destinations =
          (_navList(tester).destinations as List<dynamic>)
              .cast<SettingsDestination>();
      expect(destinations.length, greaterThan(10));
      for (final SettingsDestination destination in destinations) {
        _navList(tester).onDestinationSelected(destination.id);
        await _settle(tester);
        _expectNoScrollControllerError(tester, destination.title);
        expect(
          _sharedControllers(tester),
          isEmpty,
          reason: '切到「${destination.title}」后每个 ScrollController 只能挂一个滚动视图',
        );
      }
      await _unmount(tester);
    });
  }
}

/// 这一步若有报错，不能是滚动控制器 / 滚动位置那一类（与本守卫无关的版面溢出等
/// 另有归属，这里只取走不算）。
void _expectNoScrollControllerError(WidgetTester tester, String step) {
  final String error = tester.takeException()?.toString() ?? '';
  expect(
    error,
    isNot(anyOf(contains('ScrollPosition'), contains('ScrollController'))),
    reason: '切到「$step」时不该报滚动控制器错误',
  );
}
