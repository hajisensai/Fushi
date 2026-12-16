import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/theme_notifier.dart'
    show buildFushiFallbackTheme;
import 'package:fushi/src/platform/platform_providers.dart';
import 'package:fushi/src/platform/platform_services.dart';
import 'package:fushi/src/second_screen/panel/companion/companion_context_panels.dart';
import 'package:fushi/src/second_screen/panel/companion/companion_panel_session.dart';
import 'package:fushi/src/second_screen/panel/companion/companion_shell.dart';
import 'package:fushi/src/second_screen/second_screen_pipe.dart';
import 'package:fushi/src/utils/adaptive/legacy_design_compat.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart'
    show FushiFocusRoot;
import 'package:fushi/src/utils/components/fushi_focus_ring.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/anki/anki_view_model.dart'
    show attachLookupEventRecorder;

/// The second-screen panel in companion mode.
///
/// Runs the popup's AppModel (theme, locale, dictionary popup settings) like
/// the game stream panel; everything else it shows comes from the main
/// engine through the panel's [channel] ([CompanionPanelSession]).
Future<void> runCompanionPanel(MethodChannel channel) async {
  // The relay answers whether it took each message: a lost one fails its
  // request instead of leaving it waiting forever.
  final SecondScreenPipe pipe = SecondScreenPipe(
    post: (String raw) => channel.invokeMethod<bool>('send', raw),
    spillDirectory: Directory(
      '${secondScreenCompanionSpillRoot().path}'
      '${Platform.pathSeparator}panel',
    ),
  );
  final CompanionPanelSession session = CompanionPanelSession(send: pipe.send);
  void receive(String raw) => pipe.receive(
    raw,
    session.receive,
    (Object error, StackTrace stack) =>
        debugPrint('[Fushi-second-screen] bad message: $error $stack'),
  );
  channel.setMethodCallHandler((MethodCall call) async {
    if (call.method == 'message') receive(call.arguments as String);
    return null;
  });

  final PlatformServices platformServices =
      PlatformServices.forCurrentPlatform();
  final ProviderContainer container = ProviderContainer(
    overrides: [
      platformServicesProvider.overrideWithValue(platformServices),
      companionPanelSessionProvider.overrideWith((Ref ref) => session),
    ],
  );
  // 本引擎画出的查词结果（弹窗 / 面板）结束时写查词事件（spec 2026-12-11「实现契约 B」）。
  attachLookupEventRecorder(container);
  // Start loading preferences (theme, palette, language) right away: the app
  // paints its first themed frame once they are in
  // ([AppModel.isAppearanceReady]), so nothing may queue in front of it.
  unawaited(container.read(appProvider).initialiseForDictionaryPopup());
  runApp(
    UncontrolledProviderScope(
      container: container,
      child: const CompanionPanelApp(),
    ),
  );

  // Messages that reached the activity before this point, then ask the main
  // engine for everything again.
  final List<String> backlog =
      await channel.invokeListMethod<String>('listen') ?? const <String>[];
  backlog.forEach(receive);
  await session.start();
}

/// Companion panel root: the user's theme and language, reloaded whenever the
/// main process changes preferences.
///
/// Only a plain surface is painted before the AppModel has loaded them
/// ([AppModel.isAppearanceReady], early in its initialisation): painting the
/// seed-colour fallback first showed the default blue for seconds after every
/// panel start. Only when initialisation failed does the fallback theme show.
class CompanionPanelApp extends ConsumerStatefulWidget {
  const CompanionPanelApp({this.home, super.key});

  /// The shell (tests pass their own); defaults to [CompanionShell] with
  /// the module panels.
  final Widget? home;

  @override
  ConsumerState<CompanionPanelApp> createState() => _CompanionPanelAppState();
}

class _CompanionPanelAppState extends ConsumerState<CompanionPanelApp>
    with StateResourceScope<CompanionPanelApp> {
  bool _reloading = false;
  bool _reloadAgain = false;

  @override
  void initState() {
    super.initState();
    ownSubscription(
      ref
          .read(companionPanelSessionProvider)
          .prefsChanges
          .listen((_) => unawaited(_reloadPrefs())),
    );
  }

  /// The main process changed preferences: reload them the way the warm
  /// `:popup` does (one version read, a full reload only when something
  /// changed), then drop state derived from them. One reload at a time; a
  /// ping during one runs it once more.
  Future<void> _reloadPrefs() async {
    final AppModel appModel = ref.read(appProvider);
    // Not up yet: the initialisation reads the current preferences.
    if (!appModel.isInitialised) return;
    if (_reloading) {
      _reloadAgain = true;
      return;
    }
    _reloading = true;
    try {
      do {
        _reloadAgain = false;
        try {
          final bool changed = await ref
              .read(popupDictionaryEntryProvider)
              .refreshForWarmDictionaryPopup();
          if (!changed || !mounted) continue;
          final String tag = appModel.appLocale.toLanguageTag();
          if (tag != LocaleSettings.currentLocale.languageTag) {
            LocaleSettings.setLocaleRaw(tag);
          }
          setState(() {});
        } on Exception catch (error, stack) {
          ErrorLogService.instance.log(
            'CompanionPanelApp.reloadPrefs',
            error,
            stack,
          );
        }
      } while (_reloadAgain && mounted);
    } finally {
      _reloading = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final AppModel appModel = ref.watch(appProvider);
    final ThemeData fallback = buildFushiFallbackTheme(
      WidgetsBinding.instance.platformDispatcher.platformBrightness,
    );
    if (!appModel.isAppearanceReady) {
      if (appModel.initError == null) {
        // Preferences are still loading (a fraction of a second): a plain
        // surface for the system brightness, which matches the starting
        // window. An empty frame would show the Flutter view's black between
        // the (light) starting window and the app theme.
        return ColoredBox(color: fallback.colorScheme.surface);
      }
      // The initialisation failed: there are no preferences to read, the
      // shell shows the error on the fallback appearance.
      return _app(
        locale: null,
        theme: fallback,
        darkTheme: null,
        themeMode: ThemeMode.light,
        supportedLocales: const <Locale>[Locale('en')],
      );
    }
    return _app(
      locale: appModel.appLocale,
      theme: appModel.themeNotifier.theme,
      darkTheme: appModel.themeNotifier.darkTheme,
      themeMode: appModel.themeNotifier.themeMode,
      supportedLocales: appModel.locales.values,
    );
  }

  Widget _app({
    required Locale? locale,
    required ThemeData theme,
    required ThemeData? darkTheme,
    required ThemeMode themeMode,
    required Iterable<Locale> supportedLocales,
  }) {
    // Most strings read the global `t`, which does not rebuild on a language
    // change: remount the app on one (like the main app's root).
    return KeyedSubtree(
      key: ValueKey<String>(
        'companion-locale-${locale?.toLanguageTag() ?? ''}',
      ),
      child: TranslationProvider(
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: theme,
          darkTheme: darkTheme,
          themeMode: themeMode,
          locale: locale,
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          supportedLocales: supportedLocales,
          // The panel is drivable by controller (R1 held on the top
          // screen's controller, S6): the same directional focus engine and
          // focus ring as the main app's focus navigation.
          builder: (BuildContext context, Widget? child) => FushiFocusRoot(
            child: FushiFocusRing(
              child: LegacyDesignCompatibility(
                child: FushiGlassScope(child: child ?? const SizedBox.shrink()),
              ),
            ),
          ),
          home:
              widget.home ??
              CompanionShell(contextPanels: companionContextPanels),
        ),
      ),
    );
  }
}
