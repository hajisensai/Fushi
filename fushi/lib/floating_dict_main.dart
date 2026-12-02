import 'dart:async';

import 'package:fushi_core/fushi_core.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/diagnostics/fushi_binding.dart'
    show FushiSecondaryWidgetsFlutterBinding;
import 'package:fushi/src/utils/adaptive/legacy_design_compat.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi/src/engine_bindings.dart';
import 'package:fushi/src/startup/top_level_error_hooks.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/theme_notifier.dart'
    show buildFushiFallbackTheme;
import 'package:fushi/src/pages/implementations/floating_dict_page.dart';
import 'package:fushi/src/pages/implementations/popup_dictionary_loading_view.dart';
import 'package:fushi/src/startup/startup_splash_mark.dart' show DelayedReveal;
import 'package:fushi/src/platform/platform_services.dart';
import 'package:fushi/src/reader/reader_engine_bundle.dart';
import 'package:fushi/src/platform/platform_providers.dart';
import 'package:fushi/src/utils/adaptive/fushi_page_backdrop.dart'
    show withoutFushiPageBackdrop;
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';

const _overlayChannel = MethodChannel('app.fushi.reader/floating_overlay');

@pragma('vm:entry-point')
@writesSyncKernelTable
void floatingDictMain() {
  runZonedGuarded<Future<void>>(
    () async {
      FushiSecondaryWidgetsFlutterBinding.ensureInitialized();
      installTopLevelErrorHooks(
        onFlutterError: FlutterError.presentError,
        onPlatformError: (Object error, StackTrace stack) => false,
      );
      // 不跑 main() 的 entry point 自己装宿主装配（BUG-4940）。
      installEntryPointHostBindings();
      // 查词弹窗的 WebView 同步读阅读器 JS 引擎源码（选区 / 光标脚本），runApp 前装好。
      await ReaderEngineAssets.preload();

      final platformServices = PlatformServices.forCurrentPlatform();
      final container = ProviderContainer(
        overrides: [
          platformServicesProvider.overrideWithValue(platformServices),
        ],
      );
      final appModel = container.read(appProvider);

      runApp(
        UncontrolledProviderScope(
          container: container,
          child: const FloatingDictApp(channel: _overlayChannel),
        ),
      );

      unawaited(appModel.initialiseForDictionaryPopup());
    },
    topLevelZoneErrorHandler((Object exception, StackTrace stack) {
      debugPrint('[Fushi-floatingDict] uncaught: $exception\n$stack');
    }),
  );
}

class FloatingDictApp extends ConsumerStatefulWidget {
  const FloatingDictApp({required this.channel, super.key});
  final MethodChannel channel;

  @override
  ConsumerState<FloatingDictApp> createState() => _FloatingDictAppState();
}

class _FloatingDictAppState extends ConsumerState<FloatingDictApp> {
  String? _pendingSearch;

  @override
  void initState() {
    super.initState();
    widget.channel.setMethodCallHandler(_handleCall);
  }

  @override
  void dispose() {
    widget.channel.setMethodCallHandler(null);
    super.dispose();
  }

  Future<dynamic> _handleCall(MethodCall call) async {
    switch (call.method) {
      case 'searchTerm':
        final String term = call.arguments as String? ?? '';
        if (term.trim().isNotEmpty) {
          setState(() => _pendingSearch = term.trim());
        }
        return null;
      default:
        return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final appModel = ref.watch(appProvider);

    if (!appModel.isInitialised) {
      // 冷启动占位：快于揭示阈值什么都不画（窗口保持透明）；慢了才在窗口中央
      // 淡入与系统查词弹窗同一枚 M3E 加载胶囊（兜底主题，用户主题此时还没加载）。
      final ThemeData fallbackTheme = withoutFushiPageBackdrop(
        buildFushiFallbackTheme(
          WidgetsBinding.instance.platformDispatcher.platformBrightness,
        ),
      );
      return MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: fallbackTheme,
        home: ColoredBox(
          color: Colors.transparent,
          child: Center(
            child: DelayedReveal(
              delay: kPopupLoadingRevealDelay,
              child: PopupDictionaryLoadingPill(
                colorScheme: fallbackTheme.colorScheme,
              ),
            ),
          ),
        ),
      );
    }

    return MaterialApp(
      debugShowCheckedModeBanner: false,
      // 与 popup_main 同一口径：有书内覆盖主题用它，否则用用户真实主题
      // （主题色 / 自定义主题 / 墨水屏 / 组件主题都跟着走）。以前这里写死默认
      // 种子色现造一份裸 ThemeData，悬浮词典因此无视用户的主题设置。
      // 透明浮窗不垫页面背景层（底色 + 形状），见 [withoutFushiPageBackdrop]。
      theme: withoutFushiPageBackdrop(
        appModel.overrideDictionaryTheme ?? appModel.theme,
      ),
      darkTheme: appModel.overrideDictionaryTheme != null
          ? null
          : withoutFushiPageBackdrop(appModel.darkTheme),
      themeMode: appModel.overrideDictionaryTheme != null
          ? ThemeMode.light
          : appModel.themeMode,
      // 独立 entry point 不经主 app 的根作用域：玻璃设计系统的组件配色 / 渲染
      // 档位在这里自己挂（结构恒定，MD3 下也挂，见 [FushiGlassScope]）。
      builder: (BuildContext context, Widget? child) =>
          LegacyDesignCompatibility(
            child: FushiGlassScope(child: child ?? const SizedBox.shrink()),
          ),
      home: FloatingDictPage(
        channel: widget.channel,
        pendingSearch: _pendingSearch,
        onSearchConsumed: () => setState(() => _pendingSearch = null),
      ),
    );
  }
}
