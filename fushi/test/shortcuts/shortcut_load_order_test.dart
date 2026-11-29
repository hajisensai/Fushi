import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/services.dart' hide ModifierKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/media_source.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/shortcuts/input_binding.dart';
import 'package:fushi/src/shortcuts/shortcut_action.dart';
import 'package:fushi/src/shortcuts/shortcut_preferences.dart';
import 'package:fushi/src/shortcuts/shortcut_registry.dart';
import 'package:fushi_core/fushi_core.dart';

/// BUG-207 regression: [loadShortcutRegistry] must run only AFTER the media
/// source's in-memory preference cache has been loaded from the database
/// (which happens inside [MediaSource.initialise] -> _loadPreferencesFromDb).
///
/// These tests drive the REAL [loadShortcutRegistry] against the REAL
/// [ReaderFushiSource] singleton backed by an in-memory Drift database, so the
/// whole load path (getPreference<String?> on the source cache ->
/// loadFromJsonString / resetToDefaults) is exercised end to end.
///
/// The bug was a call-ORDER bug, so the two halves of the test model the two
/// orderings:
///   * "before cache load" reproduces the pre-fix order (registry loaded while
///     the source cache is still empty) -> the saved custom JSON is invisible ->
///     the registry falls back to platform defaults (custom keys silently lost).
///   * "after cache load" reproduces the fixed order (cache hydrated from the DB
///     first) -> the saved custom JSON is found -> the custom binding is
///     restored.
///
/// Reverting the source fix (moving loadShortcutRegistry back ahead of
/// source.initialise()) is exactly the "before" ordering, so the "after" test
/// would then observe defaults instead of the custom key and fail.
const String _prefKey = 'shortcut_bindings_json';

void main() {
  // The source's constructor reads slang strings (t.source_name_bookshelf), and
  // LocaleSettings.setLocale touches the widgets binding, so the binding must be
  // initialised first.
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    LocaleSettings.setLocale(AppLocale.en);
  });

  late FushiDatabase db;
  late ReaderFushiSource source;

  // A non-default custom binding for a video action: KeyG (no modifiers) mapped
  // to "toggle play/pause", which defaults to Space/P/MediaPlayPause and never
  // KeyG. Resolving KeyG in the video scope therefore proves the *custom* JSON
  // was loaded, not the defaults. (KeyZ/KeyX are now default subtitle-delay
  // bindings, so this sentinel deliberately uses a still-unbound key.)
  final String customJson = jsonEncode(<String, dynamic>{
    ShortcutAction.videoTogglePlayPause.key: <String, dynamic>{
      'keyboard': <String>['KeyG'],
      'gamepad': <String>[],
      'mouse': <String>[],
    },
  });

  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    MediaSource.setDatabase(db);
    source = ReaderFushiSource.instance;
    // Start every test from an empty in-memory cache so prior tests (or the
    // shared singleton) cannot leak state. _loadPreferencesFromDb clears first,
    // and the DB is empty here, so this yields a clean, empty cache.
    await MediaSource.reloadSharedPreferences();
  });

  tearDown(() async {
    await db.close();
  });

  // Persist the custom JSON straight into the DB (mirrors a previous session's
  // saveShortcutRegistry), then re-empty the in-memory cache so the value lives
  // ONLY in the DB — exactly the cold-start situation: the row exists on disk
  // but the source has not yet hydrated its cache from it.
  Future<void> seedSavedCustomJsonInDbOnly() async {
    await db.setPref('src:${source.uniqueKey}:$_prefKey', customJson);
    // Reload (clear + repopulate) so the cache reflects the DB. We deliberately
    // call this only in the "after" path; the "before" path skips it to model
    // the unhydrated cache.
  }

  test(
    'a connection that has NOT loaded its preferences yet -> saved custom key '
    'is invisible (falls back to defaults) [the BUG-207 failure mode]',
    () async {
      // 架构重构 F2：来源不再有自己的偏好缓存，读的是连接上唯一的 PrefsCore。BUG-207 的失败
      // 形态现在只剩一种：整条连接的偏好还没装载过就去读。上一轮会话把自定义键存进了库：
      final FushiDatabase cold = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(cold.close);
      await cold.customStatement(
        'INSERT INTO preferences (key, value) VALUES (?, ?)',
        <Object>['src:${source.uniqueKey}:$_prefKey', customJson],
      );
      // 冷启动：换上这条还没装载过偏好的连接，不 initialise / 不 reload 就直接读。
      MediaSource.setDatabase(cold);

      final FushiShortcutRegistry registry = FushiShortcutRegistry();
      await loadShortcutRegistry(registry, source, TargetPlatform.windows);

      // Custom key KeyG is NOT recognised — the registry only has defaults.
      expect(
        registry.resolveKeyboard(
          LogicalKeyboardKey.keyG,
          modifiers: const <ModifierKey>{},
          scope: ShortcutScope.video,
        ),
        isNull,
        reason:
            'preferences not loaded -> getPreference returned null -> '
            'resetToDefaults dropped the saved custom key',
      );
      // The default Space binding for the action is present instead.
      expect(
        registry.resolveKeyboard(
          LogicalKeyboardKey.space,
          modifiers: const <ModifierKey>{},
          scope: ShortcutScope.video,
        ),
        ShortcutAction.videoTogglePlayPause,
      );
    },
  );

  test('a write through the connection is visible to the registry at once — '
      'there is no per-source cache left to hydrate', () async {
    await db.setPref('src:${source.uniqueKey}:$_prefKey', customJson);

    final FushiShortcutRegistry registry = FushiShortcutRegistry();
    await loadShortcutRegistry(registry, source, TargetPlatform.windows);

    expect(
      registry.resolveKeyboard(
        LogicalKeyboardKey.keyG,
        modifiers: const <ModifierKey>{},
        scope: ShortcutScope.video,
      ),
      ShortcutAction.videoTogglePlayPause,
    );
  });

  test(
    'loaded AFTER the source cache is hydrated -> saved custom key is restored '
    '[the BUG-207 fixed order]',
    () async {
      await seedSavedCustomJsonInDbOnly();
      // The fix: hydrate the source preference cache from the DB BEFORE loading
      // the registry (initialise()/reloadSharedPreferences does this at startup).
      await MediaSource.reloadSharedPreferences();

      final FushiShortcutRegistry registry = FushiShortcutRegistry();
      await loadShortcutRegistry(registry, source, TargetPlatform.windows);

      // The custom KeyG binding for toggle-play-pause is now active.
      expect(
        registry.resolveKeyboard(
          LogicalKeyboardKey.keyG,
          modifiers: const <ModifierKey>{},
          scope: ShortcutScope.video,
        ),
        ShortcutAction.videoTogglePlayPause,
        reason:
            'cache hydrated first -> getPreference returned the saved JSON -> '
            'loadFromJsonString restored the custom key',
      );
    },
  );

  test(
    'getPreference<String?> on a connection that has not loaded yet does NOT '
    'write a default back through, so the saved JSON on disk survives '
    '[BUG-207 root]',
    () async {
      // Root-cause guard: the pre-fix order not only fell back to defaults in
      // memory, the concern was whether the miss path corrupts the stored
      // JSON. getPreference<String?> with defaultValue null must be a pure read
      // for a nullable type and must NOT clobber the DB row.
      final FushiDatabase cold = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(cold.close);
      await cold.customStatement(
        'INSERT INTO preferences (key, value) VALUES (?, ?)',
        <Object>['src:${source.uniqueKey}:$_prefKey', customJson],
      );
      MediaSource.setDatabase(cold);
      // Read before the connection's preferences are loaded: returns null,
      // must not write anything.
      final String? read = source.getPreference<String?>(
        key: _prefKey,
        defaultValue: null,
      );
      expect(read, isNull, reason: 'preferences not loaded -> null');

      // The DB row must be untouched by that read.
      final Map<String, String> all = await cold.getAllPrefs();
      expect(
        all['src:${source.uniqueKey}:$_prefKey'],
        customJson,
        reason: 'a nullable cache-miss read must not overwrite the saved JSON',
      );
    },
  );
}
