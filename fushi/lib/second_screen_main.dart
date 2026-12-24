import 'dart:async';

import 'package:flutter/services.dart';
import 'package:fushi_platform/fushi_channels.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/diagnostics/fushi_binding.dart'
    show FushiSecondaryWidgetsFlutterBinding;
import 'package:fushi/src/engine_bindings.dart';
import 'package:fushi/src/restricted/full/install_restricted_features.dart';
import 'package:fushi/src/startup/top_level_error_hooks.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart'
    show dictionaryPopupWebViewUsesHybridComposition;
import 'package:fushi/src/second_screen/panel/companion_panel_app.dart';
import 'package:fushi/src/second_screen/panel/game_stream_panel_app.dart';
import 'package:fushi/src/second_screen/second_screen_host.dart';
import 'package:fushi/src/reader/reader_engine_bundle.dart';

/// Entry point of the panel on the second display (Android
/// `SecondScreenActivity`, process `:second_screen`).
///
/// The panel's mode is fixed per launch (a new mode is a new panel): the game
/// stream's lookup panel, or the companion.
@pragma('vm:entry-point')
void secondScreenMain() {
  // 本 isolate 跑在哪个 Android 引擎上：清单派生的 isSupported 按它回答。
  declareFushiAndroidEngine(FushiAndroidEngine.secondScreen);
  runZonedGuarded<Future<void>>(
    () async {
      FushiSecondaryWidgetsFlutterBinding.ensureInitialized();
      installTopLevelErrorHooks(
        onPlatformError: (Object error, StackTrace stack) => false,
      );
      // This engine never runs main(): install the engine host bindings
      // (data roots, log sink...) here, like popupMain (BUG-4940).
      installEntryPointHostBindings();
      installRestrictedFeatures();
      // 伴屏查词页的词典 WebView 同步读阅读器 JS 引擎源码（选区 / 光标脚本），先装好。
      await ReaderEngineAssets.preload();
      // Same as popupMain: the dictionary WebView uses texture-layer hybrid
      // composition, which keeps the raster thread separate.
      dictionaryPopupWebViewUsesHybridComposition = false;

      const MethodChannel channel = FushiChannels.secondScreen;
      final SecondScreenPanelMode mode = secondScreenPanelModeOf(
        await channel.invokeMapMethod<String, Object?>('launchInfo'),
      );
      switch (mode) {
        case SecondScreenPanelMode.gameStream:
          await runGameStreamPanel(channel);
        case SecondScreenPanelMode.companion:
          await runCompanionPanel(channel);
      }
    },
    topLevelZoneErrorHandler((Object exception, StackTrace stack) {
      debugPrint('[Fushi-second-screen] uncaught: $exception\n$stack');
    }),
  );
}

/// The mode in the panel's `launchInfo`. The main process only launches
/// modes it knows, so anything else is a broken launch and throws.
SecondScreenPanelMode secondScreenPanelModeOf(Map<String, Object?>? info) {
  final Object? raw = info?['mode'];
  final SecondScreenPanelMode? mode = SecondScreenPanelMode.fromWire(raw);
  if (mode == null) {
    throw StateError('second screen panel launched without a mode: $raw');
  }
  return mode;
}
