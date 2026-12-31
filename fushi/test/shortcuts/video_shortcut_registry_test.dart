import 'dart:convert';

import 'package:flutter/services.dart' hide ModifierKey;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/video_player_shortcuts.dart';
import 'package:fushi/src/shortcuts/input_binding.dart';
import 'package:fushi/src/shortcuts/shortcut_action.dart';
import 'package:fushi/src/shortcuts/shortcut_defaults.dart';
import 'package:fushi/src/shortcuts/shortcut_registry.dart';
import 'package:fushi/src/shortcuts/shortcut_surface.dart';

VideoPlayerShortcutActions _recordingActions(List<String> log) {
  return VideoPlayerShortcutActions(
    togglePlayPause: () => log.add('togglePlayPause'),
    play: () => log.add('play'),
    pause: () => log.add('pause'),
    previousSubtitle: () => log.add('previousSubtitle'),
    nextSubtitle: () => log.add('nextSubtitle'),
    seekBackward: () => log.add('seekBackward'),
    seekForward: () => log.add('seekForward'),
    toggleShaderCompare: () => log.add('toggleShaderCompare'),
    volumeUp: () => log.add('volumeUp'),
    volumeDown: () => log.add('volumeDown'),
    toggleMute: () => log.add('toggleMute'),
    speedUp: () => log.add('speedUp'),
    speedDown: () => log.add('speedDown'),
    resetSpeed: () => log.add('resetSpeed'),
    toggleHoldSpeed: () => log.add('toggleHoldSpeed'),
    previousFrame: () => log.add('previousFrame'),
    nextFrame: () => log.add('nextFrame'),
    screenshot: () => log.add('screenshot'),
    screenshotSubtitled: () => log.add('screenshotSubtitled'),
    ocrFrame: () => log.add('ocrFrame'),
    toggleFullscreen: () => log.add('toggleFullscreen'),
    toggleMiniWindow: () => log.add('toggleMiniWindow'),
    toggleMiniChrome: () => log.add('toggleMiniChrome'),
    toggleSubtitleList: () => log.add('toggleSubtitleList'),
    searchSubtitleList: () => log.add('searchSubtitleList'),
    openSubtitleBrowser: () => log.add('openSubtitleBrowser'),
    toggleImmersiveLock: () => log.add('toggleImmersiveLock'),
    toggleSubtitleBlur: () => log.add('toggleSubtitleBlur'),
    cycleSubtitleObscure: () => log.add('cycleSubtitleObscure'),
    toggleSubtitleHide: () => log.add('toggleSubtitleHide'),
    cycleSecondarySubtitleObscure: () =>
        log.add('cycleSecondarySubtitleObscure'),
    toggleSecondarySubtitleHide: () => log.add('toggleSecondarySubtitleHide'),
    toggleFavoriteSentence: () => log.add('toggleFavoriteSentence'),
    replayCurrentSubtitle: () => log.add('replayCurrentSubtitle'),
    replayPreviousSubtitle: () => log.add('replayPreviousSubtitle'),
    copyCurrentSubtitle: () => log.add('copyCurrentSubtitle'),
    copyCurrentSecondarySubtitle: () => log.add('copyCurrentSecondarySubtitle'),
    toggleLoopCurrentSubtitle: () => log.add('toggleLoopCurrentSubtitle'),
    previousChapter: () => log.add('previousChapter'),
    nextChapter: () => log.add('nextChapter'),
    openSubtitleAlign: () => log.add('openSubtitleAlign'),
    subtitleDelayIncrease: () => log.add('subtitleDelayIncrease'),
    subtitleDelayDecrease: () => log.add('subtitleDelayDecrease'),
    alignSubtitleToPrev: () => log.add('alignSubtitleToPrev'),
    alignSubtitleToNext: () => log.add('alignSubtitleToNext'),
    enterCaret: () => log.add('enterCaret'),
    showMediaInfo: () => log.add('showMediaInfo'),
    openStudyStatistics: () => log.add('openStudyStatistics'),
    toggleStudyClock: () => log.add('toggleStudyClock'),
    escape: () => log.add('escape'),
  );
}

/// [SingleActivator] does not implement value equality, so a freshly
/// constructed activator never equals one already used as a map key. Match on
/// the public fields instead to find the callback the player wired for a given
/// key + modifiers (+ repeat policy).
MapEntry<SingleActivator, VoidCallback>? _findSingleActivator(
  Map<ShortcutActivator, VoidCallback> activators,
  LogicalKeyboardKey trigger, {
  bool control = false,
  bool shift = false,
  bool alt = false,
  bool meta = false,
  bool? includeRepeats,
}) {
  for (final MapEntry<ShortcutActivator, VoidCallback> entry
      in activators.entries) {
    final ShortcutActivator raw = entry.key;
    final SingleActivator? key = raw is InputBindingActivator
        ? raw.exact
        : raw is SingleActivator
        ? raw
        : null;
    if (key == null) continue;
    if (key.trigger != trigger) continue;
    if (key.control != control || key.shift != shift) continue;
    if (key.alt != alt || key.meta != meta) continue;
    if (includeRepeats != null && key.includeRepeats != includeRepeats) {
      continue;
    }
    return MapEntry<SingleActivator, VoidCallback>(key, entry.value);
  }
  return null;
}

void main() {
  group('video scope is registered in the shortcut registry (TODO-134)', () {
    test('the video scope exists and owns actions', () {
      expect(ShortcutScope.values, contains(ShortcutScope.video));
      final List<ShortcutAction> videoActions = ShortcutAction.actionsForScope(
        ShortcutScope.video,
      );
      expect(videoActions, isNotEmpty);
      for (final ShortcutAction action in videoActions) {
        expect(action.scope, ShortcutScope.video);
        expect(action.key, startsWith('video_'));
      }
    });

    test(
      'the video surface resolves video before universal, never reader/home',
      () {
        final List<ShortcutScope> scopes = ShortcutSurface.video.resolvedScopes;
        expect(
          scopes.indexOf(ShortcutScope.video),
          lessThan(scopes.indexOf(ShortcutScope.universal)),
        );
        expect(scopes, isNot(contains(ShortcutScope.reader)));
        expect(scopes, isNot(contains(ShortcutScope.home)));
      },
    );

    test('every video action has platform defaults on every platform', () {
      for (final TargetPlatform platform in <TargetPlatform>[
        TargetPlatform.windows,
        TargetPlatform.linux,
        TargetPlatform.macOS,
        TargetPlatform.android,
        TargetPlatform.iOS,
      ]) {
        final Map<ShortcutAction, ShortcutBindingSet> defaults =
            ShortcutDefaults.forPlatform(platform);
        for (final ShortcutAction action in ShortcutAction.actionsForScope(
          ShortcutScope.video,
        )) {
          expect(
            defaults.containsKey(action),
            isTrue,
            reason: 'missing $platform default for ${action.key}',
          );
        }
      }
    });

    test(
      'default video keys resolve through the registry (asbplayer/mpv map)',
      () {
        final FushiShortcutRegistry registry = FushiShortcutRegistry()
          ..loadDefaults(TargetPlatform.windows);
        expect(
          registry.resolve(
            ShortcutSurface.video,
            KeyboardShortcutInput(
              LogicalKeyboardKey.space,
              modifiers: const <ModifierKey>{},
            ),
          ),
          ShortcutAction.videoTogglePlayPause,
        );
        expect(
          registry.resolve(
            ShortcutSurface.video,
            KeyboardShortcutInput(
              LogicalKeyboardKey.keyF,
              modifiers: const <ModifierKey>{},
            ),
          ),
          ShortcutAction.videoToggleFullscreen,
        );
        expect(
          registry.resolve(
            ShortcutSurface.video,
            KeyboardShortcutInput(
              LogicalKeyboardKey.keyS,
              modifiers: const <ModifierKey>{},
            ),
          ),
          ShortcutAction.videoScreenshot,
        );
        expect(
          registry.resolve(
            ShortcutSurface.reader,
            KeyboardShortcutInput(
              LogicalKeyboardKey.space,
              modifiers: const <ModifierKey>{},
            ),
          ),
          ShortcutAction.readerPageForward,
        );
      },
    );
  });

  group('long seek (second seek step) defaults', () {
    const Map<ShortcutAction, LogicalKeyboardKey> expected =
        <ShortcutAction, LogicalKeyboardKey>{
          ShortcutAction.videoLongSeekBackward: LogicalKeyboardKey.arrowLeft,
          ShortcutAction.videoLongSeekForward: LogicalKeyboardKey.arrowRight,
        };

    test('Shift+Left / Shift+Right on every platform, no gamepad default, '
        'and no conflict inside the video co-active group', () {
      for (final TargetPlatform platform in <TargetPlatform>[
        TargetPlatform.windows,
        TargetPlatform.linux,
        TargetPlatform.macOS,
        TargetPlatform.android,
        TargetPlatform.iOS,
      ]) {
        final FushiShortcutRegistry registry = FushiShortcutRegistry()
          ..loadDefaults(platform);
        for (final MapEntry<ShortcutAction, LogicalKeyboardKey> e
            in expected.entries) {
          final InputBinding binding = InputBinding(
            key: e.value,
            modifiers: const <ModifierKey>{ModifierKey.shift},
          );
          final ShortcutBindingSet set = registry.bindingsFor(e.key);
          expect(set.keyboardBindings, <InputBinding>[
            binding,
          ], reason: '$platform ${e.key.key}');
          expect(
            set.gamepadBindings,
            isEmpty,
            reason: '$platform ${e.key.key}: no gamepad default',
          );
          expect(
            registry.findConflict(e.key, binding),
            isNull,
            reason: '$platform: Shift+arrow must be free in the video group',
          );
          expect(
            registry.resolve(
              ShortcutSurface.video,
              KeyboardShortcutInput(
                e.value,
                modifiers: const <ModifierKey>{ModifierKey.shift},
              ),
            ),
            e.key,
            reason: '$platform ${e.key.key}',
          );
        }
        // 裸方向键仍是短步进，没被长步进吃掉。
        expect(
          registry.resolve(
            ShortcutSurface.video,
            KeyboardShortcutInput(
              LogicalKeyboardKey.arrowLeft,
              modifiers: const <ModifierKey>{},
            ),
          ),
          ShortcutAction.videoSeekBackward,
        );
      }
    });

    test('Shift+Left / Shift+Right dispatch to the long-seek callbacks', () {
      final FushiShortcutRegistry registry = FushiShortcutRegistry()
        ..loadDefaults(TargetPlatform.windows);
      final List<String> log = <String>[];
      final Map<ShortcutAction, VoidCallback> callbacks = videoActionCallbacks(
        VideoPlayerShortcutActions(
          togglePlayPause: () {},
          play: () {},
          pause: () {},
          previousSubtitle: () {},
          nextSubtitle: () {},
          seekBackward: () => log.add('seekBackward'),
          seekForward: () => log.add('seekForward'),
          longSeekBackward: () => log.add('longSeekBackward'),
          longSeekForward: () => log.add('longSeekForward'),
          toggleShaderCompare: () {},
          volumeUp: () {},
          volumeDown: () {},
          toggleMute: () {},
          speedUp: () {},
          speedDown: () {},
          resetSpeed: () {},
          toggleHoldSpeed: () {},
          previousFrame: () {},
          nextFrame: () {},
          screenshot: () {},
          screenshotSubtitled: () {},
          ocrFrame: () {},
          toggleFullscreen: () {},
          toggleMiniWindow: () {},
          toggleMiniChrome: () {},
          toggleSubtitleList: () {},
          searchSubtitleList: () {},
          openSubtitleBrowser: () {},
          toggleImmersiveLock: () {},
          toggleSubtitleBlur: () {},
          cycleSubtitleObscure: () {},
          toggleSubtitleHide: () {},
          cycleSecondarySubtitleObscure: () {},
          toggleSecondarySubtitleHide: () {},
          toggleFavoriteSentence: () {},
          replayCurrentSubtitle: () {},
          replayPreviousSubtitle: () {},
          copyCurrentSubtitle: () {},
          copyCurrentSecondarySubtitle: () {},
          toggleLoopCurrentSubtitle: () {},
          previousChapter: () {},
          nextChapter: () {},
          openSubtitleAlign: () {},
          subtitleDelayIncrease: () {},
          subtitleDelayDecrease: () {},
          alignSubtitleToPrev: () {},
          alignSubtitleToNext: () {},
          enterCaret: () {},
          showMediaInfo: () {},
          openStudyStatistics: () {},
          toggleStudyClock: () {},
          escape: () {},
        ),
      );
      for (final MapEntry<ShortcutAction, LogicalKeyboardKey> e
          in expected.entries) {
        final ShortcutAction? action = registry.resolve(
          ShortcutSurface.video,
          KeyboardShortcutInput(
            e.value,
            modifiers: const <ModifierKey>{ModifierKey.shift},
          ),
        );
        callbacks[action]!();
      }
      expect(log, <String>['longSeekBackward', 'longSeekForward']);
      expect(
        kVideoAssignableActions,
        contains(ShortcutAction.videoLongSeekBackward),
      );
      expect(
        kVideoAssignableActions,
        contains(ShortcutAction.videoLongSeekForward),
      );
    });
  });

  group(
    'settings-page scope enumeration covers the video scope (TODO-134)',
    () {
      test('iterating ShortcutScope.values x actionsForScope (how the settings '
          'page builds its list) yields the full video action set', () {
        final Map<ShortcutScope, List<ShortcutAction>> byScope =
            <ShortcutScope, List<ShortcutAction>>{
              for (final ShortcutScope scope in ShortcutScope.values)
                scope: ShortcutAction.actionsForScope(scope),
            };
        expect(byScope.keys, contains(ShortcutScope.video));
        expect(byScope[ShortcutScope.video], isNotEmpty);

        final Set<ShortcutAction> enumeratedVideo =
            byScope[ShortcutScope.video]!.toSet();
        final Set<ShortcutAction> allVideo = ShortcutAction.values
            .where((ShortcutAction a) => a.scope == ShortcutScope.video)
            .toSet();
        expect(enumeratedVideo, allVideo);
        expect(allVideo.length, greaterThan(10));
      });
    },
  );

  group('video rebind persists and resolves to the new key (TODO-134)', () {
    test(
      'rebind -> save (toJson) -> load (fromJson) -> resolves to the NEW key, '
      'and the player activator map points the new key at the action',
      () {
        final FushiShortcutRegistry registry = FushiShortcutRegistry()
          ..loadDefaults(TargetPlatform.windows);
        expect(
          registry.resolve(
            ShortcutSurface.video,
            KeyboardShortcutInput(
              LogicalKeyboardKey.keyS,
              modifiers: const <ModifierKey>{},
            ),
          ),
          ShortcutAction.videoScreenshot,
        );

        const InputBinding newBinding = InputBinding(
          key: LogicalKeyboardKey.keyG,
          modifiers: <ModifierKey>{ModifierKey.ctrl},
        );
        registry.updateBinding(
          ShortcutAction.videoScreenshot,
          const ShortcutBindingSet(
            keyboardBindings: <InputBinding>[newBinding],
          ),
        );

        final String json = registry.toJsonString();
        final FushiShortcutRegistry reloaded = FushiShortcutRegistry()
          ..loadFromJsonString(json, TargetPlatform.windows);

        expect(
          reloaded.resolve(
            ShortcutSurface.video,
            KeyboardShortcutInput(
              LogicalKeyboardKey.keyG,
              modifiers: const <ModifierKey>{ModifierKey.ctrl},
            ),
          ),
          ShortcutAction.videoScreenshot,
        );
        expect(
          reloaded.resolve(
            ShortcutSurface.video,
            KeyboardShortcutInput(
              LogicalKeyboardKey.keyS,
              modifiers: const <ModifierKey>{},
            ),
          ),
          isNull,
          reason: 'old screenshot key must be gone after the rebind round trip',
        );

        final List<String> log = <String>[];
        final Map<ShortcutActivator, VoidCallback> activators =
            buildVideoPlayerShortcutsFromRegistry(
              reloaded,
              _recordingActions(log),
            );
        final MapEntry<SingleActivator, VoidCallback>? newEntry =
            _findSingleActivator(
              activators,
              LogicalKeyboardKey.keyG,
              control: true,
            );
        expect(
          newEntry,
          isNotNull,
          reason: 'the rebound Ctrl+G must be a live player activator',
        );
        newEntry!.value();
        expect(log, <String>['screenshot']);

        // The old default KeyS (no modifiers) must no longer be wired.
        expect(
          _findSingleActivator(activators, LogicalKeyboardKey.keyS),
          isNull,
          reason: 'old screenshot key must be gone from the player activators',
        );
      },
    );

    test('buildVideoPlayerShortcutsFromRegistry keeps subtitle-blur '
        'press-edge-only (includeRepeats:false) while others repeat', () {
      final FushiShortcutRegistry registry = FushiShortcutRegistry()
        ..loadDefaults(TargetPlatform.windows);
      final Map<ShortcutActivator, VoidCallback> activators =
          buildVideoPlayerShortcutsFromRegistry(
            registry,
            _recordingActions([]),
          );

      // Subtitle blur default is KeyB and must be installed press-edge-only.
      expect(
        _findSingleActivator(
          activators,
          LogicalKeyboardKey.keyB,
          includeRepeats: false,
        ),
        isNotNull,
        reason: 'subtitle-blur must be press-edge-only (includeRepeats:false)',
      );
      // A repeating KeyB activator must NOT exist (would change behaviour).
      expect(
        _findSingleActivator(
          activators,
          LogicalKeyboardKey.keyB,
          includeRepeats: true,
        ),
        isNull,
        reason: 'subtitle-blur must not be a repeating activator',
      );
      // A non-blur video key (e.g. screenshot KeyS) stays repeating.
      expect(
        _findSingleActivator(
          activators,
          LogicalKeyboardKey.keyS,
          includeRepeats: true,
        ),
        isNotNull,
        reason: 'ordinary video keys honour OS key-repeat',
      );
    });
  });

  test(
    'toJson exposes a video action key (registry persistence covers video)',
    () {
      final FushiShortcutRegistry registry = FushiShortcutRegistry()
        ..loadDefaults(TargetPlatform.windows);
      final Map<String, dynamic> json = registry.toJson();
      expect(json.containsKey(ShortcutAction.videoScreenshot.key), isTrue);
      final String encoded = jsonEncode(json);
      expect(encoded.contains('video_screenshot'), isTrue);
    },
  );

  group('old snapshots get newly-added default keys back (BUG-318 / TODO-562: '
      'F12 fullscreen regressed for users who saved shortcuts before F12 '
      'was added to defaults)', () {
    // A pre-F12 persisted snapshot: video_toggle_fullscreen held ONLY the old
    // default key F (no F12), and the old app never wrote a schema version key.
    // The fullscreen entry is the "complete old default", which is exactly the
    // signal the user never touched it.
    String legacyFullscreenJson({
      List<String> fullscreenKeyboard = const ['KeyF'],
    }) {
      return jsonEncode(<String, dynamic>{
        // No __schema_version__ key (legacy writer).
        ShortcutAction.videoToggleFullscreen.key: <String, dynamic>{
          'keyboard': fullscreenKeyboard,
          'gamepad': <String>[],
          'mouse': <String>[],
        },
      });
    }

    test('legacy snapshot (only F, no schema version) regains F12 after load '
        '— this is the F12-no-response fix; reverting the migration makes F12 '
        'resolve to null', () {
      final FushiShortcutRegistry registry = FushiShortcutRegistry()
        ..loadFromJsonString(legacyFullscreenJson(), TargetPlatform.windows);

      // F (the user's preserved key) still works.
      expect(
        registry.resolve(
          ShortcutSurface.video,
          KeyboardShortcutInput(
            LogicalKeyboardKey.keyF,
            modifiers: const <ModifierKey>{},
          ),
        ),
        ShortcutAction.videoToggleFullscreen,
        reason: 'the existing F key must survive the migration',
      );
      // F12 (the newly-added default) is restored — the regression fix.
      expect(
        registry.resolve(
          ShortcutSurface.video,
          KeyboardShortcutInput(
            LogicalKeyboardKey.f12,
            modifiers: const <ModifierKey>{},
          ),
        ),
        ShortcutAction.videoToggleFullscreen,
        reason: 'F12 must be re-added to fullscreen for the untouched snapshot',
      );

      // And the player activator map actually fires fullscreen on F12.
      final List<String> log = <String>[];
      final Map<ShortcutActivator, VoidCallback> activators =
          buildVideoPlayerShortcutsFromRegistry(
            registry,
            _recordingActions(log),
          );
      final MapEntry<SingleActivator, VoidCallback>? f12Entry =
          _findSingleActivator(activators, LogicalKeyboardKey.f12);
      expect(
        f12Entry,
        isNotNull,
        reason: 'F12 must be a live fullscreen player activator',
      );
      f12Entry!.value();
      expect(log, <String>['toggleFullscreen']);
    });

    test('a snapshot the user actually rebound (fullscreen on G, not F) is NOT '
        'force-fed F12 — migration only touches untouched actions', () {
      final FushiShortcutRegistry registry = FushiShortcutRegistry()
        ..loadFromJsonString(
          legacyFullscreenJson(fullscreenKeyboard: <String>['KeyG']),
          TargetPlatform.windows,
        );

      // The user's chosen G is honoured.
      expect(
        registry.resolve(
          ShortcutSurface.video,
          KeyboardShortcutInput(
            LogicalKeyboardKey.keyG,
            modifiers: const <ModifierKey>{},
          ),
        ),
        ShortcutAction.videoToggleFullscreen,
      );
      // F12 must NOT be auto-injected over a binding the user deliberately set.
      expect(
        registry.resolve(
          ShortcutSurface.video,
          KeyboardShortcutInput(
            LogicalKeyboardKey.f12,
            modifiers: const <ModifierKey>{},
          ),
        ),
        isNull,
        reason: 'migration must not override a user-customised fullscreen key',
      );
    });

    test('a current snapshot (schema version present) is not migrated again — '
        'no double-add, user choices are final', () {
      // User on the new version deliberately set fullscreen to ONLY F (dropped
      // F12). The snapshot carries the current schema version, so migration is
      // skipped and F stays the sole key.
      final String currentJson = jsonEncode(<String, dynamic>{
        kShortcutSchemaVersionKey: kShortcutSchemaVersion,
        ShortcutAction.videoToggleFullscreen.key: <String, dynamic>{
          'keyboard': <String>['KeyF'],
          'gamepad': <String>[],
          'mouse': <String>[],
        },
      });
      final FushiShortcutRegistry registry = FushiShortcutRegistry()
        ..loadFromJsonString(currentJson, TargetPlatform.windows);

      expect(
        registry.resolve(
          ShortcutSurface.video,
          KeyboardShortcutInput(
            LogicalKeyboardKey.f12,
            modifiers: const <ModifierKey>{},
          ),
        ),
        isNull,
        reason:
            'a same-version snapshot must be taken verbatim (no re-migration)',
      );
      expect(
        registry.resolve(
          ShortcutSurface.video,
          KeyboardShortcutInput(
            LogicalKeyboardKey.keyF,
            modifiers: const <ModifierKey>{},
          ),
        ),
        ShortcutAction.videoToggleFullscreen,
      );
    });

    test('toJson now stamps the current schema version', () {
      final FushiShortcutRegistry registry = FushiShortcutRegistry()
        ..loadDefaults(TargetPlatform.windows);
      final Map<String, dynamic> json = registry.toJson();
      expect(json[kShortcutSchemaVersionKey], kShortcutSchemaVersion);
    });
  });
}
