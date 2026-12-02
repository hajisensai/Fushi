import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/theme_notifier.dart'
    show buildFushiFallbackTheme;
import 'package:fushi/src/pages/implementations/game_stream_companion_page.dart';
import 'package:fushi/src/platform/platform_providers.dart';
import 'package:fushi/src/platform/platform_services.dart';
import 'package:fushi/src/sync/game_stream_companion_bridge.dart';
import 'package:fushi/src/utils/adaptive/legacy_design_compat.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';

/// The second-screen panel in game stream mode: the stream's lookup panel.
///
/// Runs the popup's AppModel (theme, dictionary popup settings, Anki field
/// mapping) for the dictionary WebView; everything the panel shows comes from
/// the stream page through the panel's [channel].
@writesSyncKernelTable
Future<void> runGameStreamPanel(MethodChannel channel) async {
  // The relay answers whether it took each message: a lost one fails its
  // request instead of leaving it waiting forever.
  final SecondScreenPipe pipe = SecondScreenPipe(
    post: (String raw) => channel.invokeMethod<bool>('send', raw),
    spillDirectory: Directory(
      '${gameStreamCompanionSpillRoot().path}'
      '${Platform.pathSeparator}panel',
    ),
  );
  final GameStreamCompanionController controller =
      GameStreamCompanionController(send: pipe.send);
  void receive(String raw) => pipe.receive(
    raw,
    controller.link.receive,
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
    overrides: [platformServicesProvider.overrideWithValue(platformServices)],
  );
  runApp(
    UncontrolledProviderScope(
      container: container,
      child: GameStreamCompanionApp(controller: controller),
    ),
  );

  // Messages that reached the activity before this point, then ask the
  // stream page for everything again.
  final List<String> backlog =
      await channel.invokeListMethod<String>('listen') ?? const <String>[];
  backlog.forEach(receive);
  await controller.link.send(const GameStreamCompanionReady());

  unawaited(container.read(appProvider).initialiseForDictionaryPopup());
}

class GameStreamCompanionApp extends ConsumerWidget {
  const GameStreamCompanionApp({required this.controller, super.key});

  final GameStreamCompanionController controller;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppModel appModel = ref.watch(appProvider);
    // Until the AppModel is up the line already shows (fallback theme); the
    // dictionary needs the user's popup settings and waits.
    if (!appModel.isInitialised) {
      return _app(
        theme: buildFushiFallbackTheme(
          WidgetsBinding.instance.platformDispatcher.platformBrightness,
        ),
        darkTheme: null,
        themeMode: ThemeMode.light,
        dictionaryReady: false,
      );
    }
    return _app(
      theme: appModel.theme,
      darkTheme: appModel.darkTheme,
      themeMode: appModel.themeMode,
      dictionaryReady: true,
    );
  }

  Widget _app({
    required ThemeData theme,
    required ThemeData? darkTheme,
    required ThemeMode themeMode,
    required bool dictionaryReady,
  }) {
    // The dictionary popup reads its strings through the slang provider.
    return TranslationProvider(
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: theme,
        darkTheme: darkTheme,
        themeMode: themeMode,
        builder: (BuildContext context, Widget? child) =>
            LegacyDesignCompatibility(
              child: FushiGlassScope(child: child ?? const SizedBox.shrink()),
            ),
        home: GameStreamCompanionPage(
          controller: controller,
          dictionaryReady: dictionaryReady,
        ),
      ),
    );
  }
}
