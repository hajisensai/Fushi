// tests-for-changes: fushi/lib/**

import 'dart:io';

import 'package:flutter/services.dart' hide ModifierKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/popup_header_buttons.dart'
    show kPopupTocSearchFeatureEnabled;
import 'package:fushi/src/pages/implementations/dictionary_popup_input_bridge.dart';
import 'package:fushi/src/pages/implementations/popup_settings_injection.dart'
    show popupKeyBindingsJson, popupScopeJsActionIds;
import 'package:fushi/src/shortcuts/dictionary_popup_gamepad.dart';
import 'package:fushi/src/shortcuts/input_binding.dart';
import 'package:fushi/src/shortcuts/shortcut_action.dart';
import 'package:fushi/src/shortcuts/shortcut_defaults.dart';
import 'package:fushi/src/shortcuts/shortcut_registry.dart';
import 'package:fushi/src/shortcuts/shortcut_surface.dart';
import 'package:fushi/src/shortcuts/surface_shortcut_dispatch.dart';

/// 查词弹窗「目录」「内容内搜索」（PR #5330）走快捷键注册表 + 弹窗覆盖层：弹窗可见时
/// T / Ctrl+F（⌘F）/ 手柄 Select 归弹窗，弹窗关着时键照旧归页面；app 内 Dart 是唯一
/// 消费者（popup.js 的键盘判定被注入 null 关掉，按键经键桥交回 Flutter）。
void main() {
  tearDown(DictionaryPopupGamepadRegistry.debugClear);

  const InputBinding keyT = InputBinding(key: LogicalKeyboardKey.keyT);
  const InputBinding ctrlF = InputBinding(
    key: LogicalKeyboardKey.keyF,
    modifiers: <ModifierKey>{ModifierKey.ctrl},
  );
  const InputBinding metaF = InputBinding(
    key: LogicalKeyboardKey.keyF,
    modifiers: <ModifierKey>{ModifierKey.meta},
  );
  const GamepadBinding select = GamepadBinding(GamepadButton.select);

  FushiShortcutRegistry registryFor(TargetPlatform platform) =>
      FushiShortcutRegistry()..loadDefaults(platform);

  ShortcutAction? resolve(
    FushiShortcutRegistry registry,
    ShortcutSurface surface,
    ShortcutInput input, {
    required bool popupVisible,
  }) => registry.resolveInLayers(
    surface.resolutionLayers(dictionaryPopupVisible: popupVisible),
    input,
  );

  group('出厂绑定', () {
    test('桌面：T + 手柄 Select 开关目录，Ctrl+F 打开搜索（搜索不配手柄）', () {
      final Map<ShortcutAction, ShortcutBindingSet> d =
          ShortcutDefaults.forPlatform(TargetPlatform.windows);
      expect(d[ShortcutAction.popupToggleToc]!.keyboardBindings, <InputBinding>[
        keyT,
      ]);
      expect(
        d[ShortcutAction.popupToggleToc]!.gamepadBindings,
        <GamepadBinding>[select],
      );
      expect(d[ShortcutAction.popupOpenFind]!.keyboardBindings, <InputBinding>[
        ctrlF,
      ]);
      expect(d[ShortcutAction.popupOpenFind]!.gamepadBindings, isEmpty);
    });

    test('macOS：搜索是 ⌘F', () {
      expect(
        ShortcutDefaults.forPlatform(
          TargetPlatform.macOS,
        )[ShortcutAction.popupOpenFind]!.keyboardBindings,
        <InputBinding>[metaF],
      );
    });

    test('移动端：弹窗 scope 不给键盘默认，手柄 Select 保留', () {
      for (final TargetPlatform p in <TargetPlatform>[
        TargetPlatform.android,
        TargetPlatform.iOS,
      ]) {
        final Map<ShortcutAction, ShortcutBindingSet> d =
            ShortcutDefaults.forPlatform(p);
        expect(d[ShortcutAction.popupToggleToc]!.keyboardBindings, isEmpty);
        expect(
          d[ShortcutAction.popupToggleToc]!.gamepadBindings,
          <GamepadBinding>[select],
        );
        expect(d[ShortcutAction.popupOpenFind]!.keyboardBindings, isEmpty);
      }
    });

    test('出厂表里没有别的动作占手柄 Select', () {
      for (final TargetPlatform p in TargetPlatform.values) {
        ShortcutDefaults.forPlatform(p).forEach((
          ShortcutAction action,
          ShortcutBindingSet set,
        ) {
          if (action == ShortcutAction.popupToggleToc) return;
          expect(
            set.gamepadBindings,
            isNot(contains(select)),
            reason: '$p $action',
          );
        });
      }
    });
  });

  group('弹窗覆盖层的解析（分派计划）', () {
    final FushiShortcutRegistry win = registryFor(TargetPlatform.windows);
    final FushiShortcutRegistry mac = registryFor(TargetPlatform.macOS);

    test(
      '阅读器：弹窗可见时 T / Ctrl+F 归弹窗，关着时是 readerOpenMenu / readerOpenNavigation',
      () {
        final ShortcutInput t = KeyboardShortcutInput.binding(keyT);
        final ShortcutInput f = KeyboardShortcutInput.binding(ctrlF);
        expect(
          resolve(win, ShortcutSurface.reader, t, popupVisible: true),
          ShortcutAction.popupToggleToc,
        );
        expect(
          resolve(win, ShortcutSurface.reader, t, popupVisible: false),
          ShortcutAction.readerOpenMenu,
        );
        expect(
          resolve(win, ShortcutSurface.reader, f, popupVisible: true),
          ShortcutAction.popupOpenFind,
        );
        expect(
          resolve(win, ShortcutSurface.reader, f, popupVisible: false),
          ShortcutAction.readerOpenNavigation,
        );
        final ShortcutInput cmdF = KeyboardShortcutInput.binding(metaF);
        expect(
          resolve(mac, ShortcutSurface.reader, cmdF, popupVisible: true),
          ShortcutAction.popupOpenFind,
        );
        expect(
          resolve(mac, ShortcutSurface.reader, cmdF, popupVisible: false),
          ShortcutAction.readerOpenNavigation,
        );
      },
    );

    test('视频页：弹窗可见时 Ctrl+F 归弹窗，关着时是字幕列表搜索', () {
      final ShortcutInput f = KeyboardShortcutInput.binding(ctrlF);
      expect(
        resolve(win, ShortcutSurface.video, f, popupVisible: true),
        ShortcutAction.popupOpenFind,
      );
      expect(
        resolve(win, ShortcutSurface.video, f, popupVisible: false),
        ShortcutAction.videoSearchSubtitleList,
      );
    });

    test('漫画 / 音乐 / 复习页 / app 根：没有页面占 T / Ctrl+F，弹窗可见时归弹窗', () {
      for (final ShortcutSurface s in <ShortcutSurface>[
        ShortcutSurface.manga,
        ShortcutSurface.musicLibrary,
        ShortcutSurface.musicPlayer,
        ShortcutSurface.srsReview,
        ShortcutSurface.appRoot,
      ]) {
        expect(
          resolve(
            win,
            s,
            KeyboardShortcutInput.binding(keyT),
            popupVisible: true,
          ),
          ShortcutAction.popupToggleToc,
          reason: '$s',
        );
        expect(
          resolve(
            win,
            s,
            KeyboardShortcutInput.binding(ctrlF),
            popupVisible: true,
          ),
          ShortcutAction.popupOpenFind,
          reason: '$s',
        );
        expect(
          resolve(
            win,
            s,
            KeyboardShortcutInput.binding(keyT),
            popupVisible: false,
          ),
          isNot(ShortcutAction.popupToggleToc),
          reason: '$s：弹窗关着时覆盖层不生效',
        );
      }
    });

    test('首页 / 浏览器：Flutter 持焦时 Ctrl+F 仍归页面搜索（覆盖层在页面层之后，登记为有意遮蔽）', () {
      expect(
        resolve(
          win,
          ShortcutSurface.home,
          KeyboardShortcutInput.binding(ctrlF),
          popupVisible: true,
        ),
        ShortcutAction.librarySearch,
      );
      expect(
        resolve(
          win,
          ShortcutSurface.webBrowser,
          KeyboardShortcutInput.binding(ctrlF),
          popupVisible: true,
        ),
        ShortcutAction.webBrowserFindInPage,
      );
      // 首页 / 浏览器没占 T：弹窗可见时 T 照样开目录。
      expect(
        resolve(
          win,
          ShortcutSurface.home,
          KeyboardShortcutInput.binding(keyT),
          popupVisible: true,
        ),
        ShortcutAction.popupToggleToc,
      );
    });

    test('手柄 Select：弹窗可见时每个带覆盖层的界面都开关目录', () {
      for (final ShortcutSurface s in ShortcutSurface.values) {
        final bool hasOverlay =
            s.resolutionLayers(dictionaryPopupVisible: true).length !=
            s.resolutionLayers(dictionaryPopupVisible: false).length;
        if (!hasOverlay) continue;
        expect(
          resolve(
            win,
            s,
            const GamepadShortcutInput(GamepadButton.select),
            popupVisible: true,
          ),
          ShortcutAction.popupToggleToc,
          reason: '$s',
        );
        expect(
          resolve(
            win,
            s,
            const GamepadShortcutInput(GamepadButton.select),
            popupVisible: false,
          ),
          isNull,
          reason: '$s：弹窗关着时 Select 不归任何页面动作',
        );
      }
    });

    test('默认表下这些遮蔽都已登记：设置页不报冲突', () {
      for (final FushiShortcutRegistry r in <FushiShortcutRegistry>[win, mac]) {
        for (final ShortcutAction a in <ShortcutAction>[
          ShortcutAction.popupToggleToc,
          ShortcutAction.popupOpenFind,
        ]) {
          for (final Object b in <Object>[
            ...r.bindingsFor(a).keyboardBindings,
            ...r.bindingsFor(a).gamepadBindings,
          ]) {
            expect(r.findConflict(a, b), isNull, reason: '$a $b');
          }
        }
      }
    });
  });

  group('执行体（弹窗钩子）', () {
    test('目录 / 搜索经钩子在可见弹窗上执行；表面没有对应钩子时不认领', () {
      final List<String> calls = <String>[];
      final DictionaryPopupGamepadHooks hooks = DictionaryPopupGamepadHooks(
        hasVisiblePopup: () => true,
        entryMove: (bool forward) async {},
        mineFirstEntry: () async {},
        playFirstAudio: () async {},
        scrollBy: (double dy) async {},
        toggleToc: () async => calls.add('toc'),
        openFind: () async => calls.add('find'),
      );
      expect(
        runDictionaryPopupAction(hooks, ShortcutAction.popupToggleToc),
        kPopupTocSearchFeatureEnabled ? isTrue : isFalse,
      );
      expect(
        runDictionaryPopupAction(hooks, ShortcutAction.popupOpenFind),
        kPopupTocSearchFeatureEnabled ? isTrue : isFalse,
      );
      expect(
        calls,
        kPopupTocSearchFeatureEnabled ? <String>['toc', 'find'] : isEmpty,
      );

      // 游戏内查词卡片：只有目录钩子（卡片拿不到键盘，不接搜索）。
      final DictionaryPopupGamepadHooks bare = DictionaryPopupGamepadHooks(
        hasVisiblePopup: () => true,
        entryMove: (bool forward) async {},
        mineFirstEntry: () async {},
        playFirstAudio: () async {},
        scrollBy: (double dy) async {},
      );
      expect(
        runDictionaryPopupAction(bare, ShortcutAction.popupToggleToc),
        isFalse,
      );
      expect(
        runDictionaryPopupAction(bare, ShortcutAction.popupOpenFind),
        isFalse,
      );
    });

    test('上 / 下一个词典、到顶 / 到底：动作 id 与 popup.js 登记源一致；没接的表面不认领', () {
      final List<String> calls = <String>[];
      DictionaryPopupGamepadHooks hooksWith(
        Future<void> Function(DictionaryPopupJump target)? jump,
      ) => DictionaryPopupGamepadHooks(
        hasVisiblePopup: () => true,
        entryMove: (bool forward) async {},
        mineFirstEntry: () async {},
        playFirstAudio: () async {},
        scrollBy: (double dy) async {},
        jump: jump,
      );
      final DictionaryPopupGamepadHooks hooks = hooksWith(
        (DictionaryPopupJump target) async => calls.add(target.actionId),
      );
      const List<ShortcutAction> actions = <ShortcutAction>[
        ShortcutAction.popupPrevDictionary,
        ShortcutAction.popupNextDictionary,
        ShortcutAction.popupScrollTop,
        ShortcutAction.popupScrollBottom,
      ];
      for (final ShortcutAction action in actions) {
        expect(runDictionaryPopupAction(hooks, action), isTrue);
        expect(runDictionaryPopupAction(hooksWith(null), action), isFalse);
      }
      expect(calls, <String?>[
        for (final ShortcutAction action in actions)
          popupScopeJsActionIds[action],
      ]);
    });

    test('键盘 T 经共享入口：弹窗可见时在弹窗上执行，不再交给阅读器菜单', () {
      final List<String> calls = <String>[];
      DictionaryPopupGamepadRegistry.push(
        DictionaryPopupGamepadHooks(
          hasVisiblePopup: () => true,
          entryMove: (bool forward) async {},
          mineFirstEntry: () async {},
          playFirstAudio: () async {},
          scrollBy: (double dy) async {},
          toggleToc: () async => calls.add('toc'),
          openFind: () async => calls.add('find'),
        ),
      );
      final FushiShortcutRegistry r = registryFor(TargetPlatform.windows);
      final SurfaceShortcutHit? hit = resolveSurfaceShortcut(
        r,
        ShortcutSurface.reader,
        KeyboardShortcutInput.binding(keyT),
      );
      expect(hit, (
        action: ShortcutAction.popupToggleToc,
        ranOnPopup: kPopupTocSearchFeatureEnabled,
      ));
      // 弹窗持焦时按键回传的 token 走同一张计划。
      final SurfaceShortcutHit? viaToken = resolveDictionaryPopupInputToken(
        registry: r,
        token: ctrlF.serialize(),
        surface: ShortcutSurface.reader,
      );
      expect(viaToken, (
        action: ShortcutAction.popupOpenFind,
        ranOnPopup: kPopupTocSearchFeatureEnabled,
      ));
      expect(
        calls,
        kPopupTocSearchFeatureEnabled ? <String>['toc', 'find'] : isEmpty,
      );
    });

    test('弹窗动作的 in-app 落点是弹窗统一执行体：上 / 下一个词条经 fushiPopupRunAction', () {
      // 目录菜单 / 搜索条开着时，手柄十字键（popupNext/PrevEntry 的钩子）要在菜单里移动 /
      // 跳命中——那个判定只在 popup.js 的 fushiPopupRunAction 里，钩子必须走它。
      final String controller = File(
        'lib/src/pages/implementations/dictionary_popup_controller.dart',
      ).readAsStringSync();
      expect(
        controller,
        contains("target()?.runPopupAction(forward ? 'next' : 'prev')"),
      );
      expect(
        controller,
        contains('toggleToc: () async => target()?.toggleTableOfContents()'),
      );
      expect(
        controller,
        contains('openFind: () async => target()?.openFind()'),
      );
    });
  });

  group('单一消费者', () {
    test('目录 / 搜索在 JS 动作表里登记（app 外查词窗 / 扩展由 popup.js 判定）', () {
      expect(popupScopeJsActionIds[ShortcutAction.popupToggleToc], 'toc');
      expect(popupScopeJsActionIds[ShortcutAction.popupOpenFind], 'find');
      final String json = popupKeyBindingsJson(
        registryFor(TargetPlatform.windows),
      );
      expect(json, contains('"toc":[{"key":"t","mods":[]}]'));
      expect(json, contains('"find":[{"key":"f","mods":["ctrl"]}]'));
    });

    test('app 内：T / Ctrl+F 在弹窗回传表里（弹窗持焦时交回 Dart），JS 判定注入 null', () {
      final DictionaryPopupInputSpec spec = dictionaryPopupInputSpecFor(
        registry: registryFor(TargetPlatform.windows),
        actions: const <ShortcutAction>[],
      );
      expect(
        spec.keyTokens,
        containsAll(<String>[keyT.serialize(), ctrlF.serialize()]),
      );
      final String injection = File(
        'lib/src/pages/implementations/popup_settings_injection.dart',
      ).readAsStringSync();
      expect(
        injection,
        contains(
          'final String popupKeyBindings = options.globalLookup\n'
          '      ? popupKeyBindingsJson(appModel.shortcutRegistry)',
        ),
      );
      expect(
        injection,
        contains(r'window.__fushiPopupKeyBindings = $popupKeyBindings;'),
      );
    });

    test('popup.js 不再有绕开注入表的第二个 T / Ctrl+F 监听', () {
      final String js = File('assets/popup/popup.js').readAsStringSync();
      expect(js, isNot(contains('__fushiTocKeyListener')));
      expect(
        js,
        contains(
          "const FUSHI_POPUP_ACTIONS = ['mine', 'next', 'prev', 'audio', 'toc', 'find'];",
        ),
      );
    });
  });
}
