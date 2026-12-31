import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/pages/implementations/shortcut_settings_page.dart';
import 'package:fushi/src/shortcuts/global_navigation.dart';
import 'package:fushi/src/shortcuts/input_binding.dart';
import 'package:fushi/src/shortcuts/mouse_binding_dispatch.dart'
    show MouseBindingDispatch;
import 'package:fushi/src/shortcuts/shortcut_action.dart';
import 'package:fushi/src/shortcuts/shortcut_labels.dart';
import 'package:fushi/src/shortcuts/shortcut_registry.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/memory_prefs.dart';
import '../helpers/test_platform_services.dart';

class _SettingsAppModel extends AppModel {
  _SettingsAppModel() : super(testPlatformServices()) {
    wirePreferencesForTesting(fixedTestPrefs());
    themeNotifier = _SettingsThemeNotifier();
    shortcutRegistry.loadDefaults(TargetPlatform.windows);
  }

  @override
  ModuleVisibility get moduleVisibility => ModuleVisibility.all(
    isWindows: true,
    isDesktop: true,
    isIOS: false,
    isAndroid: false,
  );

  @override
  Future<void> saveShortcutRegistry() async {}

  @override
  void wirePreferencesForTesting(PreferencesRepository prefsRepo) =>
      super.wirePreferencesForTesting(
        prefsRepo is _SettingsPrefs ? prefsRepo : _SettingsPrefs(prefsRepo),
      );
}

class _SettingsPrefs extends PreferencesRepository {
  _SettingsPrefs(super.base) : super.sharing();

  @override
  bool get appExternalHotkeysEnabled => false;

  @override
  bool get lookupPageEscapeMinimizesWindow => false;
}

class _SettingsThemeNotifier extends Fake implements ThemeNotifier {
  @override
  double get appUiScale => 1.0;
}

void main() {
  declareMemoryMediaSourceDb();

  setUp(() {
    LocaleSettings.setLocale(AppLocale.en);
    MouseBindingDispatch.resetForTest();
  });

  tearDown(() {
    MouseBindingDispatch.resetForTest();
  });

  FushiShortcutRegistry registryWithMouseBackOnGlobalBack() {
    final FushiShortcutRegistry registry = FushiShortcutRegistry()
      ..loadDefaults(TargetPlatform.windows);
    final ShortcutBindingSet old = registry.bindingsFor(
      ShortcutAction.globalBack,
    );
    registry.updateBinding(
      ShortcutAction.globalBack,
      old.copyWith(mouseBindings: const <MouseBinding>[MouseBinding(3)]),
    );
    return registry;
  }

  Future<void> pressMouseButtonAt(
    WidgetTester tester,
    Offset position,
    int buttons,
  ) async {
    final TestGesture gesture = await tester.startGesture(
      position,
      buttons: buttons,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await gesture.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
  }

  testWidgets('编辑对话框录制侧键时认领指针：外层 globalBack 绑了 Mouse3 也不会弹出页面', (
    WidgetTester tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    tester.view.physicalSize = const Size(1200, 1800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    try {
      final FushiShortcutRegistry registry =
          registryWithMouseBackOnGlobalBack();
      final GlobalKey<NavigatorState> navKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        TranslationProvider(
          child: wrapWithGlobalNavigation(
            navigatorKey: navKey,
            registry: registry,
            child: MaterialApp(
              navigatorKey: navKey,
              home: const Scaffold(body: Text('home-root')),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      navKey.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) => Scaffold(
            body: Center(
              child: ShortcutBindingEditDialog(
                action: ShortcutAction.videoDismissDict,
                registry: registry,
                initial: const ShortcutBindingSet(),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(ShortcutBindingEditDialog), findsOneWidget);

      await tester.tap(find.byKey(const Key('shortcut_add_mouse')));
      await tester.pumpAndSettle();
      final Finder captureRegion = find.byKey(
        const Key('shortcut_mouse_capture_region'),
      );
      expect(captureRegion, findsOneWidget);

      await pressMouseButtonAt(
        tester,
        tester.getCenter(captureRegion),
        kBackMouseButton,
      );

      // 外层 globalBack 不得把本页 pop 掉；由于 Mouse3 与 globalBack 冲突，对话框应弹出
      // 冲突确认或保持在屏上继续录制，路由仍在栈顶。
      expect(
        find.byType(ShortcutBindingEditDialog),
        findsOneWidget,
        reason: '录制侧键必须经 dispatchClaimedMouseAction 认领，不能被外层 globalBack 弹出页面',
      );
      expect(
        find.text(t.shortcut_conflict(s: ShortcutAction.globalBack.label)),
        findsWidgets,
      );
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('快捷键设置页行内录制侧键时认领指针：外层 globalBack 绑了 Mouse3 也不会退出设置页', (
    WidgetTester tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    tester.view.physicalSize = const Size(1280, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    try {
      final _SettingsAppModel appModel = _SettingsAppModel();
      final ShortcutBindingSet old = appModel.shortcutRegistry.bindingsFor(
        ShortcutAction.globalBack,
      );
      appModel.shortcutRegistry.updateBinding(
        ShortcutAction.globalBack,
        old.copyWith(mouseBindings: const <MouseBinding>[MouseBinding(3)]),
      );

      final GlobalKey<NavigatorState> navKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        ProviderScope(
          overrides: <Override>[appProvider.overrideWith((Ref _) => appModel)],
          child: TranslationProvider(
            child: wrapWithGlobalNavigation(
              navigatorKey: navKey,
              registry: appModel.shortcutRegistry,
              child: MaterialApp(
                navigatorKey: navKey,
                theme: buildFushiThemeData(
                  scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
                  textTheme: Typography.material2021().black,
                  glassDesign: false,
                ),
                builder: (BuildContext context, Widget? child) =>
                    FushiGlassScope(child: child!),
                home: const Scaffold(body: Text('home-root')),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      navKey.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) =>
              const ShortcutSettingsPage(initialScope: ShortcutScope.video),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(ShortcutSettingsPage), findsOneWidget);

      // 切到「鼠标」设备分段。
      await tester.tap(find.text(t.shortcut_device_mouse));
      await tester.pumpAndSettle();

      // 点开「视频 › 关闭词典」行进入行内录制。
      final Finder dismissRow = find.text(t.shortcut_action_video_dismiss_dict);
      await tester.scrollUntilVisible(
        dismissRow,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(dismissRow);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      final Finder recorder = find.byKey(const Key('shortcut_record_region'));
      expect(recorder, findsOneWidget);

      await pressMouseButtonAt(
        tester,
        tester.getCenter(recorder),
        kBackMouseButton,
      );

      // 页面未被外层 globalBack pop，且成功进入内联冲突条。
      expect(
        find.byType(ShortcutSettingsPage),
        findsOneWidget,
        reason: '行内录制器按下侧键必须认领指针，不能被外层 globalBack 退出设置页',
      );
      expect(
        find.byKey(const ValueKey<String>('shortcut-conflict-strip')),
        findsOneWidget,
      );
      expect(
        find.text(t.shortcut_conflict(s: ShortcutAction.globalBack.label)),
        findsOneWidget,
      );
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('按键反查录制侧键时认领指针：外层 globalBack 绑了 Mouse3 也不会退出设置页', (
    WidgetTester tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    tester.view.physicalSize = const Size(1280, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    try {
      final _SettingsAppModel appModel = _SettingsAppModel();
      final ShortcutBindingSet old = appModel.shortcutRegistry.bindingsFor(
        ShortcutAction.globalBack,
      );
      appModel.shortcutRegistry.updateBinding(
        ShortcutAction.globalBack,
        old.copyWith(mouseBindings: const <MouseBinding>[MouseBinding(3)]),
      );

      final GlobalKey<NavigatorState> navKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        ProviderScope(
          overrides: <Override>[appProvider.overrideWith((Ref _) => appModel)],
          child: TranslationProvider(
            child: wrapWithGlobalNavigation(
              navigatorKey: navKey,
              registry: appModel.shortcutRegistry,
              child: MaterialApp(
                navigatorKey: navKey,
                theme: buildFushiThemeData(
                  scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
                  textTheme: Typography.material2021().black,
                  glassDesign: false,
                ),
                builder: (BuildContext context, Widget? child) =>
                    FushiGlassScope(child: child!),
                home: const Scaffold(body: Text('home-root')),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      navKey.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) =>
              const ShortcutSettingsPage(initialScope: ShortcutScope.video),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(ShortcutSettingsPage), findsOneWidget);

      await tester.tap(find.byKey(const Key('shortcut_key_search_button')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      final Finder capture = find.byKey(
        const ValueKey<String>('shortcut-key-search-capture'),
      );
      expect(capture, findsOneWidget);

      await pressMouseButtonAt(
        tester,
        tester.getCenter(capture),
        kBackMouseButton,
      );

      expect(
        find.byType(ShortcutSettingsPage),
        findsOneWidget,
        reason: '按键反查捕获侧键必须认领指针，不能被外层 globalBack 退出设置页',
      );
      expect(
        find.byKey(const ValueKey<String>('shortcut-key-filter')),
        findsOneWidget,
      );
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}
