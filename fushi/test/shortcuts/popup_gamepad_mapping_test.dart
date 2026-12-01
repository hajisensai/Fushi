import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart' hide ModifierKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:gamepads/gamepads.dart' as gp;
import 'package:fushi/src/shortcuts/dictionary_popup_gamepad.dart';
import 'package:fushi/src/shortcuts/gamepad_service.dart';
import 'package:fushi/src/shortcuts/input_binding.dart';
import 'package:fushi/src/shortcuts/shortcut_action.dart';
import 'package:fushi/src/shortcuts/shortcut_defaults.dart';
import 'package:fushi/src/shortcuts/shortcut_registry.dart';
import 'package:fushi/src/shortcuts/shortcut_surface.dart';

import '../helpers/source_guard.dart';

/// 手柄全功能重设计 P2：查词弹窗手柄通道（默认映射 / 兜底派发 / v9→v10 迁移）
/// 与右摇杆滚动采集。
void main() {
  tearDown(DictionaryPopupGamepadRegistry.debugClear);

  DictionaryPopupGamepadHooks recordingHooks(
    List<String> calls, {
    bool visible = true,
  }) {
    return DictionaryPopupGamepadHooks(
      hasVisiblePopup: () => visible,
      entryMove: (bool forward) async =>
          calls.add(forward ? 'entry:next' : 'entry:prev'),
      mineFirstEntry: () async => calls.add('mine'),
      playFirstAudio: () async => calls.add('audio'),
      scrollBy: (double dy) async => calls.add('scroll:$dy'),
    );
  }

  group('dictionaryPopup 手柄默认映射', () {
    late FushiShortcutRegistry registry;

    setUp(() {
      registry = FushiShortcutRegistry();
      registry.loadDefaults(TargetPlatform.windows);
    });

    test('dpad下/上=词条导航、X=制卡、Y=发音', () {
      expect(
        registry.resolve(
          ShortcutSurface.dictionaryPopup,
          GamepadShortcutInput(GamepadButton.dpadDown),
        ),
        ShortcutAction.popupNextEntry,
      );
      expect(
        registry.resolve(
          ShortcutSurface.dictionaryPopup,
          GamepadShortcutInput(GamepadButton.dpadUp),
        ),
        ShortcutAction.popupPrevEntry,
      );
      expect(
        registry.resolve(
          ShortcutSurface.dictionaryPopup,
          GamepadShortcutInput(GamepadButton.x),
        ),
        ShortcutAction.popupMineEntry,
      );
      expect(
        registry.resolve(
          ShortcutSurface.dictionaryPopup,
          GamepadShortcutInput(GamepadButton.y),
        ),
        ShortcutAction.popupPlayAudio,
      );
    });

    test('移动端默认表也带手柄绑定（Android 键事件链同一执行路）', () {
      final Map<ShortcutAction, ShortcutBindingSet> mobile =
          ShortcutDefaults.forPlatform(TargetPlatform.android);
      expect(
        mobile[ShortcutAction.popupNextEntry]!.gamepadBindings,
        isNotEmpty,
      );
      expect(
        mobile[ShortcutAction.popupPlayAudio]!.gamepadBindings,
        isNotEmpty,
      );
    });
  });

  group('tryDictionaryPopupGamepadButton（弹窗兜底派发）', () {
    late FushiShortcutRegistry registry;

    setUp(() {
      registry = FushiShortcutRegistry();
      registry.loadDefaults(TargetPlatform.windows);
    });

    test('弹窗可见：四个默认按钮各自派发到对应钩子', () {
      final List<String> calls = <String>[];
      DictionaryPopupGamepadRegistry.push(recordingHooks(calls));
      expect(
        tryDictionaryPopupGamepadButton(registry, GamepadButton.dpadDown),
        isTrue,
      );
      expect(
        tryDictionaryPopupGamepadButton(registry, GamepadButton.dpadUp),
        isTrue,
      );
      expect(
        tryDictionaryPopupGamepadButton(registry, GamepadButton.x),
        isTrue,
      );
      expect(
        tryDictionaryPopupGamepadButton(registry, GamepadButton.y),
        isTrue,
      );
      expect(calls, <String>['entry:next', 'entry:prev', 'mine', 'audio']);
    });

    test('未绑定按钮返回 false（交回滚动/焦点兜底），不误吞', () {
      final List<String> calls = <String>[];
      DictionaryPopupGamepadRegistry.push(recordingHooks(calls));
      expect(
        tryDictionaryPopupGamepadButton(registry, GamepadButton.a),
        isFalse,
      );
      expect(
        tryDictionaryPopupGamepadButton(registry, GamepadButton.b),
        isFalse,
      );
      expect(
        tryDictionaryPopupGamepadButton(registry, GamepadButton.rb),
        isFalse,
      );
      expect(calls, isEmpty);
    });

    test('无可见弹窗：登记了钩子也不吃任何按钮', () {
      final List<String> calls = <String>[];
      DictionaryPopupGamepadRegistry.push(
        recordingHooks(calls, visible: false),
      );
      expect(
        tryDictionaryPopupGamepadButton(registry, GamepadButton.dpadDown),
        isFalse,
      );
      expect(calls, isEmpty);
    });

    test('取最近注册且可见的钩子（首页常驻 controller 不抢活跃路由的弹窗）', () {
      final List<String> homeCalls = <String>[];
      final List<String> videoCalls = <String>[];
      DictionaryPopupGamepadRegistry.push(
        recordingHooks(homeCalls, visible: false),
      );
      DictionaryPopupGamepadRegistry.push(recordingHooks(videoCalls));
      expect(
        tryDictionaryPopupGamepadButton(registry, GamepadButton.dpadDown),
        isTrue,
      );
      expect(homeCalls, isEmpty);
      expect(videoCalls, <String>['entry:next']);
    });

    test('registry 为 null（测试宿主）时安全返回 false', () {
      DictionaryPopupGamepadRegistry.push(recordingHooks(<String>[]));
      expect(
        tryDictionaryPopupGamepadButton(null, GamepadButton.dpadDown),
        isFalse,
      );
    });
  });

  group('resolveSurfaceGamepadButton（页面经分派计划解析，含弹窗覆盖层）', () {
    late FushiShortcutRegistry registry;

    setUp(() {
      registry = FushiShortcutRegistry();
      registry.loadDefaults(TargetPlatform.windows);
    });

    test('弹窗可见：阅读器 X/Y 先给弹窗，在弹窗钩子上执行制卡 / 发音', () {
      final List<String> calls = <String>[];
      DictionaryPopupGamepadRegistry.push(recordingHooks(calls));
      final ({ShortcutAction action, bool ranOnPopup})? x =
          resolveSurfaceGamepadButton(
            registry,
            ShortcutSurface.reader,
            GamepadButton.x,
          );
      final ({ShortcutAction action, bool ranOnPopup})? y =
          resolveSurfaceGamepadButton(
            registry,
            ShortcutSurface.reader,
            GamepadButton.y,
          );
      expect(x, (action: ShortcutAction.popupMineEntry, ranOnPopup: true));
      expect(y, (action: ShortcutAction.popupPlayAudio, ranOnPopup: true));
      expect(calls, <String>['mine', 'audio']);
    });

    test('弹窗可见：视频页 X/Y/十字上/十字下先给弹窗', () {
      final List<String> calls = <String>[];
      DictionaryPopupGamepadRegistry.push(recordingHooks(calls));
      final List<({ShortcutAction action, bool ranOnPopup})?> hits =
          <({ShortcutAction action, bool ranOnPopup})?>[
            for (final GamepadButton b in <GamepadButton>[
              GamepadButton.x,
              GamepadButton.y,
              GamepadButton.dpadUp,
              GamepadButton.dpadDown,
            ])
              resolveSurfaceGamepadButton(registry, ShortcutSurface.video, b),
          ];
      expect(hits, <({ShortcutAction action, bool ranOnPopup})>[
        (action: ShortcutAction.popupMineEntry, ranOnPopup: true),
        (action: ShortcutAction.popupPlayAudio, ranOnPopup: true),
        (action: ShortcutAction.popupPrevEntry, ranOnPopup: true),
        (action: ShortcutAction.popupNextEntry, ranOnPopup: true),
      ]);
      expect(calls, <String>['mine', 'audio', 'entry:prev', 'entry:next']);
    });

    test('无可见弹窗：覆盖层不参与，键归页面、钩子不被调用', () {
      final List<String> calls = <String>[];
      DictionaryPopupGamepadRegistry.push(
        recordingHooks(calls, visible: false),
      );
      expect(
        resolveSurfaceGamepadButton(
          registry,
          ShortcutSurface.reader,
          GamepadButton.y,
        ),
        (action: ShortcutAction.readerToggleChrome, ranOnPopup: false),
      );
      expect(
        resolveSurfaceGamepadButton(
          registry,
          ShortcutSurface.video,
          GamepadButton.x,
        ),
        (action: ShortcutAction.videoPreviousSubtitle, ranOnPopup: false),
      );
      expect(calls, isEmpty);
    });

    test('覆盖层排在页面层之后的界面（首页）：弹窗可见时页面专属键仍归页面', () {
      final List<String> calls = <String>[];
      DictionaryPopupGamepadRegistry.push(recordingHooks(calls));
      expect(
        resolveSurfaceGamepadButton(
          registry,
          ShortcutSurface.home,
          GamepadButton.y,
        ),
        (action: ShortcutAction.homeFocusSearch, ranOnPopup: false),
      );
      expect(calls, isEmpty);
    });

    test('弹窗界面自身（视频页弹窗面上的模态选词光标）：命中就在弹窗上执行', () {
      final List<String> calls = <String>[];
      DictionaryPopupGamepadRegistry.push(recordingHooks(calls));
      expect(
        resolveSurfaceGamepadButton(
          registry,
          ShortcutSurface.dictionaryPopup,
          GamepadButton.x,
        ),
        (action: ShortcutAction.popupMineEntry, ranOnPopup: true),
      );
      expect(
        resolveSurfaceGamepadButton(
          registry,
          ShortcutSurface.dictionaryPopup,
          GamepadButton.a,
        ),
        isNull,
      );
      expect(calls, <String>['mine']);
    });

    test('registry 为 null（测试宿主）时返回 null、不碰弹窗', () {
      final List<String> calls = <String>[];
      DictionaryPopupGamepadRegistry.push(recordingHooks(calls));
      expect(
        resolveSurfaceGamepadButton(
          null,
          ShortcutSurface.reader,
          GamepadButton.x,
        ),
        isNull,
      );
      expect(calls, isEmpty);
    });
  });

  group('右摇杆滚动采集', () {
    test('GamepadFrameState 采集 rightStickX/Y 轴', () {
      final GamepadFrameState state = GamepadFrameState();
      state.applyAxis(gp.GamepadAxis.rightStickY, 0.5);
      expect(state.rightStickY, (0.5 * GamepadFrameBits.axisMax).round());
      state.applyAxis(gp.GamepadAxis.rightStickX, -1.0);
      expect(state.rightStickX, -GamepadFrameBits.axisMax);
    });

    test('处理器：死区内不发、死区外每 tick 发归一化偏移且向下为正', () {
      final List<double> emitted = <double>[];
      final GamepadFrameProcessor processor = GamepadFrameProcessor(
        onButton: (_) {},
        onRightStickScroll: emitted.add,
      );
      // 死区内（|8000| 不超过阈值）：不发。
      processor.processFrame(
        buttons: 0,
        leftTrigger: 0,
        rightTrigger: 0,
        stickX: 0,
        stickY: 0,
        rightStickY: GamepadFrameProcessor.rightStickDeadZone,
        nowMs: 0,
      );
      expect(emitted, isEmpty);
      // 推杆向上（插件 +Y=上）→ 滚动向上 = 负值。
      processor.processFrame(
        buttons: 0,
        leftTrigger: 0,
        rightTrigger: 0,
        stickX: 0,
        stickY: 0,
        rightStickY: GamepadFrameBits.axisMax,
        nowMs: 60,
      );
      expect(emitted.single, -1.0);
      // 推杆向下 → 正值，连续 tick 连续发（无边沿检测）。
      processor.processFrame(
        buttons: 0,
        leftTrigger: 0,
        rightTrigger: 0,
        stickX: 0,
        stickY: 0,
        rightStickY: -GamepadFrameBits.axisMax ~/ 2,
        nowMs: 120,
      );
      processor.processFrame(
        buttons: 0,
        leftTrigger: 0,
        rightTrigger: 0,
        stickX: 0,
        stickY: 0,
        rightStickY: -GamepadFrameBits.axisMax ~/ 2,
        nowMs: 180,
      );
      expect(emitted.length, 3);
      expect(emitted[1], greaterThan(0));
      expect(emitted[2], emitted[1]);
    });
  });

  group('派发接线源码守卫（单测只测 tryDictionaryPopupGamepadButton 本体，'
      '接线被删时它们照样绿——这两条钉住两条真实调用链）', () {
    test('桌面轮询：_dispatchButton 在页面 Actions 之后调弹窗兜底', () {
      final String code = maskComments(
        File('lib/src/shortcuts/gamepad_service.dart').readAsStringSync(),
      );
      expect(
        code.contains(
          'if (tryDictionaryPopupGamepadButton(registry, button)) '
          'return;',
        ),
        isTrue,
        reason: '桌面轮询链丢失弹窗兜底：手柄在弹窗上只剩焦点/滚动兜底',
      );
    });

    test('Android 键事件链：全局 wrapper 调同一入口', () {
      final String code = maskComments(
        File('lib/src/shortcuts/global_navigation.dart').readAsStringSync(),
      );
      expect(
        code.contains(
          'tryDictionaryPopupGamepadButton(registry, nativeButton)',
        ),
        isTrue,
        reason: 'Android 链丢失弹窗兜底：手柄弹窗操作变桌面 only',
      );
    });
  });

  group('schema migration v9 → v10（弹窗手柄默认播种）', () {
    /// v9 时代的快照：dictionaryPopup 动作有滚轮/键盘绑定但手柄恒空
    /// （该 scope 当时根本没开手柄通道），popupPlayAudio 尚不存在。
    Map<String, dynamic> v9Snapshot({
      Map<ShortcutAction, ShortcutBindingSet> overrides = const {},
    }) {
      final Map<ShortcutAction, ShortcutBindingSet> defaults =
          ShortcutDefaults.forPlatform(TargetPlatform.windows);
      final Map<String, dynamic> json = <String, dynamic>{
        kShortcutSchemaVersionKey: 9,
      };
      for (final MapEntry<ShortcutAction, ShortcutBindingSet> entry
          in defaults.entries) {
        final ShortcutAction action = entry.key;
        if (action == ShortcutAction.popupPlayAudio) continue; // v9 没有它
        if (overrides.containsKey(action)) {
          json[action.key] = overrides[action]!.toJson();
          continue;
        }
        final List<GamepadBinding> gamepad =
            action.scope == ShortcutScope.dictionaryPopup
            ? const <GamepadBinding>[]
            : entry.value.gamepadBindings;
        json[action.key] = ShortcutBindingSet(
          keyboardBindings: entry.value.keyboardBindings,
          gamepadBindings: gamepad,
          mouseBindings: entry.value.mouseBindings,
          wheelBindings: entry.value.wheelBindings,
        ).toJson();
      }
      return json;
    }

    test('老快照升级后补上弹窗手柄默认；新动作 popupPlayAudio 天然拿默认', () {
      final FushiShortcutRegistry registry = FushiShortcutRegistry();
      registry.loadFromJsonString(
        jsonEncode(v9Snapshot()),
        TargetPlatform.windows,
      );
      expect(
        registry.resolve(
          ShortcutSurface.dictionaryPopup,
          GamepadShortcutInput(GamepadButton.dpadDown),
        ),
        ShortcutAction.popupNextEntry,
      );
      expect(
        registry.resolve(
          ShortcutSurface.dictionaryPopup,
          GamepadShortcutInput(GamepadButton.x),
        ),
        ShortcutAction.popupMineEntry,
      );
      expect(
        registry.resolve(
          ShortcutSurface.dictionaryPopup,
          GamepadShortcutInput(GamepadButton.y),
        ),
        ShortcutAction.popupPlayAudio,
      );
    });

    test('用户自定义的滚轮绑定原样保留（播种只动 gamepad，绝不整组还原）', () {
      // 用户把「下一个词条」改成 Ctrl+滚轮下：迁移后滚轮保持用户值，同时手柄补上。
      final FushiShortcutRegistry registry = FushiShortcutRegistry();
      const WheelBinding userWheel = WheelBinding(
        WheelDirection.down,
        modifiers: <ModifierKey>{ModifierKey.ctrl},
      );
      registry.loadFromJsonString(
        jsonEncode(
          v9Snapshot(
            overrides: <ShortcutAction, ShortcutBindingSet>{
              ShortcutAction.popupNextEntry: const ShortcutBindingSet(
                wheelBindings: <WheelBinding>[userWheel],
              ),
            },
          ),
        ),
        TargetPlatform.windows,
      );
      expect(
        registry.bindingsFor(ShortcutAction.popupNextEntry).wheelBindings,
        <WheelBinding>[userWheel],
      );
      expect(
        registry.resolve(
          ShortcutSurface.dictionaryPopup,
          GamepadShortcutInput(GamepadButton.dpadDown),
        ),
        ShortcutAction.popupNextEntry,
      );
    });
  });
}
