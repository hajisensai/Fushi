import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart' hide ModifierKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/pages/implementations/popup_settings_injection.dart';
import 'package:fushi_core/fushi_core.dart' show PrefsNotLoadedError;
import 'package:fushi/src/shortcuts/input_binding.dart';
import 'package:fushi/src/shortcuts/shortcut_action.dart';
import 'package:fushi/src/shortcuts/shortcut_defaults.dart';
import 'package:fushi/src/shortcuts/shortcut_registry.dart';
import 'package:fushi/src/shortcuts/shortcut_surface.dart';

/// 查词弹窗「上/下一个词条」（Yomitan 式 Alt+滚轮）的绑定通道守卫。
///
/// 这条链路横跨三段，任何一段改名都会让功能静默失效（用户侧表现是「滚轮跳词条
/// 没反应」，且没有任何报错）：
///   注册表 wheelBindings → popup_settings_injection 注入 window.__fushiPopupWheelBindings
///   → popup.js 的 wheel 监听 → fushiPopupRunAction（词条导航 / 制卡 / 发音）。
/// 故除了数据层往返，这里还钉住 Dart 注入的全局名与 popup.js 读取的全局名一致，以及
/// 注入表覆盖 dictionaryPopup scope 的全部动作（行为级见 test/pages/popup_wheel_actions_test）。
void main() {
  group('WheelBinding 序列化往返', () {
    test('修饰键 + 方向按固定顺序序列化，且能反序列化回等值对象', () {
      const WheelBinding binding = WheelBinding(
        WheelDirection.down,
        modifiers: <ModifierKey>{ModifierKey.alt},
      );
      expect(binding.serialize(), 'Alt+WheelDown');
      expect(WheelBinding.deserialize('Alt+WheelDown'), binding);
    });

    test('多修饰键按 ModifierKey 声明序排列（与 InputBinding 同规则）', () {
      const WheelBinding binding = WheelBinding(
        WheelDirection.up,
        modifiers: <ModifierKey>{ModifierKey.shift, ModifierKey.ctrl},
      );
      expect(binding.serialize(), 'Ctrl+Shift+WheelUp');
      expect(WheelBinding.deserialize(binding.serialize()), binding);
    });

    test('裸方向（无修饰键）也能往返；等值只看方向 + 修饰键集合', () {
      expect(
        WheelBinding.deserialize('WheelUp'),
        const WheelBinding(WheelDirection.up),
      );
      expect(
        const WheelBinding(
          WheelDirection.up,
          modifiers: <ModifierKey>{ModifierKey.alt},
        ),
        isNot(
          const WheelBinding(
            WheelDirection.down,
            modifiers: <ModifierKey>{ModifierKey.alt},
          ),
        ),
      );
    });

    test('无法识别的 token 返回 null（坏快照不炸，退化成没有该绑定）', () {
      expect(WheelBinding.deserialize(''), isNull);
      expect(WheelBinding.deserialize('Alt+MouseMiddle'), isNull);
    });
  });

  group('ShortcutBindingSet 的 wheel 通道向后兼容', () {
    test('toJson/fromJson 往返保留滚轮绑定', () {
      const ShortcutBindingSet set = ShortcutBindingSet(
        keyboardBindings: <InputBinding>[
          InputBinding(key: LogicalKeyboardKey.keyA),
        ],
        wheelBindings: <WheelBinding>[
          WheelBinding(
            WheelDirection.down,
            modifiers: <ModifierKey>{ModifierKey.alt},
          ),
        ],
      );
      final ShortcutBindingSet round = ShortcutBindingSet.fromJson(
        jsonDecode(jsonEncode(set.toJson())) as Map<String, dynamic>,
      );
      expect(round.wheelBindings, set.wheelBindings);
      expect(round.keyboardBindings, set.keyboardBindings);
    });

    test('老快照没有 wheel key 时得到空表，其它通道原样保留', () {
      final ShortcutBindingSet set = ShortcutBindingSet.fromJson(
        const <String, dynamic>{
          'keyboard': <String>['Ctrl+KeyW'],
          'gamepad': <String>['B'],
          'mouse': <String>['MouseMiddle'],
        },
      );
      expect(set.wheelBindings, isEmpty);
      expect(
        set.keyboardBindings.single,
        const InputBinding(
          key: LogicalKeyboardKey.keyW,
          modifiers: <ModifierKey>{ModifierKey.ctrl},
        ),
      );
      expect(set.gamepadBindings.single, const GamepadBinding(GamepadButton.b));
      expect(set.mouseBindings.single, const MouseBinding(1));
    });
  });

  group('默认绑定', () {
    for (final TargetPlatform platform in <TargetPlatform>[
      TargetPlatform.windows,
      TargetPlatform.macOS,
      TargetPlatform.android,
    ]) {
      test('$platform 默认 Alt+滚轮下/上 = 下/上一个词条', () {
        final Map<ShortcutAction, ShortcutBindingSet> defaults =
            ShortcutDefaults.forPlatform(platform);
        expect(
          defaults[ShortcutAction.popupNextEntry]!.wheelBindings,
          const <WheelBinding>[
            WheelBinding(
              WheelDirection.down,
              modifiers: <ModifierKey>{ModifierKey.alt},
            ),
          ],
        );
        expect(
          defaults[ShortcutAction.popupPrevEntry]!.wheelBindings,
          const <WheelBinding>[
            WheelBinding(
              WheelDirection.up,
              modifiers: <ModifierKey>{ModifierKey.alt},
            ),
          ],
        );
      });
    }

    test('macOS 不把 Alt 换成 Meta（Ctrl→Meta 只作用于键盘通道）', () {
      final Map<ShortcutAction, ShortcutBindingSet> mac =
          ShortcutDefaults.forPlatform(TargetPlatform.macOS);
      expect(
        mac[ShortcutAction.popupNextEntry]!.wheelBindings.single.modifiers,
        <ModifierKey>{ModifierKey.alt},
      );
    });

    test('dictionaryPopup 自成一个界面，开滚轮 + 键盘 + 手柄 + 鼠标四个通道', () {
      expect(ShortcutSurface.dictionaryPopup.resolvedScopes, <ShortcutScope>[
        ShortcutScope.dictionaryPopup,
      ]);
      // 契约变更史：最早只开滚轮（唯一动作是词条导航）；加入 popupMineEntry 后键盘
      // 通道有了真实消费者（popup_settings_injection 注入 popup.js + 视频页 Dart 侧
      // 派发）；手柄重设计 P2 再开手柄——GamepadService 的弹窗兜底按
      // `ShortcutSurface.dictionaryPopup` 解析，经 DictionaryPopupGamepadRegistry
      // 的钩子调进弹窗 JS。鼠标最后开：弹窗可见时 barrier 非主键与弹窗表面回传两个
      // 落点都经 routeDictionaryPopupInputToken 按计划（含覆盖层）解析，app 根兜底先问
      // 覆盖层（popup_mouse_binding_test）。
      expect(ShortcutScope.dictionaryPopup.channels, <ShortcutChannel>{
        ShortcutChannel.wheel,
        ShortcutChannel.keyboard,
        ShortcutChannel.gamepad,
        ShortcutChannel.mouse,
      });
      // 其它 scope 保持键盘/手柄/鼠标三通道（不因新通道枚举而改变既有行为）。
      expect(
        ShortcutScope.reader.channels.contains(ShortcutChannel.keyboard),
        isTrue,
      );
      expect(
        ShortcutScope.reader.channels.contains(ShortcutChannel.wheel),
        isFalse,
      );
    });
  });

  group('冲突检测', () {
    test('同一 scope 内同一「修饰键 + 方向」只能属于一个动作', () {
      final FushiShortcutRegistry registry = FushiShortcutRegistry()
        ..loadDefaults(TargetPlatform.windows);
      const WheelBinding altDown = WheelBinding(
        WheelDirection.down,
        modifiers: <ModifierKey>{ModifierKey.alt},
      );
      expect(
        registry.findConflict(ShortcutAction.popupPrevEntry, altDown),
        ShortcutAction.popupNextEntry,
      );
      // 排除自己时不算冲突（编辑自己的绑定不该报冲突）。
      expect(
        registry.findConflict(ShortcutAction.popupNextEntry, altDown),
        isNull,
      );
      // 未被占用的组合无冲突。
      expect(
        registry.findConflict(
          ShortcutAction.popupNextEntry,
          const WheelBinding(
            WheelDirection.down,
            modifiers: <ModifierKey>{ModifierKey.shift},
          ),
        ),
        isNull,
      );
    });

    test('重分配会把绑定从旧动作上摘掉（与键盘/手柄/鼠标同形）', () {
      final FushiShortcutRegistry registry = FushiShortcutRegistry()
        ..loadDefaults(TargetPlatform.windows);
      const WheelBinding altDown = WheelBinding(
        WheelDirection.down,
        modifiers: <ModifierKey>{ModifierKey.alt},
      );
      registry.updateBindingWithReassignments(
        ShortcutAction.popupPrevEntry,
        ShortcutBindingSet(
          wheelBindings: <WheelBinding>[
            ...registry
                .bindingsFor(ShortcutAction.popupPrevEntry)
                .wheelBindings,
            altDown,
          ],
        ),
        removeWheelConflicts: const <WheelBinding>[altDown],
      );
      expect(
        registry.bindingsFor(ShortcutAction.popupNextEntry).wheelBindings,
        isEmpty,
      );
      expect(
        registry.bindingsFor(ShortcutAction.popupPrevEntry).wheelBindings,
        contains(altDown),
      );
    });
  });

  group('注入 → popup.js 契约', () {
    test('popup.js 动作 id 登记源覆盖 dictionaryPopup scope 全部动作', () {
      // 设置页按 scope 给每个动作开滚轮 / 键盘入口；登记源漏一个动作，注入表就漏它，
      // 绑上后指针在弹窗上按了没反应（制卡 / 发音的滚轮曾经就是这样）。
      expect(
        popupScopeJsActionIds.keys.toSet(),
        ShortcutAction.actionsForScope(ShortcutScope.dictionaryPopup).toSet(),
      );
      final String js = File('assets/popup/popup.js').readAsStringSync();
      final RegExpMatch? decl = RegExp(
        r"const FUSHI_POPUP_ACTIONS = \[([^\]]*)\];",
      ).firstMatch(js);
      expect(decl, isNotNull, reason: 'popup.js 缺 FUSHI_POPUP_ACTIONS');
      final Set<String> jsIds = RegExp(
        r"'([a-z]+)'",
      ).allMatches(decl!.group(1)!).map((RegExpMatch m) => m.group(1)!).toSet();
      expect(jsIds, popupScopeJsActionIds.values.toSet());
    });

    test('popupWheelBindingsJson 输出 popup.js 能直接比对的形状（scope 全部动作）', () {
      final FushiShortcutRegistry registry = FushiShortcutRegistry()
        ..loadDefaults(TargetPlatform.windows);
      final Map<String, dynamic> decoded =
          jsonDecode(popupWheelBindingsJson(registry)) as Map<String, dynamic>;
      expect(decoded.keys.toSet(), popupScopeJsActionIds.values.toSet());
      // 制卡 / 发音出厂不绑滚轮。
      expect(decoded['mine'], isEmpty);
      expect(decoded['audio'], isEmpty);
      expect(decoded['next'], <Map<String, Object>>[
        <String, Object>{
          'dir': 'down',
          'mods': <String>['alt'],
        },
      ]);
      expect(decoded['prev'], <Map<String, Object>>[
        <String, Object>{
          'dir': 'up',
          'mods': <String>['alt'],
        },
      ]);
    });

    test('用户给制卡 / 发音绑滚轮 → 注入表带上（指针在弹窗上同样生效）', () {
      final FushiShortcutRegistry registry = FushiShortcutRegistry()
        ..loadDefaults(TargetPlatform.windows)
        ..updateBinding(
          ShortcutAction.popupMineEntry,
          const ShortcutBindingSet(
            wheelBindings: <WheelBinding>[
              WheelBinding(
                WheelDirection.down,
                modifiers: <ModifierKey>{ModifierKey.shift, ModifierKey.ctrl},
              ),
            ],
          ),
        );
      final Map<String, dynamic> decoded =
          jsonDecode(popupWheelBindingsJson(registry)) as Map<String, dynamic>;
      expect(decoded['mine'], <Map<String, Object>>[
        <String, Object>{
          'dir': 'down',
          'mods': <String>['ctrl', 'shift'],
        },
      ]);
    });

    test('用户清空绑定 → 发空表（popup.js 据此关掉该方向，而不是回落默认）', () {
      final FushiShortcutRegistry registry = FushiShortcutRegistry()
        ..loadDefaults(TargetPlatform.windows)
        ..updateBinding(
          ShortcutAction.popupNextEntry,
          const ShortcutBindingSet(),
        );
      final Map<String, dynamic> decoded =
          jsonDecode(popupWheelBindingsJson(registry)) as Map<String, dynamic>;
      expect(decoded['next'], isEmpty);
      expect(decoded['prev'], isNotEmpty);
    });

    test('注册表尚未装载 → 抛 PrefsNotLoadedError，既不发空表也不回落平台默认', () {
      // 空表在 popup.js 那边是「用户关掉了这个方向」，平台默认是拿出厂值冒充用户设置；
      // 注册表与偏好一起装载（弹窗进程初始化里 loadShortcutRegistry 紧跟偏好装载）。
      expect(
        () => popupWheelBindingsJson(FushiShortcutRegistry()),
        throwsA(isA<PrefsNotLoadedError>()),
      );
      expect(
        popupWheelBindingsJson(
          FushiShortcutRegistry()..loadDefaults(TargetPlatform.windows),
        ),
        isNotEmpty,
      );
    });

    test('Dart 注入的全局名与 popup.js 读取的全局名一致，且三镜像都带这段', () {
      const String globalName = '__fushiPopupWheelBindings';
      final String injection = File(
        'lib/src/pages/implementations/popup_settings_injection.dart',
      ).readAsStringSync();
      expect(
        injection.contains('window.$globalName ='),
        isTrue,
        reason: '注入端改名了：popup.js 会读到 undefined 并退回默认绑定，用户改键静默失效',
      );

      for (final String path in const <String>[
        'assets/popup/popup.js',
        'assets/browser_extension/vendor/popup.js',
        '../tools/browser-extension/vendor/popup.js',
      ]) {
        final String js = File(path).readAsStringSync();
        expect(
          js.contains('window.$globalName'),
          isTrue,
          reason: '$path 没读注入的绑定',
        );
        expect(
          js.contains('popupWheelAction'),
          isTrue,
          reason: '$path 缺少滚轮 → 弹窗动作的判定函数',
        );
        expect(
          js.contains('window.fushiPopupRunAction(popupAction)'),
          isTrue,
          reason: '$path 没把命中的滚轮接到弹窗动作的统一执行体上',
        );
        // 未注入时（浏览器扩展）必须有 Alt+滚轮默认，否则扩展里这功能是死的。
        expect(
          js.contains('FUSHI_POPUP_WHEEL_DEFAULT_BINDINGS'),
          isTrue,
          reason: '$path 丢了未注入时的默认绑定',
        );
      }
    });

    test('裸滚轮永远不劫持（popup.js 无修饰键时早退）', () {
      final String js = File('assets/popup/popup.js').readAsStringSync();
      expect(
        js.contains('if (pressed.length === 0) return null;'),
        isTrue,
        reason: '裸滚轮必须留给内容滚动，否则弹窗滚不动了',
      );
    });
  });
}
