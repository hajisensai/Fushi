import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' hide ModifierKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/shortcuts/input_binding.dart';
import 'package:fushi/src/shortcuts/shortcut_action.dart';
import 'package:fushi/src/shortcuts/shortcut_defaults.dart';
import 'package:fushi/src/shortcuts/shortcut_registry.dart';
import 'package:fushi/src/shortcuts/shortcut_surface.dart';

/// O4 分派计划单表（`ShortcutSurface`）的行为钉子：运行时解析与冲突检测从同一张表
/// 推导，默认表在这张表下零冲突。
void main() {
  const List<TargetPlatform> platforms = <TargetPlatform>[
    TargetPlatform.windows,
    TargetPlatform.macOS,
    TargetPlatform.linux,
    TargetPlatform.android,
    TargetPlatform.iOS,
  ];

  test('每个 scope 都登记进了至少一个界面的分派计划', () {
    for (final ShortcutScope scope in ShortcutScope.values) {
      expect(
        ShortcutSurface.values.any(
          (ShortcutSurface s) =>
              s.layers.any((ScopeLayer l) => l.scope == scope),
        ),
        isTrue,
        reason: '$scope 不在任何 ShortcutSurface 里：它的绑定既无人解析，也无从做冲突检测',
      );
    }
  });

  test('默认表在分派计划下零冲突（有意遮蔽须登记在层上）', () {
    final List<String> violations = <String>[];
    for (final TargetPlatform platform in platforms) {
      final Map<ShortcutAction, ShortcutBindingSet> table =
          ShortcutDefaults.forPlatform(platform);
      final List<MapEntry<ShortcutAction, ShortcutBindingSet>> entries = table
          .entries
          .toList();
      for (int i = 0; i < entries.length; i++) {
        for (int j = i + 1; j < entries.length; j++) {
          final ShortcutAction a = entries[i].key;
          final ShortcutAction b = entries[j].key;
          for (final ShortcutChannel channel in ShortcutChannel.values) {
            final List<Object> mine = shortcutBindingsInChannel(
              entries[i].value,
              channel,
            );
            final List<Object> theirs = shortcutBindingsInChannel(
              entries[j].value,
              channel,
            );
            for (final Object binding in mine) {
              if (!theirs.contains(binding)) continue;
              if (shortcutBindingsConflict(a, b, binding)) {
                violations.add(
                  '${platform.name} ${a.key} × ${b.key} @ $binding',
                );
              }
            }
          }
        }
      }
    }
    expect(violations, isEmpty, reason: violations.join('\n'));
  });

  group('解析走分派计划', () {
    late FushiShortcutRegistry registry;
    setUp(() {
      registry = FushiShortcutRegistry()..loadDefaults(TargetPlatform.windows);
    });

    test('漫画页：global 层排在 manga / universal 之后，且冲突检测看得见它（BUG-5662）', () {
      // 用户把 F11（全屏）也绑给漫画「下一页」：漫画页里 F11 翻页、全屏静默失效。
      // 旧冲突检测以为 manga 自成一组，不报；分派计划把 global 排进漫画页，必须报。
      const InputBinding f11 = InputBinding(key: LogicalKeyboardKey.f11);
      expect(
        registry.findConflict(ShortcutAction.mangaPageForward, f11),
        ShortcutAction.globalToggleFullscreen,
      );
      expect(
        registry.resolve(
          ShortcutSurface.manga,
          const KeyboardShortcutInput(
            LogicalKeyboardKey.f11,
            modifiers: <ModifierKey>{},
          ),
        ),
        ShortcutAction.globalToggleFullscreen,
      );
    });

    test('页面键占用「返回上一级」的键会被报出（原「已知限制」）', () {
      const InputBinding esc = InputBinding(key: LogicalKeyboardKey.escape);
      expect(
        registry.findConflict(ShortcutAction.readerPageForward, esc),
        ShortcutAction.globalBack,
      );
    });

    test('TODO-700 有意遮蔽：书内手柄 B 归有声书上一句，不报冲突', () {
      expect(
        shortcutBindingsConflict(
          ShortcutAction.audiobookPrevSentence,
          ShortcutAction.globalBack,
          const GamepadBinding(GamepadButton.b),
        ),
        isFalse,
      );
      expect(
        registry.resolve(
          ShortcutSurface.reader,
          const GamepadShortcutInput(GamepadButton.b),
        ),
        ShortcutAction.audiobookPrevSentence,
      );
    });

    test('视频页 global 层只认全屏键（键盘）', () {
      final ShortcutAction? f11 = registry.resolve(
        ShortcutSurface.video,
        const KeyboardShortcutInput(
          LogicalKeyboardKey.f11,
          modifiers: <ModifierKey>{},
        ),
      );
      expect(f11, ShortcutAction.globalToggleFullscreen);
      final ShortcutAction? pageDown = registry.resolve(
        ShortcutSurface.video,
        const KeyboardShortcutInput(
          LogicalKeyboardKey.pageDown,
          modifiers: <ModifierKey>{},
        ),
      );
      expect(pageDown, isNot(ShortcutAction.globalScrollPageDown));
    });

    test('app 外查词是抢占层：页面键与它撞键时报冲突', () {
      final ShortcutBindingSet ext = registry.bindingsFor(
        ShortcutAction.globalExternalLookup,
      );
      expect(ext.keyboardBindings, isNotEmpty);
      expect(
        registry.findConflict(
          ShortcutAction.readerPageForward,
          ext.keyboardBindings.first,
        ),
        ShortcutAction.globalExternalLookup,
      );
    });

    test('通用兜底层被页面键遮蔽不算冲突（整页滚动 / 焦点导航）', () {
      const InputBinding down = InputBinding(key: LogicalKeyboardKey.arrowDown);
      expect(
        shortcutBindingsConflict(
          ShortcutAction.mangaPageForward,
          ShortcutAction.globalScrollLineDown,
          down,
        ),
        isFalse,
      );
    });

    test('resolveAll 按层给出每层的首个命中（app 根焦点导航 → 滚动让位）', () {
      final List<ShortcutAction> hits = registry.resolveAll(
        ShortcutSurface.appRoot,
        const KeyboardShortcutInput(
          LogicalKeyboardKey.arrowDown,
          modifiers: <ModifierKey>{},
        ),
      );
      expect(hits, contains(ShortcutAction.globalScrollLineDown));
    });
  });
}
