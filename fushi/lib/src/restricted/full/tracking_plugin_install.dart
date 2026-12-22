import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/widgets.dart';
import 'package:fushi_engine/media/tracking/media_tracking_service.dart';
import 'package:fushi_engine/media/tracking/tracking_provider.dart';
import 'package:fushi_engine/utils/net/app_http.dart';

import 'package:fushi/src/media/tracking/plugin/bangumi_token_migration.dart';
import 'package:fushi/src/media/tracking/plugin/plugin_tracking_provider.dart';
import 'package:fushi/src/media/tracking/plugin/tracking_plugin_engine.dart';
import 'package:fushi/src/media/tracking/plugin/tracking_plugin_manager.dart';
import 'package:fushi/src/media/tracking/plugin/tracking_plugins_section.dart';
import 'package:fushi/src/media/tracking/plugin/tracking_shared_plugin_store.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/restricted/tracking_plugin_feature.dart';
import 'package:fushi/src/sync/shared_plugin_store.dart';

/// 装上追踪插件的实现。
void installTrackingPluginFeature() =>
    trackingPluginFeature.install(const _TrackingPluginFeature());

final class _TrackingPluginFeature implements TrackingPluginFeature {
  const _TrackingPluginFeature();

  @override
  bool get runtimeSupported => SharedTrackingPluginEngine.supported;

  @override
  TrackingPluginsHost createHost({
    required String rootDir,
    required void Function() onAccountChanged,
  }) => _TrackingPluginsHost(
    manager: TrackingPluginManager(
      rootDir: Directory(rootDir),
      engine: SharedTrackingPluginEngine.forApp(
        rootDir: rootDir,
        httpClientFactory: createAppHttpClient,
        // Plugin logs are untrusted text: diagnostics only, never UI.
        log: (String id, String level, String message) =>
            debugPrint('[tracking-plugin] $id $level: $message'),
      ),
    ),
    onAccountChanged: onAccountChanged,
  );
}

final class _TrackingPluginsHost implements TrackingPluginsHost {
  _TrackingPluginsHost({
    required TrackingPluginManager manager,
    required void Function() onAccountChanged,
  }) : _manager = manager,
       _providers = PluginTrackingProviders(
         manager: manager,
         onAccountChanged: onAccountChanged,
       );

  final TrackingPluginManager _manager;

  /// One provider per enabled plugin package (sign-in goes through these).
  final PluginTrackingProviders _providers;

  @override
  Listenable get changes => _manager.changes;

  @override
  List<TrackingProvider> providers() => _providers.current();

  @override
  Future<bool> hasAnySignIn() => _manager.hasAnySignIn();

  /// Pins / installs the bundled plugins (Bangumi built in; AniList and
  /// MangaBaka included and removable), lists the plugins, then moves the
  /// built-in Bangumi token into the plugin ([startBundledTrackingPlugins]).
  @override
  Future<bool> installBundled({
    required PreferencesRepository preferences,
    required void Function(Object error, StackTrace stack) onError,
  }) async =>
      await startBundledTrackingPlugins(
        manager: _manager,
        providers: _providers,
        preferences: preferences,
        removePref: preferences.removePref,
        onError: onError,
      ) ==
      BangumiTokenMigration.moved;

  @override
  Future<String> signInBangumiWithToken(String token) =>
      signInBundledBangumiWithToken(_providers, token);

  @override
  Widget settingsSection({required MediaTrackingService service}) =>
      TrackingPluginsSection(
        manager: _manager,
        providers: _providers,
        service: service,
      );

  @override
  SharedPluginStore get sharedStore => TrackingSharedPluginStore(_manager);

  @override
  Future<void> dispose() => _manager.dispose();
}
