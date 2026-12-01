import 'package:flutter/services.dart' hide ModifierKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/shortcuts/input_binding.dart';
import 'package:fushi/src/shortcuts/reader_caret_router.dart';
import 'package:fushi/src/shortcuts/shortcut_action.dart';
import 'package:fushi/src/shortcuts/shortcut_registry.dart';
import 'package:fushi/src/shortcuts/shortcut_surface.dart';

/// The char-level reading cursor keeps Enter as a configurable reader-scope
/// default via [ShortcutAction.readerLookupAtCursor]. The reader page still
/// handles it contextually (enter caret when inactive, activate when active),
/// and [ReaderCaretRouter] gates that caret behavior on the global focus
/// navigation switch. The gamepad has no caret entry since the 2026-11-22
/// gamepad lookup unification (the controller lookup mode is the gamepad's only
/// lookup), so A no longer resolves to reader lookup. These tests pin the
/// registry consequences: A is not reader lookup, audiobook play/pause stays on
/// L3, and bookmark stays on X.
void main() {
  group('caret control bindings', () {
    FushiShortcutRegistry registryFor(TargetPlatform platform) =>
        FushiShortcutRegistry()..loadDefaults(platform);

    for (final platform in <TargetPlatform>[
      TargetPlatform.windows,
      TargetPlatform.macOS,
      TargetPlatform.linux,
      TargetPlatform.android,
      TargetPlatform.iOS,
    ]) {
      test('controller A resolves to neither reader lookup nor audiobook on '
          '$platform', () {
        final registry = registryFor(platform);
        expect(
          registry.resolve(
            ShortcutSurface.reader,
            GamepadShortcutInput(GamepadButton.a),
          ),
          isNull,
        );
        expect(
          registry.resolve(
            ShortcutSurface.reader,
            GamepadShortcutInput(GamepadButton.a),
          ),
          isNull,
        );
      });

      test('audiobook play/pause is on L3, not A, on $platform', () {
        final registry = registryFor(platform);
        expect(
          registry.resolve(
            ShortcutSurface.reader,
            GamepadShortcutInput(GamepadButton.thumbLeft),
          ),
          ShortcutAction.audiobookPlayPause,
        );
      });

      // TODO-700 T2：X 从书签改给「下一句」(audiobookNextSentence)，B 给「上一句」。
      // 书签手柄默认让位（键盘 Ctrl+D 仍在）。X/B 落 audiobook scope，不再 reader scope。
      test('controller X = next sentence, B = prev sentence on $platform', () {
        final registry = registryFor(platform);
        expect(
          registry.resolve(
            ShortcutSurface.reader,
            GamepadShortcutInput(GamepadButton.x),
          ),
          ShortcutAction.audiobookNextSentence,
        );
        expect(
          registry.resolve(
            ShortcutSurface.reader,
            GamepadShortcutInput(GamepadButton.b),
          ),
          ShortcutAction.audiobookPrevSentence,
        );
        expect(
          registry.resolve(
            ShortcutSurface.reader,
            GamepadShortcutInput(GamepadButton.x),
          ),
          ShortcutAction.audiobookNextSentence,
          reason: '书签手柄 X 已让位：阅读器界面上 X 落到有声书「下一句」',
        );
      });
    }

    test('Enter resolves to readerLookupAtCursor in the reader scope', () {
      final registry = registryFor(TargetPlatform.windows);
      expect(
        registry.resolve(
          ShortcutSurface.reader,
          KeyboardShortcutInput(LogicalKeyboardKey.enter, modifiers: const {}),
        ),
        ShortcutAction.readerLookupAtCursor,
      );
    });

    test('focus navigation switch gates Enter / A caret entry', () {
      expect(
        ReaderCaretRouter.isEnterTriggerKeyboard(
          LogicalKeyboardKey.enter,
          focusNavEnabled: false,
        ),
        isFalse,
      );
      expect(
        ReaderCaretRouter.isEnterTriggerKeyboard(
          LogicalKeyboardKey.gameButtonA,
          focusNavEnabled: false,
        ),
        isFalse,
      );
      expect(
        ReaderCaretRouter.isEnterTriggerKeyboard(LogicalKeyboardKey.enter),
        isTrue,
      );
    });
  });
}
