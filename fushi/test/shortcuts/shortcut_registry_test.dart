import 'dart:convert';

import 'package:flutter/services.dart' hide ModifierKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/shortcuts/input_binding.dart';
import 'package:fushi/src/shortcuts/shortcut_action.dart';
import 'package:fushi/src/shortcuts/shortcut_registry.dart';
import 'package:fushi/src/shortcuts/shortcut_surface.dart';

void main() {
  group('FushiShortcutRegistry', () {
    late FushiShortcutRegistry registry;

    setUp(() {
      registry = FushiShortcutRegistry();
      registry.loadDefaults(TargetPlatform.windows);
    });

    test('loadDefaults populates all actions', () {
      for (final action in ShortcutAction.values) {
        expect(registry.bindingsFor(action), isNotNull);
      }
    });

    test('resolve(reader, keyboard) finds readerPageForward with PageDown', () {
      final result = registry.resolve(
        ShortcutSurface.reader,
        KeyboardShortcutInput(LogicalKeyboardKey.pageDown, modifiers: const {}),
      );
      expect(result, ShortcutAction.readerPageForward);
    });

    test('表内逻辑键不被错配的物理键改判（物理回退只收拢表外键）', () {
      // escape 在表内且不绑 readerPageForward：即便顺手传了 pageDown 物理键，
      // 物理回退也绝不能把它改判成 readerPageForward。
      final result = registry.resolve(
        ShortcutSurface.reader,
        KeyboardShortcutInput(
          LogicalKeyboardKey.escape,
          modifiers: const {},
          physicalKey: PhysicalKeyboardKey.pageDown,
        ),
      );
      expect(result, isNot(ShortcutAction.readerPageForward));
    });

    test('resolve(reader, keyboard) returns null for unbound key', () {
      final result = registry.resolve(
        ShortcutSurface.reader,
        KeyboardShortcutInput(LogicalKeyboardKey.f12, modifiers: const {}),
      );
      expect(result, isNull);
    });

    test(
      'resolve(reader, keyboard) ignores actions outside the reader plan',
      () {
        final result = registry.resolve(
          ShortcutSurface.reader,
          KeyboardShortcutInput(
            LogicalKeyboardKey.digit1,
            modifiers: const {ModifierKey.ctrl},
          ),
        );
        expect(result, isNull);
      },
    );

    test('resolve(home, keyboard) finds home action', () {
      final result = registry.resolve(
        ShortcutSurface.home,
        KeyboardShortcutInput(
          LogicalKeyboardKey.digit1,
          modifiers: const {ModifierKey.ctrl},
        ),
      );
      expect(result, ShortcutAction.homeTabBooks);
    });

    test('resolve(reader, gamepad) finds action by button', () {
      final result = registry.resolve(
        ShortcutSurface.reader,
        GamepadShortcutInput(GamepadButton.rb),
      );
      expect(result, ShortcutAction.readerPageForward);
    });

    test('updateBinding replaces bindings', () {
      final newBindings = ShortcutBindingSet(
        keyboardBindings: const [InputBinding(key: LogicalKeyboardKey.keyN)],
      );
      registry.updateBinding(ShortcutAction.readerPageForward, newBindings);
      final result = registry.resolve(
        ShortcutSurface.reader,
        KeyboardShortcutInput(LogicalKeyboardKey.keyN, modifiers: const {}),
      );
      expect(result, ShortcutAction.readerPageForward);
      final oldResult = registry.resolve(
        ShortcutSurface.reader,
        KeyboardShortcutInput(LogicalKeyboardKey.pageDown, modifiers: const {}),
      );
      expect(oldResult, isNull);
    });

    test(
      'updateBindingWithReassignments moves keyboard binding from old action',
      () {
        // 用 M（底栏开关）当「组内已被占用的键」样本。Esc 自 v8 起不属于 reader 组的
        // 任何动作（它是 universal 的「返回上一级」），拿它做样本就测不到重分配。
        const binding = InputBinding(key: LogicalKeyboardKey.keyM);
        expect(
          registry.resolve(
            ShortcutSurface.reader,
            KeyboardShortcutInput(LogicalKeyboardKey.keyM, modifiers: const {}),
          ),
          ShortcutAction.readerToggleChrome,
        );

        registry.updateBindingWithReassignments(
          ShortcutAction.readerToggleFurigana,
          const ShortcutBindingSet(keyboardBindings: <InputBinding>[binding]),
          removeKeyboardConflicts: <InputBinding>[binding],
        );

        expect(
          registry
              .bindingsFor(ShortcutAction.readerToggleChrome)
              .keyboardBindings,
          isNot(contains(binding)),
        );
        expect(
          registry.resolve(
            ShortcutSurface.reader,
            KeyboardShortcutInput(LogicalKeyboardKey.keyM, modifiers: const {}),
          ),
          ShortcutAction.readerToggleFurigana,
        );
      },
    );

    test(
      'updateBindingWithReassignments moves gamepad binding from old action',
      () {
        const binding = GamepadBinding(GamepadButton.rb);
        expect(
          registry.resolve(
            ShortcutSurface.reader,
            GamepadShortcutInput(GamepadButton.rb),
          ),
          ShortcutAction.readerPageForward,
        );

        registry.updateBindingWithReassignments(
          ShortcutAction.readerToggleFurigana,
          const ShortcutBindingSet(gamepadBindings: <GamepadBinding>[binding]),
          removeGamepadConflicts: <GamepadBinding>[binding],
        );

        expect(
          registry
              .bindingsFor(ShortcutAction.readerPageForward)
              .gamepadBindings,
          isNot(contains(binding)),
        );
        expect(
          registry.resolve(
            ShortcutSurface.reader,
            GamepadShortcutInput(GamepadButton.rb),
          ),
          ShortcutAction.readerToggleFurigana,
        );
      },
    );

    test('findConflict detects conflict in same scope', () {
      final binding = InputBinding(key: LogicalKeyboardKey.pageDown);
      final conflict = registry.findConflict(
        ShortcutAction.readerPageBackward,
        binding,
      );
      expect(conflict, ShortcutAction.readerPageForward);
    });

    test('findConflict ignores the action being edited', () {
      final binding = InputBinding(key: LogicalKeyboardKey.pageDown);
      final conflict = registry.findConflict(
        ShortcutAction.readerPageForward,
        binding,
      );
      expect(conflict, isNull);
    });

    test('findConflict ignores scopes that never meet on a surface', () {
      final binding = InputBinding(
        key: LogicalKeyboardKey.digit1,
        modifiers: const {ModifierKey.ctrl},
      );
      final conflict = registry.findConflict(
        ShortcutAction.readerPageBackward,
        binding,
      );
      expect(conflict, isNull);
    });

    test('findConflict detects conflict across layers of one surface', () {
      // reader + audiobook resolve together on the reader page. Bind an
      // audiobook action's default key (Ctrl+Space = audiobookPlayPause) and
      // check from a reader action: it must surface as a conflict, otherwise
      // the audiobook binding would silently never fire on the reader page.
      final binding = InputBinding(
        key: LogicalKeyboardKey.space,
        modifiers: const {ModifierKey.ctrl},
      );
      expect(
        registry.findConflict(ShortcutAction.readerPageBackward, binding),
        ShortcutAction.audiobookPlayPause,
      );
      // Symmetric: checking from an audiobook action finds the reader binding.
      final readerBinding = InputBinding(key: LogicalKeyboardKey.pageDown);
      expect(
        registry.findConflict(
          ShortcutAction.audiobookReplaySentence,
          readerBinding,
        ),
        ShortcutAction.readerPageForward,
      );
    });

    test('findConflict sees global commands from the home surface', () {
      // home → universal → global resolve on the home page. globalToggleFullscreen
      // default is F11; checking from a home action must find it.
      const binding = InputBinding(key: LogicalKeyboardKey.f11);
      expect(
        registry.findConflict(ShortcutAction.homeTabBooks, binding),
        ShortcutAction.globalToggleFullscreen,
      );
    });

    test('findConflict does not bridge surfaces that never meet', () {
      // Ctrl+Digit1 is homeTabBooks; the reader surface never resolves home.
      final binding = InputBinding(
        key: LogicalKeyboardKey.digit1,
        modifiers: const {ModifierKey.ctrl},
      );
      expect(
        registry.findConflict(ShortcutAction.readerPageBackward, binding),
        isNull,
      );
    });

    test(
      'findConflict (gamepad) detects conflict across layers of one surface',
      () {
        // Construct the conflict explicitly rather than rely on default overlap:
        // bind audiobookPlayPause to RB (which readerPageForward owns by default).
        registry.updateBinding(
          ShortcutAction.audiobookPlayPause,
          const ShortcutBindingSet(
            gamepadBindings: [GamepadBinding(GamepadButton.rb)],
          ),
        );
        const binding = GamepadBinding(GamepadButton.rb);
        expect(
          registry.findConflict(ShortcutAction.audiobookPlayPause, binding),
          ShortcutAction.readerPageForward,
        );
      },
    );

    // TODO-1066：手柄那条 app 外查词在 `GamepadService` 里排在页面 Actions **之前**
    // （主窗失焦时焦点树整棵不可聚焦，页面那条必然落空）。于是把某个手柄键绑给它，
    // 那个键在阅读器 / 视频 / 漫画里会被**静默吃掉**——设置页必须报冲突。分派计划把它
    // 作为抢占层登记进每个界面，冲突检测自然看得见。
    test('findConflict 看得见 globalExternal 的手柄抢占（它抢在页面之前）', () {
      const List<ShortcutAction> pageActions = <ShortcutAction>[
        ShortcutAction.readerPageBackward,
        ShortcutAction.videoTogglePlayPause,
        ShortcutAction.mangaPageBackward,
        ShortcutAction.homeTabBooks,
      ];
      // 挑一个四个页面动作都不冲突的手柄键，才能证明「冲突是 globalExternal 带来的」。
      GamepadButton? free;
      for (final GamepadButton candidate in GamepadButton.values) {
        final GamepadBinding probe = GamepadBinding(candidate);
        final bool clean = pageActions.every(
          (ShortcutAction a) => registry.findConflict(a, probe) == null,
        );
        if (clean) {
          free = candidate;
          break;
        }
      }
      expect(free, isNotNull, reason: '找不到空闲手柄键，本用例的前提失效了');

      final GamepadBinding binding = GamepadBinding(free!);
      registry.updateBinding(
        ShortcutAction.globalExternalLookup,
        ShortcutBindingSet(gamepadBindings: <GamepadBinding>[binding]),
      );
      for (final ShortcutAction action in pageActions) {
        expect(
          registry.findConflict(action, binding),
          ShortcutAction.globalExternalLookup,
          reason: '$action 的界面里按这个键会被 app 外查词抢走，设置页必须报出来',
        );
      }
    });

    test('鼠标侧键不算 app 外查词的抢占（RawInput 只监听不拦截）', () {
      registry.updateBinding(
        ShortcutAction.globalExternalLookup,
        const ShortcutBindingSet(
          gamepadBindings: [GamepadBinding(GamepadButton.y)],
          mouseBindings: [MouseBinding(3)],
        ),
      );
      expect(
        registry.findConflict(
          ShortcutAction.readerDismissDict,
          const MouseBinding(3),
        ),
        isNull,
        reason: '鼠标那条 native 侧就不在 app 内触发，不该报冲突',
      );
    });

    // 通道 gating 只管到「有没有鼠标这条路」，管不到按钮号。没有这道按钮级白名单，
    // 中键 / 右键会一路录进去、保存、回显，而消费侧只认侧键 3/4——按下毫无反应。
    test('globalExternalLookup 只接受鼠标侧键 3/4', () {
      expect(ShortcutAction.globalExternalLookup.allowedMouseButtons, <int>{
        3,
        4,
      });
      for (final ShortcutAction other in <ShortcutAction>[
        ShortcutAction.globalContextMenu,
        ShortcutAction.readerPageForward,
      ]) {
        expect(
          other.allowedMouseButtons,
          isNull,
          reason: '$other 没有按钮级收窄，不该被这道门误伤',
        );
      }
    });

    test('toJson and loadFromJson round-trip', () {
      final json = registry.toJson();
      final jsonString = jsonEncode(json);
      final decoded = jsonDecode(jsonString) as Map<String, dynamic>;
      final restored = FushiShortcutRegistry();
      restored.loadDefaults(TargetPlatform.windows);
      restored.loadFromJson(decoded);
      for (final action in ShortcutAction.values) {
        expect(
          restored.bindingsFor(action).keyboardBindings.length,
          registry.bindingsFor(action).keyboardBindings.length,
          reason: 'Mismatch for ${action.key}',
        );
      }
    });

    test('loadFromJson fills missing actions with defaults', () {
      final partial = <String, dynamic>{
        'reader_page_forward': {
          'keyboard': ['KeyN'],
          'gamepad': <String>[],
        },
      };
      final reg = FushiShortcutRegistry();
      reg.loadDefaults(TargetPlatform.windows);
      reg.loadFromJson(partial);
      expect(
        reg.resolve(
          ShortcutSurface.reader,
          KeyboardShortcutInput(LogicalKeyboardKey.keyN, modifiers: const {}),
        ),
        ShortcutAction.readerPageForward,
      );
      expect(
        reg.resolve(
          ShortcutSurface.reader,
          KeyboardShortcutInput(LogicalKeyboardKey.pageUp, modifiers: const {}),
        ),
        ShortcutAction.readerPageBackward,
      );
    });

    test('resetToDefaults restores original bindings', () {
      registry.updateBinding(
        ShortcutAction.readerPageForward,
        const ShortcutBindingSet(keyboardBindings: []),
      );
      expect(
        registry.resolve(
          ShortcutSurface.reader,
          KeyboardShortcutInput(
            LogicalKeyboardKey.pageDown,
            modifiers: const {},
          ),
        ),
        isNull,
      );
      registry.resetToDefaults(TargetPlatform.windows);
      expect(
        registry.resolve(
          ShortcutSurface.reader,
          KeyboardShortcutInput(
            LogicalKeyboardKey.pageDown,
            modifiers: const {},
          ),
        ),
        ShortcutAction.readerPageForward,
      );
    });

    test(
      'resolve(reader, keyboard) Escape resolves to globalBack (universal layer)',
      () {
        // Regression: Escape used to be double-bound to BOTH readerToggleChrome
        // and readerDismissDict, and enum order made it resolve to
        // readerToggleChrome → Esc toggled the bottom bar instead of leaving the
        // book. readerToggleChrome moved to KeyM.
        // v8 统一：Esc 不再属于 reader 组的任何动作，而是全 app 唯一的
        // 「返回上一级」globalBack（universal scope），阅读器分派计划在页面层
        // 未命中后由 universal 层解析到它。
        expect(
          registry.resolve(
            ShortcutSurface.reader,
            KeyboardShortcutInput(
              LogicalKeyboardKey.escape,
              modifiers: const {},
            ),
          ),
          ShortcutAction.globalBack,
        );
        expect(
          registry.resolve(
            ShortcutSurface.appRoot,
            KeyboardShortcutInput(
              LogicalKeyboardKey.escape,
              modifiers: const {},
            ),
          ),
          ShortcutAction.globalBack,
        );
      },
    );

    test(
      'resolve(reader, keyboard) KeyM resolves to readerToggleChrome (open bottom bar)',
      () {
        final result = registry.resolve(
          ShortcutSurface.reader,
          KeyboardShortcutInput(LogicalKeyboardKey.keyM, modifiers: const {}),
        );
        expect(result, ShortcutAction.readerToggleChrome);
      },
    );

    test('Escape is owned by exactly one action app-wide (no double-bind)', () {
      // The original bug was a silent keyboard double-bind. Guard it: no two
      // actions may both own Escape, or resolution order would again decide
      // which one wins and the loser would never fire. v8 后范围从
      // 「reader 组」扩到全部 scope：Esc 是全 app 唯一的「返回上一级」，
      // 任何页面 scope 再占它都会在那个页面静默遮蔽掉退出能力。
      const escape = InputBinding(key: LogicalKeyboardKey.escape);
      final owners = <ShortcutAction>[];
      for (final action in ShortcutAction.values) {
        if (registry.bindingsFor(action).keyboardBindings.contains(escape)) {
          owners.add(action);
        }
      }
      expect(owners, [ShortcutAction.globalBack]);
    });

    test(
      'loadFromJson preserves unknown action keys for forward compatibility',
      () {
        final jsonWithUnknown = <String, dynamic>{
          'reader_page_forward': {
            'keyboard': ['PageDown'],
            'gamepad': <String>[],
          },
          'future_action_v99': {
            'keyboard': ['F13'],
            'gamepad': ['A'],
          },
        };
        final reg = FushiShortcutRegistry();
        reg.loadDefaults(TargetPlatform.windows);
        reg.loadFromJson(jsonWithUnknown);

        final exported = reg.toJson();
        expect(exported.containsKey('future_action_v99'), isTrue);
        final preserved = exported['future_action_v99'] as Map<String, dynamic>;
        expect((preserved['keyboard'] as List).contains('F13'), isTrue);
      },
    );

    test('resetToDefaults clears unknown entries', () {
      final jsonWithUnknown = <String, dynamic>{
        'future_action_v99': {
          'keyboard': ['F13'],
          'gamepad': <String>[],
        },
      };
      final reg = FushiShortcutRegistry();
      reg.loadDefaults(TargetPlatform.windows);
      reg.loadFromJson(jsonWithUnknown);
      expect(reg.toJson().containsKey('future_action_v99'), isTrue);

      reg.resetToDefaults(TargetPlatform.windows);
      expect(reg.toJson().containsKey('future_action_v99'), isFalse);
    });

    test('loadFromJsonString reload fully swaps bindings (profile switch)', () {
      // Profile A: custom binding for readerPageForward.
      final profileA = jsonEncode({
        'reader_page_forward': {
          'keyboard': ['KeyN'],
          'gamepad': <String>[],
        },
      });
      registry.loadFromJsonString(profileA, TargetPlatform.windows);
      expect(
        registry.resolve(
          ShortcutSurface.reader,
          KeyboardShortcutInput(LogicalKeyboardKey.keyN, modifiers: const {}),
        ),
        ShortcutAction.readerPageForward,
      );

      // Switch to Profile B with no custom shortcuts: reloading must drop
      // Profile A's KeyN binding and restore defaults.
      registry.loadFromJsonString('{}', TargetPlatform.windows);
      expect(
        registry.resolve(
          ShortcutSurface.reader,
          KeyboardShortcutInput(LogicalKeyboardKey.keyN, modifiers: const {}),
        ),
        isNull,
      );
      expect(
        registry.resolve(
          ShortcutSurface.reader,
          KeyboardShortcutInput(
            LogicalKeyboardKey.pageDown,
            modifiers: const {},
          ),
        ),
        ShortcutAction.readerPageForward,
      );
    });
  });
}
