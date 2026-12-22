import 'dart:io';

import 'package:test/test.dart';

/// BUG-518 / TODO-1086 — source-scan guards for the app-OUTSIDE global lookup
/// hotkey (Ctrl+Alt+D) reliability on Windows.
///
/// Independent structural defects made "global lookup does not fire outside
/// the app" possible; these guards lock each fix so a later refactor cannot
/// silently reintroduce them:
///
///   1. (Retired) [DesktopLookupService.stop] used to call the PROCESS-GLOBAL
///      `hotKeyManager.unregisterAll()`, nuking Ctrl+Alt+D whenever the old
///      clipboard/Ctrl+Shift+D service restarted. That service — and its hotkey
///      — was deleted with desktop clipboard lookup, so the guard is gone too.
///
///   2. [GlobalLookupController] used to swallow a failed hotkey `register()`
///      into the temp-file-only `glog`, so a registration failure (key already
///      taken by another app / init-order race) was invisible to the user and
///      the uploadable error log. It must also route the failure through
///      [ErrorLogService] (the user-visible + uploadable diagnostic channel).
///
///   3. The hotkey_manager plugin init contract requires ONE `unregisterAll()`
///      on startup before `register()` is reliable. That init call in main.dart
///      must live on the UNCONDITIONAL desktop path — NOT inside the
///      `restartMarkerArg` branch (which only runs on the migration-restart
///      process), or a normal cold start would never satisfy the contract and
///      the overlay hotkey register could silently fail.
void main() {
  String read(String p) => File(p).readAsStringSync().replaceAll('\r\n', '\n');

  group('global lookup hotkey register failure is visible', () {
    late String controller;
    late String nativeBackend;
    setUpAll(() {
      controller = read('lib/src/lookup/global_lookup_controller.dart');
      // The hotkey_manager calls moved behind GlobalHotKeyBackend (the Linux
      // Wayland portal is the other backend); the invariant is unchanged.
      nativeBackend = read(
        'lib/src/shortcuts/native_global_hotkey_backend.dart',
      );
    });

    test('a failed register() is logged to ErrorLogService (not glog-only)', () {
      // Anchor on the OS-registration CALL rather than a helper NAME: the
      // registration is table-driven now (one helper per action), and pinning
      // whatever the helper happens to be called today makes this guard red on
      // a pure rename while the invariant ("a failed register is visible")
      // never moved. Whatever function performs `hotKeyManager.register(` must
      // reach the user-visible / uploadable ErrorLogService channel from its
      // catch.
      expect(
        controller.contains('hotKeyManager.'),
        isFalse,
        reason: 'the controller registers through GlobalHotKeyBackend only',
      );
      final int at = nativeBackend.indexOf('hotKeyManager.register(');
      expect(
        at,
        greaterThan(-1),
        reason: 'the native backend must register the OS hotkey itself',
      );
      final String fn = nativeBackend.substring(at);
      expect(
        fn.contains('ErrorLogService.instance.log('),
        isTrue,
        reason:
            'a failed hotkey register must surface through the visible '
            'ErrorLogService, not be swallowed into the temp-file glog only',
      );
    });

    test('native backend imports ErrorLogService', () {
      expect(
        nativeBackend.contains(
          "import 'package:fushi/src/utils/misc/error_log_service.dart';",
        ),
        isTrue,
        reason: 'the visibility fix depends on the ErrorLogService import',
      );
    });
  });

  group('hotkey_manager init unregisterAll is on the unconditional path', () {
    late String main;
    setUpAll(() => main = read('lib/app_main.dart'));

    test('main.dart calls hotKeyManager.unregisterAll() on startup', () {
      expect(
        main.contains('hotKeyManager.unregisterAll('),
        isTrue,
        reason: 'the plugin init contract needs one unregisterAll() on start',
      );
    });

    test('startup has no restart-marker branch to hide the init call in', () {
      // The restart contract (TODO-959) now rides the common hidden-window +
      // first-frame reveal path, so main() must not grow a restart-only branch
      // again. If one comes back, the init unregisterAll() must not move into
      // it: a normal cold start would skip plugin init and register() could
      // fail silently.
      expect(
        main.contains('DesktopLifecycleService.restartMarkerArg'),
        isFalse,
        reason:
            'restarted processes reveal through _revealStartupWindow, '
            'not a restart-only startup branch',
      );
      final int initAt = main.indexOf('hotKeyManager.unregisterAll(');
      final int preventCloseAt = main.indexOf('setPreventClose(true)');
      expect(preventCloseAt, greaterThan(-1));
      expect(
        initAt,
        greaterThan(preventCloseAt),
        reason:
            'the init unregisterAll() runs on the unconditional desktop '
            'path after window setup',
      );
    });
  });

  // 整句横幅（弹窗顶部的灰底句子框）已随桌面剪贴板查词一并移除：popup.js 不再
  // 渲染 .global-lookup-sentence，渲染链也不再有 showSentenceBanner 开关。整句
  // 只进制卡 {sentence} 上下文（sentenceContext），这条链必须保留。
  group('整句横幅已移除，整句只进制卡上下文', () {
    late String controllerSrc;
    late String renderSrc;
    late String popupJs;
    late String galOverlaySrc;
    setUpAll(() {
      controllerSrc = read('lib/src/lookup/global_lookup_controller.dart');
      renderSrc = read('lib/src/lookup/global_lookup_render.dart');
      popupJs = read('assets/popup/popup.js');
      galOverlaySrc = read(
        'lib/src/lookup/gal_hook_text_overlay_controller.dart',
      );
    });

    test('showSentenceBanner 开关不再存在（controller / 渲染链 / popup.js）', () {
      expect(
        controllerSrc.contains('showSentenceBanner'),
        isFalse,
        reason: '横幅已删，controller 不得再保留 showSentenceBanner 参数',
      );
      expect(controllerSrc.contains('_showSentenceBanner'), isFalse);
      expect(
        renderSrc.contains('__globalLookupSentence'),
        isFalse,
        reason: '渲染脚本不得再向 popup.js 注入句子横幅文本',
      );
      expect(popupJs.contains('buildGlobalLookupSentenceBanner'), isFalse);
      expect(popupJs.contains('prependSentenceBanner'), isFalse);
      expect(popupJs.contains('__globalLookupSentence'), isFalse);
    });

    test('制卡 sentenceContext 仍用完整 _currentSentence（横幅删掉也不空）', () {
      // 制卡桥读 _miningSentence：调用方捕获的句子（_currentSentence）优先，整段文字
      // 查词没给句子时才退到源文本条上那一句（拍板 design-clipboard-overlay-whole）。
      expect(
        controllerSrc.contains('sentenceContext: _miningSentence'),
        isTrue,
        reason: 'BUG-730：热键窗整句仍进制卡 {sentence}，与横幅无关',
      );
      expect(
        controllerSrc.contains(
          'if (_currentSentence.isNotEmpty) return _currentSentence;',
        ),
        isTrue,
        reason: '捕获到的整句必须优先于源文本条推出来的句子',
      );
    });

    test('游戏台词浮窗点词保留完整句子供制卡', () {
      final int handlerAt = galOverlaySrc.indexOf(
        'Future<void> _onLookupText(',
      );
      expect(handlerAt, greaterThan(-1), reason: '游戏台词浮窗查词入口必须存在');
      final int callAt = galOverlaySrc.indexOf(
        'GlobalLookupController.instance.lookupText(',
        handlerAt,
      );
      expect(callAt, greaterThan(handlerAt));
      final int callEnd = galOverlaySrc.indexOf(');', callAt);
      expect(callEnd, greaterThan(callAt));
      final String call = galOverlaySrc.substring(callAt, callEnd + 2);
      expect(
        call.contains('showSentenceBanner'),
        isFalse,
        reason: '横幅开关已删，调用点不得再传 showSentenceBanner',
      );
      // 句子经 _cardSentenceForGame 过滤：只有旧校准档案仍开着「只用「」内
      // 台词」时才剥掉括号外文字，其余情况原样返回 entry.text。
      expect(
        call.contains('sentence: _cardSentenceForGame(entry, entry.text)'),
        isTrue,
        reason: '制卡需要的完整句子上下文必须继续传入',
      );
      final int filterAt = galOverlaySrc.indexOf(
        'String _cardSentenceForGame(',
      );
      expect(filterAt, greaterThan(-1), reason: '制卡句子过滤入口必须存在');
      final int filterEnd = galOverlaySrc.indexOf(').text;', filterAt);
      expect(filterEnd, greaterThan(filterAt));
      final String filter = galOverlaySrc.substring(filterAt, filterEnd);
      expect(
        filter.contains('galLookupVisibleHookLineText('),
        isTrue,
        reason: '只能走共享的可见台词过滤，不得另起截句逻辑',
      );
      expect(filter.contains('source: source'), isTrue, reason: '过滤的输入必须是完整台词');
    });
  });
}
