import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart' show Expression, TryStatement;
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/shortcuts/dictionary_popup_gamepad.dart';
import 'package:fushi/src/shortcuts/gamepad_service.dart';
import 'package:fushi/src/shortcuts/input_binding.dart';
import 'package:fushi/src/shortcuts/shortcut_registry.dart';

import '../helpers/source_guard.dart';

import '../helpers/dart_decl_ast.dart';

/// 手柄重设计 P5：游戏内查词卡片的独占手柄路由（行为 + 三层接线源码守卫）。
void main() {
  tearDown(() {
    GalIngameLookupGamepadRoute.debugClear();
    DictionaryPopupGamepadRegistry.debugClear();
  });

  DictionaryPopupGamepadHooks recordingHooks(
    List<String> calls, {
    bool Function()? visible,
  }) {
    return DictionaryPopupGamepadHooks(
      hasVisiblePopup: visible ?? () => true,
      entryMove: (bool forward) async =>
          calls.add(forward ? 'entry:next' : 'entry:prev'),
      mineFirstEntry: () async => calls.add('mine'),
      playFirstAudio: () async => calls.add('audio'),
      scrollBy: (double dy) async => calls.add('scroll:$dy'),
    );
  }

  group('GalIngameLookupGamepadRoute', () {
    test('卡片可见性门控：不可见 / 未设置 / 清除后 current 均为 null', () {
      expect(GalIngameLookupGamepadRoute.current, isNull);
      bool visible = false;
      GalIngameLookupGamepadRoute.set(
        recordingHooks(<String>[], visible: () => visible),
      );
      expect(GalIngameLookupGamepadRoute.current, isNull);
      visible = true;
      expect(GalIngameLookupGamepadRoute.current, isNotNull);
      GalIngameLookupGamepadRoute.set(null);
      expect(GalIngameLookupGamepadRoute.current, isNull);
    });

    test('dispatchDictionaryPopupGamepadButton 对独占钩子按弹窗绑定派发', () {
      final FushiShortcutRegistry registry = FushiShortcutRegistry()
        ..loadDefaults(TargetPlatform.windows);
      final List<String> calls = <String>[];
      final DictionaryPopupGamepadHooks hooks = recordingHooks(calls);
      expect(
        dispatchDictionaryPopupGamepadButton(
          hooks,
          registry,
          GamepadButton.dpadDown,
        ),
        isTrue,
      );
      expect(
        dispatchDictionaryPopupGamepadButton(hooks, registry, GamepadButton.y),
        isTrue,
      );
      // 未绑定按钮返回 false——独占吞掉与否由 GamepadService 的前置步骤决定，
      // 不由本函数决定（app 内兜底路径要靠 false 放行滚动/焦点兜底）。
      expect(
        dispatchDictionaryPopupGamepadButton(hooks, registry, GamepadButton.b),
        isFalse,
      );
      expect(calls, <String>['entry:next', 'audio']);
    });
  });

  group('接线源码守卫', () {
    test('GamepadService 四条分发通道都过独占路由（按钮吞掉一切/摇杆吞掉/右摇杆优先卡片）', () {
      final String code = maskComments(
        File('lib/src/shortcuts/gamepad_service.dart').readAsStringSync(),
      );
      // 按钮：独占命中后 return（吞掉一切，绝不落到页面 Actions / 焦点 / 返回）。
      expect(
        code.contains(
          'dispatchDictionaryPopupGamepadButton('
          'galHooks, registry, button);',
        ),
        isTrue,
        reason: '按钮通道缺独占前置：游戏里按手柄会驱动后台 app UI',
      );
      // 左摇杆与长按：独占期间直接吞掉。
      expect(
        RegExp(
          r'void _dispatchStickMove\([\s\S]{0,200}'
          r'GalIngameLookupGamepadRoute\.current != null\) return;',
        ).hasMatch(code),
        isTrue,
        reason: '左摇杆通道缺独占吞噬：后台 app 焦点会被游戏里的摇杆挪走',
      );
      expect(
        RegExp(
          r'void _dispatchLongPress\([\s\S]{0,200}'
          r'GalIngameLookupGamepadRoute\.current != null\) return;',
        ).hasMatch(code),
        isTrue,
        reason: '长按通道缺独占吞噬',
      );
      // 右摇杆：独占路由优先于 app 内弹窗登记栈。
      expect(
        code.contains('GalIngameLookupGamepadRoute.current ??'),
        isTrue,
        reason: '右摇杆通道没有优先卡片：游戏内卡片滚不动',
      );
    });

    test('host JS 暴露 gamepadAction 且转发到 popup.js 既有入口', () {
      final String js = File(
        'assets/popup/global_lookup_host.js',
      ).readAsStringSync();
      expect(
        js.contains('gamepadAction: gamepadAction,'),
        isTrue,
        reason: 'host 未导出 gamepadAction：native ExecuteScript 打不到',
      );
      // 词条导航 / 制卡 / 发音统一走 popup.js 的 fushiPopupRunAction（与弹窗内键盘、
      // 滚轮同一个执行体），右摇杆滚动走 fushiPopupScrollBy。
      for (final String entry in <String>[
        'win.fushiPopupRunAction(action)',
        'fushiPopupScrollBy',
      ]) {
        expect(
          js.contains(entry),
          isTrue,
          reason: 'gamepadAction 必须复用既有入口 $entry，不另起桥',
        );
      }
    });

    test('native 两侧接线：方法分发 + 动作白名单', () {
      final String fw = File(
        'windows/runner/flutter_window.cpp',
      ).readAsStringSync();
      expect(
        fw.contains('method == "gamepadAction"'),
        isTrue,
        reason: 'MethodChannel 缺 gamepadAction 分发',
      );
      final String glw = File(
        'windows/runner/global_lookup_window.cpp',
      ).readAsStringSync();
      // 只查符号存在不够（改名/删执行都可能漏）：切出 DispatchGamepadAction 函数
      // 体，白名单数组与「未命中即 return」的执行判据必须都在其中。
      final String dispatch = methodBody(
        glw,
        'void GlobalLookupWindow::DispatchGamepadAction(',
      );
      final int execute = dispatch.indexOf('webview_->ExecuteScript');
      final int allowed = dispatch.indexOf('kAllowedActions');
      final int reject = dispatch.indexOf(
        RegExp(r'if \(!allowed\) \{\s*return;\s*\}'),
      );
      expect(allowed, isNonNegative);
      expect(reject, greaterThan(allowed), reason: '白名单未命中即 return');
      expect(execute, greaterThan(reject), reason: '动作名必须走白名单再拼 ExecuteScript');
      expect(
        dispatch.contains('window.__globalLookupHost.gamepadAction('),
        isTrue,
      );
    });

    test('gal 控制器：独占谓词必须带前台门，route 作废必须无条件', () {
      final DartSource controller = DartSource.file(
        'lib/src/lookup/gal_ingame_lookup_controller.dart',
      );
      final Expression hook = callsNamed(
        controller.body('start'),
        'GalIngameLookupGamepadRoute',
      ).single;
      expect(hook.toSource(), startsWith('GalIngameLookupGamepadRoute.set('));
      expect(countExpressions(hook, "_dispatchGamepadAction('mine')"), 1);

      // 独占的**前提**是「游戏在前台、app 在后台，手柄输入属于游戏那一侧」。少了
      // 前台门，用户在游戏里查了词、不 dismiss 直接 Alt-Tab 回 Fushi，卡片仍活着
      // ⇒ app 内按钮 / 左摇杆 / 长按被全吞，连 B 都吞，没有任何出路。
      //
      // 注意这里**不**守「会话结束清路由」：那条不变式其实由
      // GalIngameLookupGamepadRoute.current 的可见性过滤兜住，而按字面去守
      // `set(null);` 会匹配到 @visibleForTesting 的 stopForTesting —— 守卫看着绿，
      // 一天都没守住东西。
      final Expression predicate = namedArgumentIn(hook, 'hasVisiblePopup');
      expect(
        countExpressions(
          predicate,
          '!DesktopForegroundGuard.isForegroundOwnedByCurrentProcess()',
        ),
        1,
        reason: '独占谓词缺前台门 = Alt-Tab 回 app 后手柄全哑，B 也退不出去',
      );

      // hide() 是尽力而为的视觉收尾（WebView2 崩溃 / 窗口已销毁会抛）；作废 route 是
      // 账本，必须无条件发生。写在 await 之后就会被跳过，_activeRoute 残留非空 ⇒
      // 本会话剩余时间手柄被全吞。
      final TryStatement hide =
          nodesOf<TryStatement>(
            controller.body('_hideThenInvalidateRoute'),
          ).singleWhere(
            (TryStatement node) => callsNamed(node.body, 'hide').isNotEmpty,
          );
      expect(
        hasStatement(
          hide.finallyBlock!,
          'GlobalLookupChannel.invalidateRoute(route);',
        ),
        isTrue,
        reason: 'hide() 抛出时 route 作废被跳过 = 手柄本会话全吞',
      );
    });

    test('gal 卡片 host：gamepadAction 必须触发重采，否则游戏里画面不动', () {
      final String js = maskJsComments(
        File('assets/popup/global_lookup_host.js').readAsStringSync(),
      );
      final String jsBody = methodBody(
        js,
        'function gamepadAction(',
        lexicon: SourceLexicon.js,
      );
      expect(
        jsBody.contains('requestGalFrameDirty('),
        isTrue,
        reason: 'gamepadAction 不触发重采 = 右摇杆滚动在游戏里看不到任何变化',
      );
    });
  });
}
