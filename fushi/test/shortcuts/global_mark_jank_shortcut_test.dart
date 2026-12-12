import 'package:flutter/services.dart' hide ModifierKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/shortcuts/global_navigation.dart';
import 'package:fushi/src/shortcuts/input_binding.dart';
import 'package:fushi/src/shortcuts/shortcut_action.dart';
import 'package:fushi/src/shortcuts/shortcut_defaults.dart';
import 'package:fushi/src/shortcuts/shortcut_registry.dart';
import 'package:fushi/src/shortcuts/shortcut_surface.dart';

/// 卡顿黑匣子「标记刚才卡了」（用户 2026-11-29）：global scope、桌面 Ctrl+Shift+J /
/// macOS ⌘⇧J、手柄留空；app 根执行体总是认领。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('动作登记在 global scope，持久化 key 稳定', () {
    expect(ShortcutAction.globalMarkJank.scope, ShortcutScope.global);
    expect(ShortcutAction.globalMarkJank.key, 'global_mark_jank');
    expect(
      ShortcutAction.actionsForScope(ShortcutScope.global),
      contains(ShortcutAction.globalMarkJank),
    );
  });

  test('Windows / Linux：Ctrl+Shift+J；macOS：⌘⇧J；手柄留空', () {
    for (final TargetPlatform platform in <TargetPlatform>[
      TargetPlatform.windows,
      TargetPlatform.linux,
    ]) {
      final ShortcutBindingSet set = ShortcutDefaults.forPlatform(
        platform,
      )[ShortcutAction.globalMarkJank]!;
      expect(set.keyboardBindings, const <InputBinding>[
        InputBinding(
          key: LogicalKeyboardKey.keyJ,
          modifiers: <ModifierKey>{ModifierKey.ctrl, ModifierKey.shift},
        ),
      ], reason: '$platform');
      expect(set.gamepadBindings, isEmpty, reason: '$platform');
    }
    final ShortcutBindingSet mac = ShortcutDefaults.forPlatform(
      TargetPlatform.macOS,
    )[ShortcutAction.globalMarkJank]!;
    expect(mac.keyboardBindings, const <InputBinding>[
      InputBinding(
        key: LogicalKeyboardKey.keyJ,
        modifiers: <ModifierKey>{ModifierKey.meta, ModifierKey.shift},
      ),
    ]);
  });

  // 阅读器 / 漫画 / 视频页先解析自己的 scope，同键会被吃掉：按全部 scope 的默认表核。
  test('默认键在全部 scope 的桌面 / macOS 默认表里都没有被别的动作占用', () {
    for (final TargetPlatform platform in <TargetPlatform>[
      TargetPlatform.windows,
      TargetPlatform.linux,
      TargetPlatform.macOS,
    ]) {
      final Map<ShortcutAction, ShortcutBindingSet> defaults =
          ShortcutDefaults.forPlatform(platform);
      final List<InputBinding> mine =
          defaults[ShortcutAction.globalMarkJank]!.keyboardBindings;
      expect(mine, isNotEmpty);
      final List<String> clashes = <String>[
        for (final MapEntry<ShortcutAction, ShortcutBindingSet> entry
            in defaults.entries)
          if (entry.key != ShortcutAction.globalMarkJank)
            for (final InputBinding binding in entry.value.keyboardBindings)
              if (mine.contains(binding)) '${platform.name}:${entry.key.key}',
      ];
      expect(clashes, isEmpty, reason: '默认键撞了别的动作：$clashes');
    }
  });

  test('注册表在 global scope 解析到它，home scope 不截走', () {
    final FushiShortcutRegistry registry = FushiShortcutRegistry()
      ..loadDefaults(TargetPlatform.windows);
    const Set<ModifierKey> mods = <ModifierKey>{
      ModifierKey.ctrl,
      ModifierKey.shift,
    };
    expect(
      registry.resolveInLayers(const <ScopeLayer>[
        ScopeLayer(ShortcutScope.global),
      ], KeyboardShortcutInput(LogicalKeyboardKey.keyJ, modifiers: mods)),
      ShortcutAction.globalMarkJank,
    );
    expect(
      registry.resolveInLayers(const <ScopeLayer>[
        ScopeLayer(ShortcutScope.home),
      ], KeyboardShortcutInput(LogicalKeyboardKey.keyJ, modifiers: mods)),
      isNull,
    );
  });

  test('app 根执行体认领它（不依赖导航 / 模块）', () {
    expect(runGlobalCommandAction(ShortcutAction.globalMarkJank), isTrue);
  });
}
