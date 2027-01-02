// tests-for-changes: fushi/lib/** packages/flutter_inappwebview_windows/lib/** packages/flutter_inappwebview_linux/lib/**

import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart' hide ModifierKey;
import 'package:flutter_inappwebview_linux/src/in_app_webview/custom_platform_view.dart'
    as linux_webview;
import 'package:flutter_inappwebview_windows/src/in_app_webview/custom_platform_view.dart'
    as win_webview;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/lookup/popup_jump/popup_jump_bar.dart';
import 'package:fushi/src/lookup/popup_jump/popup_jump_geometry.dart';
import 'package:fushi/src/lookup/popup_jump/popup_jump_state.dart';
import 'package:fushi/src/lookup/popup_nav_options.dart';
import 'package:fushi/src/media/video/web_video_session.dart'
    show webVideoKeyBridgeTokens;
import 'package:fushi/src/pages/implementations/dictionary_popup_input_bridge.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_layer.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart'
    show MinePopupResult;
import 'package:fushi/src/pages/implementations/reader_fushi_page.dart'
    show spreadKeyBridgeTokens;
import 'package:fushi/src/shortcuts/context_menu_trigger.dart'
    show ShortcutBindingScope;
import 'package:fushi/src/shortcuts/dictionary_popup_gamepad.dart';
import 'package:fushi/src/shortcuts/input_binding.dart';
import 'package:fushi/src/shortcuts/shortcut_action.dart';
import 'package:fushi/src/shortcuts/shortcut_registry.dart';
import 'package:fushi/src/shortcuts/shortcut_surface.dart';
import 'package:fushi/src/utils/misc/lookup_dismiss_barrier.dart';

import '../helpers/memory_prefs.dart';

/// Issue #6277：指针在查词弹窗内外，上一个 / 下一个词条快捷键（滚轮与键盘）在
/// 小说、漫画、视频等全宿主上行为一致，且弹窗内输入框聚焦时不误抢用户输入。
void main() {
  declareMemoryMediaSourceDb();

  const MethodChannel managerChannel = MethodChannel(
    'com.pichillilorenzo/flutter_inappwebview_manager',
  );
  const int textureId = 6277;
  const MethodChannel viewChannel = MethodChannel(
    'com.pichillilorenzo/custom_platform_view_$textureId',
  );
  const MethodChannel eventsChannel = MethodChannel(
    'com.pichillilorenzo/custom_platform_view_${textureId}_events',
  );

  final List<MethodCall> viewCalls = <MethodCall>[];

  setUp(() {
    viewCalls.clear();
    final TestDefaultBinaryMessenger messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(managerChannel, (MethodCall call) async {
      if (call.method == 'createInAppWebView') return textureId;
      return null;
    });
    messenger.setMockMethodCallHandler(viewChannel, (MethodCall call) async {
      viewCalls.add(call);
      return null;
    });
    messenger.setMockMethodCallHandler(eventsChannel, (_) async => null);
  });

  tearDown(() {
    DictionaryPopupGamepadRegistry.debugClear();
    final TestDefaultBinaryMessenger messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(managerChannel, null);
    messenger.setMockMethodCallHandler(viewChannel, null);
    messenger.setMockMethodCallHandler(eventsChannel, null);
  });

  DictionaryPopupGamepadHooks recordingHooks(List<String> calls) =>
      DictionaryPopupGamepadHooks(
        hasVisiblePopup: () => true,
        entryMove: (bool forward) async =>
            calls.add(forward ? 'entry:next' : 'entry:prev'),
        mineFirstEntry: () async => calls.add('mine'),
        playFirstAudio: () async => calls.add('audio'),
        scrollBy: (double dy) async => calls.add('scroll'),
      );

  FushiShortcutRegistry defaultRegistry() =>
      FushiShortcutRegistry()..loadDefaults(TargetPlatform.windows);

  Future<void> sendWheel(WidgetTester tester, Offset pos, double dy) async {
    await tester.sendEventToBinding(
      PointerScrollEvent(position: pos, scrollDelta: Offset(0, dy)),
    );
    await tester.pump();
  }

  group('指针在弹窗内外：默认 Alt+滚轮（上一个 / 下一个词条）行为一致', () {
    for (final ShortcutSurface surface in const <ShortcutSurface>[
      ShortcutSurface.reader,
      ShortcutSurface.manga,
      ShortcutSurface.video,
    ]) {
      testWidgets('$surface：指针停在 Windows WebView2 弹窗内与弹窗外均触发上/下词条且不滚网页', (
        WidgetTester tester,
      ) async {
        final List<String> calls = <String>[];
        DictionaryPopupGamepadRegistry.push(recordingHooks(calls));
        final FushiShortcutRegistry registry = defaultRegistry();
        int ancestorScrolls = 0;

        await tester.pumpWidget(
          ShortcutBindingScope(
            registry: registry,
            child: MaterialApp(
              home: Scaffold(
                body: Listener(
                  onPointerSignal: (PointerSignalEvent event) =>
                      GestureBinding.instance.pointerSignalResolver.register(
                        event,
                        (PointerSignalEvent _) => ancestorScrolls++,
                      ),
                  child: Stack(
                    children: <Widget>[
                      Positioned.fill(
                        child: LookupDismissBarrier(
                          onTapDismiss: (Offset _) {},
                          onSwipeDismiss: () {},
                          swipeEnabled: false,
                          sensitivity: 0.5,
                          shortcutSurface: surface,
                        ),
                      ),
                      Positioned(
                        left: 100,
                        top: 100,
                        width: 300,
                        height: 220,
                        child: DictionaryPopupLayer(
                          result: null,
                          webViewKey: GlobalKey(),
                          shortcutSurface: surface,
                          onDismiss: () {},
                          onTextSelected: (_, __, ___, ____) {},
                          onLinkClick: (_, __) {},
                          onMineEntry: (_) async =>
                              const MinePopupResult.told(),
                          onDuplicateCheck: (_, __, ___) async => false,
                          overlayWidget: const SizedBox.expand(
                            child: win_webview.CustomPlatformView(),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump();

        const Offset outside = Offset(20, 20);
        final Offset inside = tester.getCenter(
          find.byType(win_webview.CustomPlatformView),
        );
        viewCalls.clear();

        // 1. 指针在弹窗外：Alt+滚轮下/上。
        await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
        await sendWheel(tester, outside, 120);
        await sendWheel(tester, outside, -120);
        expect(calls, <String>['entry:next', 'entry:prev']);

        // 2. 指针移进弹窗内（仅悬停不点击）：Alt+滚轮下/上必须同样生效，且不发给 WebView2。
        calls.clear();
        await sendWheel(tester, inside, 120);
        await sendWheel(tester, inside, -120);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);

        expect(calls, <String>[
          'entry:next',
          'entry:prev',
        ], reason: '$surface 指针停在弹窗内时 Alt+滚轮必须触发上/下一个词条且仅触发一次');
        expect(
          viewCalls.where((MethodCall c) => c.method == 'setScrollDelta'),
          isEmpty,
          reason: '命中弹窗滚轮快捷键时不得同时向 WebView2 转发滚轮滚动',
        );
        expect(ancestorScrolls, 0, reason: '不得穿透给祖先滚动容器');

        // 3. 松开 Alt 后的裸滚轮：照常转发给 WebView2 滚动内容，不切词条。
        calls.clear();
        await sendWheel(tester, inside, 120);
        expect(calls, isEmpty);
        expect(
          viewCalls.where((MethodCall c) => c.method == 'setScrollDelta'),
          hasLength(1),
          reason: '普通裸滚轮必须照常转发给弹窗 WebView 滚动内容',
        );
      });
    }

    testWidgets('Linux WPE 弹窗内 Alt+滚轮在 Flutter 侧单次拦截，不向 WPE 转发以防双触发', (
      WidgetTester tester,
    ) async {
      final List<String> calls = <String>[];
      DictionaryPopupGamepadRegistry.push(recordingHooks(calls));
      final FushiShortcutRegistry registry = defaultRegistry();

      await tester.pumpWidget(
        ShortcutBindingScope(
          registry: registry,
          child: MaterialApp(
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 300,
                  height: 220,
                  child: DictionaryPopupLayer(
                    result: null,
                    webViewKey: GlobalKey(),
                    shortcutSurface: ShortcutSurface.reader,
                    onDismiss: () {},
                    onTextSelected: (_, __, ___, ____) {},
                    onLinkClick: (_, __) {},
                    onMineEntry: (_) async => const MinePopupResult.told(),
                    onDuplicateCheck: (_, __, ___) async => false,
                    overlayWidget: const SizedBox.expand(
                      child: linux_webview.CustomPlatformView(),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();

      final Offset inside = tester.getCenter(
        find.byType(linux_webview.CustomPlatformView),
      );
      viewCalls.clear();

      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await sendWheel(tester, inside, 120);
      await sendWheel(tester, inside, -120);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);

      expect(calls, <String>['entry:next', 'entry:prev']);
      expect(
        viewCalls.where((MethodCall c) => c.method == 'setScrollDelta'),
        isEmpty,
        reason: 'Linux WPE 拦截后不得再发 setScrollDelta，避免与内层 popup.js 双触发',
      );

      // 裸滚轮仍正常发给 WPE。
      calls.clear();
      await sendWheel(tester, inside, 120);
      expect(calls, isEmpty);
      expect(
        viewCalls.where((MethodCall c) => c.method == 'setScrollDelta'),
        hasLength(1),
      );
    });

    testWidgets('弹窗打开期间改绑滚轮快捷键，弹窗内立即按新绑定生效、旧绑定交还网页滚动', (
      WidgetTester tester,
    ) async {
      final List<String> calls = <String>[];
      DictionaryPopupGamepadRegistry.push(recordingHooks(calls));
      final FushiShortcutRegistry registry = defaultRegistry();

      await tester.pumpWidget(
        ShortcutBindingScope(
          registry: registry,
          child: MaterialApp(
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 300,
                  height: 220,
                  child: DictionaryPopupLayer(
                    result: null,
                    webViewKey: GlobalKey(),
                    shortcutSurface: ShortcutSurface.video,
                    onDismiss: () {},
                    onTextSelected: (_, __, ___, ____) {},
                    onLinkClick: (_, __) {},
                    onMineEntry: (_) async => const MinePopupResult.told(),
                    onDuplicateCheck: (_, __, ___) async => false,
                    overlayWidget: const SizedBox.expand(
                      child: win_webview.CustomPlatformView(),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();

      final Offset inside = tester.getCenter(
        find.byType(win_webview.CustomPlatformView),
      );

      registry.updateBinding(
        ShortcutAction.popupNextEntry,
        const ShortcutBindingSet(
          wheelBindings: <WheelBinding>[
            WheelBinding(
              WheelDirection.down,
              modifiers: <ModifierKey>{ModifierKey.shift},
            ),
          ],
        ),
      );
      viewCalls.clear();

      // 旧 Alt+滚轮下不再截获，交还 WebView2 滚动。
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await sendWheel(tester, inside, 120);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      expect(calls, isEmpty);
      expect(
        viewCalls.where((MethodCall c) => c.method == 'setScrollDelta'),
        hasLength(1),
      );

      // 新 Shift+滚轮下立即生效且不滚网页。
      viewCalls.clear();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await sendWheel(tester, inside, 120);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      expect(calls, <String>['entry:next']);
      expect(
        viewCalls.where((MethodCall c) => c.method == 'setScrollDelta'),
        isEmpty,
      );
    });

    testWidgets('PopupJumpBar（竖条与词典书签）悬停时 Alt+滚轮同样触发上/下一个词条', (
      WidgetTester tester,
    ) async {
      final List<String> calls = <String>[];
      DictionaryPopupGamepadRegistry.push(recordingHooks(calls));
      final FushiShortcutRegistry registry = defaultRegistry();
      final List<int> dictJumps = <int>[];
      final PopupJumpState jumpState = PopupJumpState(
        visible: true,
        dictIndex: 0,
        dictTotal: 3,
        entryIndex: 0,
        entryTotal: 4,
        can: PopupJumpCommand.values.toSet(),
        dictionaries: const <PopupJumpDictionary>[
          PopupJumpDictionary(name: '辞書A', onScreen: true),
          PopupJumpDictionary(name: '辞書B'),
          PopupJumpDictionary(name: '辞書C'),
        ],
      );

      for (final PopupNavDisplay display in const <PopupNavDisplay>[
        PopupNavDisplay.bar,
        PopupNavDisplay.tabs,
      ]) {
        calls.clear();
        dictJumps.clear();
        await tester.pumpWidget(
          ShortcutBindingScope(
            registry: registry,
            child: MaterialApp(
              home: Scaffold(
                body: Center(
                  child: SizedBox(
                    width: display == PopupNavDisplay.bar ? 48 : 88,
                    height: 360,
                    child: PopupJumpBar(
                      state: jumpState,
                      config: PopupJumpConfig(display: display, touch: false),
                      side: PopupJumpSide.right,
                      shortcutSurface: ShortcutSurface.manga,
                      onCommand: (_) {},
                      onDictionary: dictJumps.add,
                      onEntry: (_) {},
                      loadEntries: () async => const <PopupJumpEntry>[],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final Finder target = display == PopupNavDisplay.bar
            ? find.byKey(const ValueKey<String>('popup-jump-dictionaries'))
            : find.byKey(const ValueKey<String>('popup-jump-tab-0'));
        final Offset pos = tester.getCenter(target);

        await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
        await sendWheel(tester, pos, 120);
        await sendWheel(tester, pos, -120);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);

        expect(calls, <String>[
          'entry:next',
          'entry:prev',
        ], reason: 'PopupJumpBar($display) 上 Alt+滚轮必须触发上/下一个词条');
        expect(dictJumps, isEmpty);
      }
    });
  });

  group('弹窗键盘回传桥：小键盘、跨宿主一致与输入框聚焦保护', () {
    test('小说 / 漫画 / 视频：小键盘绑定的上/下一个词条经弹窗桥及同类网页键桥正常导出与解析', () {
      const InputBinding num2 = InputBinding(key: LogicalKeyboardKey.numpad2);
      const InputBinding num8 = InputBinding(key: LogicalKeyboardKey.numpad8);
      final FushiShortcutRegistry registry = defaultRegistry()
        ..updateBinding(
          ShortcutAction.popupNextEntry,
          const ShortcutBindingSet(keyboardBindings: <InputBinding>[num2]),
        )
        ..updateBinding(
          ShortcutAction.popupPrevEntry,
          const ShortcutBindingSet(keyboardBindings: <InputBinding>[num8]),
        );

      final DictionaryPopupInputSpec spec = dictionaryPopupInputSpecFor(
        registry: registry,
        actions: const <ShortcutAction>{ShortcutAction.globalBack},
      );
      expect(
        spec.keyTokens,
        containsAll(<String>['Numpad2', 'Numpad8']),
        reason: 'WebView 键盘桥按 DOM code 匹配，小键盘键必须导出 bridgeToken 而非 #<keyId>',
      );
      expect(
        spreadKeyBridgeTokens(
          registry,
          actions: const <ShortcutAction>[
            ShortcutAction.popupNextEntry,
            ShortcutAction.popupPrevEntry,
          ],
        ),
        containsAll(<String>['Numpad2', 'Numpad8']),
      );
      expect(
        webVideoKeyBridgeTokens(registry).popupKeys,
        containsAll(<String>['Numpad2', 'Numpad8']),
      );

      for (final ShortcutSurface surface in const <ShortcutSurface>[
        ShortcutSurface.reader,
        ShortcutSurface.manga,
        ShortcutSurface.video,
      ]) {
        final List<String> calls = <String>[];
        DictionaryPopupGamepadRegistry.debugClear();
        DictionaryPopupGamepadRegistry.push(recordingHooks(calls));
        final SurfaceShortcutHit? nextHit = resolveDictionaryPopupInputToken(
          registry: registry,
          token: 'Numpad2',
          surface: surface,
        );
        final SurfaceShortcutHit? prevHit = resolveDictionaryPopupInputToken(
          registry: registry,
          token: 'Numpad8',
          surface: surface,
        );
        expect(nextHit?.ranOnPopup, isTrue, reason: '$surface Numpad2');
        expect(prevHit?.ranOnPopup, isTrue, reason: '$surface Numpad8');
        expect(calls, <String>['entry:next', 'entry:prev'], reason: '$surface');
      }
    });

    test(
      'dictionaryPopupKeyToken 经 physicalKey 归一化 Shift+符号键并匹配 bridgeToken',
      () {
        const DictionaryPopupInputSpec spec = DictionaryPopupInputSpec(
          keyTokens: <String>['Shift+BracketRight', 'Numpad2'],
        );
        expect(
          dictionaryPopupKeyToken(
            key: LogicalKeyboardKey.braceRight,
            physicalKey: PhysicalKeyboardKey.bracketRight,
            modifiers: const <ModifierKey>{ModifierKey.shift},
            spec: spec,
          ),
          'Shift+BracketRight',
        );
        expect(
          dictionaryPopupKeyToken(
            key: LogicalKeyboardKey.numpad2,
            physicalKey: PhysicalKeyboardKey.numpad2,
            modifiers: const <ModifierKey>{},
            spec: spec,
          ),
          'Numpad2',
        );
      },
    );

    test('弹窗网页键桥脚本保护内容内搜索框 / 表单控件与弹窗模态框，不抢用户输入', () {
      final String js = dictionaryPopupInputBridgeScript(
        const DictionaryPopupInputSpec(keyTokens: <String>['KeyJ', 'Escape']),
        hostOwnsPointer: true,
      );
      expect(js.contains("tag === 'INPUT'"), isTrue);
      expect(js.contains("tag === 'TEXTAREA'"), isTrue);
      expect(js.contains("tag === 'SELECT'"), isTrue);
      expect(js.contains('isContentEditable'), isTrue);
      expect(js.contains('__fushiPopupModalDepth'), isTrue);
    });

    testWidgets('弹窗内 Flutter 输入框聚焦时，不误抢字母 / 方向键快捷键，Esc 仍可关窗', (
      WidgetTester tester,
    ) async {
      final List<String> tokens = <String>[];
      final TextEditingController controller = TextEditingController();
      final FocusNode fieldFocus = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(fieldFocus.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 320,
                height: 220,
                child: DictionaryPopupLayer(
                  result: null,
                  webViewKey: GlobalKey(),
                  onDismiss: () {},
                  onTextSelected: (_, __, ___, ____) {},
                  onLinkClick: (_, __) {},
                  onMineEntry: (_) async => const MinePopupResult.told(),
                  onDuplicateCheck: (_, __, ___) async => false,
                  inputSpec: const DictionaryPopupInputSpec(
                    keyTokens: <String>['KeyJ', 'ArrowRight', 'Escape'],
                  ),
                  onHostInputToken: tokens.add,
                  overlayWidget: Material(
                    child: TextField(
                      controller: controller,
                      focusNode: fieldFocus,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      fieldFocus.requestFocus();
      await tester.pump();
      expect(fieldFocus.hasPrimaryFocus, isTrue);

      await tester.sendKeyEvent(LogicalKeyboardKey.keyJ);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(tokens, isEmpty, reason: '弹窗内输入框聚焦时不得抢走字母与方向键');

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(tokens, <String>['Escape'], reason: '输入框聚焦时 Esc 仍应交回宿主关窗');
    });

    test('弹窗宿主构造点都传递 shortcutSurface（与 LookupDismissBarrier 同口径）', () {
      for (final String path in const <String>[
        'lib/src/pages/base_source_page.dart',
        'lib/src/pages/implementations/dictionary_page_mixin.dart',
        'lib/src/pages/implementations/popup_dictionary_page.dart',
      ]) {
        final String src = File(path).readAsStringSync();
        expect(
          src.contains('shortcutSurface: dictionaryPopupInputSurface,'),
          isTrue,
          reason: '$path 的弹窗层需传 shortcutSurface',
        );
      }
    });
  });
}
