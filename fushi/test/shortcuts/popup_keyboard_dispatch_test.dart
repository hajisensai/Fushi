// tests-for-changes: fushi/lib/**

import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart' as ast;

import 'package:flutter/services.dart' hide ModifierKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/media/manga/reader/page/manga_reader_input.dart';
import 'package:fushi/src/media/video/video_player_shortcuts.dart';
import 'package:fushi/src/media/video/web_video_session.dart'
    show webVideoKeyBridgeScript, webVideoKeyBridgeTokens;
import 'package:fushi/src/pages/implementations/dictionary_popup_input_bridge.dart';
import 'package:fushi/src/pages/implementations/reader_fushi_page.dart'
    show kLyricsBridgedActions, kSpreadBridgedActions;
import 'package:fushi/src/pages/implementations/srs/srs_review_page.dart'
    show srsReviewBridgeTokens, srsReviewPopupBridgeTokens;
import 'package:fushi/src/shortcuts/dictionary_popup_gamepad.dart';
import 'package:fushi/src/shortcuts/global_navigation.dart';
import 'package:fushi/src/shortcuts/input_binding.dart';
import 'package:fushi/src/shortcuts/shortcut_action.dart';
import 'package:fushi/src/shortcuts/shortcut_registry.dart';
import 'package:fushi/src/shortcuts/shortcut_surface.dart';
import 'package:fushi/src/shortcuts/surface_shortcut_dispatch.dart';

import '../helpers/ast_receiver.dart' show isBareCall;
import '../helpers/dart_decl_ast.dart' show nodesOf;
import '../helpers/motion_gate_scan.dart' show libraryOf;
import '../helpers/source_corpus.dart';
import '../helpers/source_corpus_ast.dart';

/// BUG-5968：查词弹窗的键盘绑定（上 / 下一个词条、制卡、发音）在每个 app 内宿主上都要
/// 按得动——此前只有视频页手接的制卡一个键可达，「上 / 下一个词条」「发音」在设置里配得
/// 上、在视频 / 阅读器 / 漫画 / 首页 / 浏览器 / 音乐 / 复习页上按了全都没反应，弹窗一持焦
/// 连制卡也失效。
void main() {
  tearDown(DictionaryPopupGamepadRegistry.debugClear);

  DictionaryPopupGamepadHooks recordingHooks(List<String> calls) =>
      DictionaryPopupGamepadHooks(
        hasVisiblePopup: () => true,
        entryMove: (bool forward) async =>
            calls.add(forward ? 'entry:next' : 'entry:prev'),
        mineFirstEntry: () async => calls.add('mine'),
        playFirstAudio: () async => calls.add('audio'),
        scrollBy: (double dy) async => calls.add('scroll'),
      );

  const InputBinding keyN = InputBinding(
    key: LogicalKeyboardKey.keyN,
    modifiers: <ModifierKey>{ModifierKey.alt},
  );
  const InputBinding keyP = InputBinding(
    key: LogicalKeyboardKey.keyP,
    modifiers: <ModifierKey>{ModifierKey.alt},
  );
  const InputBinding keyR = InputBinding(
    key: LogicalKeyboardKey.keyR,
    modifiers: <ModifierKey>{ModifierKey.alt},
  );
  const InputBinding ctrlEnter = InputBinding(
    key: LogicalKeyboardKey.enter,
    modifiers: <ModifierKey>{ModifierKey.ctrl},
  );

  /// 出厂表 + 用户给弹窗三个动作绑的键盘键（Alt+N / Alt+P / Alt+R，出厂表里没人占）。
  FushiShortcutRegistry userRegistry() => FushiShortcutRegistry()
    ..loadDefaults(TargetPlatform.windows)
    ..updateBinding(
      ShortcutAction.popupNextEntry,
      const ShortcutBindingSet(keyboardBindings: <InputBinding>[keyN]),
    )
    ..updateBinding(
      ShortcutAction.popupPrevEntry,
      const ShortcutBindingSet(keyboardBindings: <InputBinding>[keyP]),
    )
    ..updateBinding(
      ShortcutAction.popupPlayAudio,
      const ShortcutBindingSet(keyboardBindings: <InputBinding>[keyR]),
    );

  bool hasOverlay(ShortcutSurface s) =>
      s.resolutionLayers(dictionaryPopupVisible: true).length !=
      s.resolutionLayers(dictionaryPopupVisible: false).length;

  final List<ShortcutSurface> overlaySurfaces = ShortcutSurface.values
      .where(hasOverlay)
      .toList();

  final Map<InputBinding, String> expectedCall = <InputBinding, String>{
    keyN: 'entry:next',
    keyP: 'entry:prev',
    keyR: 'audio',
    ctrlEnter: 'mine',
  };

  group('分派计划', () {
    test('每个带弹窗覆盖层的界面：覆盖层在键盘与手柄上都覆盖全部弹窗动作', () {
      expect(overlaySurfaces, isNotEmpty);
      for (final ShortcutSurface surface in overlaySurfaces) {
        final List<ScopeLayer> overlay = surface
            .resolutionLayers(dictionaryPopupVisible: true)
            .where(
              (ScopeLayer l) => l.dispatch == ShortcutLayerDispatch.overlay,
            )
            .toList();
        for (final ShortcutAction action in ShortcutAction.actionsForScope(
          ShortcutScope.dictionaryPopup,
        )) {
          for (final ShortcutChannel channel in <ShortcutChannel>[
            ShortcutChannel.keyboard,
            ShortcutChannel.gamepad,
          ]) {
            expect(
              overlay.any((ScopeLayer l) => l.covers(action, channel)),
              isTrue,
              reason: '$surface 的弹窗覆盖层不覆盖 $action 的 $channel 通道',
            );
          }
        }
      }
    });
  });

  group('resolveSurfaceShortcut（页面键盘解析的共享入口）', () {
    test('每个界面：弹窗可见时四个弹窗动作的键盘绑定都在弹窗上执行', () {
      final FushiShortcutRegistry registry = userRegistry();
      for (final ShortcutSurface surface in overlaySurfaces) {
        for (final MapEntry<InputBinding, String> e in expectedCall.entries) {
          final List<String> calls = <String>[];
          DictionaryPopupGamepadRegistry.debugClear();
          DictionaryPopupGamepadRegistry.push(recordingHooks(calls));
          final SurfaceShortcutHit? hit = resolveSurfaceShortcut(
            registry,
            surface,
            KeyboardShortcutInput.binding(e.key),
          );
          expect(
            hit?.ranOnPopup,
            isTrue,
            reason: '$surface 上 ${e.key.serialize()} 没落到弹窗上',
          );
          expect(calls, <String>[e.value], reason: '$surface');
        }
      }
    });

    test('没有可见弹窗时弹窗动作不参与解析，键照旧归页面', () {
      final FushiShortcutRegistry registry = userRegistry();
      for (final ShortcutSurface surface in overlaySurfaces) {
        final SurfaceShortcutHit? hit = resolveSurfaceShortcut(
          registry,
          surface,
          KeyboardShortcutInput.binding(keyN),
        );
        expect(hit, isNull, reason: '$surface');
      }
    });

    test('长按的重复沿：算已消费，但不重复执行', () {
      final List<String> calls = <String>[];
      DictionaryPopupGamepadRegistry.push(recordingHooks(calls));
      final SurfaceShortcutHit? hit = resolveSurfaceShortcut(
        userRegistry(),
        ShortcutSurface.video,
        KeyboardShortcutInput.binding(ctrlEnter),
        isRepeat: true,
      );
      expect(hit?.ranOnPopup, isTrue);
      expect(calls, isEmpty);
    });

    test('视频页覆盖层排在页面层之前：与视频动作同键时弹窗可见归弹窗', () {
      final FushiShortcutRegistry registry = userRegistry();
      final InputBinding videoKey = registry
          .bindingsFor(ShortcutAction.videoPreviousSubtitle)
          .keyboardBindings
          .first;
      registry.updateBinding(
        ShortcutAction.popupNextEntry,
        ShortcutBindingSet(keyboardBindings: <InputBinding>[videoKey]),
      );
      final List<String> calls = <String>[];
      DictionaryPopupGamepadRegistry.push(recordingHooks(calls));
      final SurfaceShortcutHit? onVideo = resolveSurfaceShortcut(
        registry,
        ShortcutSurface.video,
        KeyboardShortcutInput.binding(videoKey),
      );
      expect(onVideo?.action, ShortcutAction.popupNextEntry);
      expect(calls, <String>['entry:next']);
    });
  });

  group('视频页 press-time 判决', () {
    VideoKeyboardResolution resolve(
      FushiShortcutRegistry registry,
      KeyEvent event,
      Set<ModifierKey> modifiers,
    ) => resolveVideoKeyboardShortcut(
      registry,
      event,
      modifiers: modifiers,
      hasEditableFocus: false,
      hasVisiblePopup: true,
      videoSurfaceHoldsFocus: true,
      videoNavigablePanelOpen: false,
    );

    KeyDownEvent down(LogicalKeyboardKey key) => KeyDownEvent(
      physicalKey: const PhysicalKeyboardKey(0x00070011),
      logicalKey: key,
      timeStamp: Duration.zero,
    );

    test('四个弹窗动作都判成 popup（不是「先关浮层」）', () {
      final FushiShortcutRegistry registry = userRegistry();
      DictionaryPopupGamepadRegistry.push(recordingHooks(<String>[]));
      for (final ({InputBinding binding, ShortcutAction action}) c
          in <({InputBinding binding, ShortcutAction action})>[
            (binding: keyN, action: ShortcutAction.popupNextEntry),
            (binding: keyP, action: ShortcutAction.popupPrevEntry),
            (binding: keyR, action: ShortcutAction.popupPlayAudio),
            (binding: ctrlEnter, action: ShortcutAction.popupMineEntry),
          ]) {
        expect(
          resolve(registry, down(c.binding.key), c.binding.modifiers),
          VideoKeyboardResolution(VideoKeyboardDispatch.popup, c.action),
          reason: c.binding.serialize(),
        );
      }
    });

    test('重复沿吃掉不执行', () {
      DictionaryPopupGamepadRegistry.push(recordingHooks(<String>[]));
      expect(
        resolve(
          userRegistry(),
          KeyRepeatEvent(
            physicalKey: const PhysicalKeyboardKey(0x00070011),
            logicalKey: LogicalKeyboardKey.keyN,
            timeStamp: Duration.zero,
          ),
          const <ModifierKey>{ModifierKey.alt},
        ),
        VideoKeyboardResolution.swallowedRepeat,
      );
    });
  });

  group('弹窗持焦：回传 token', () {
    test('任何宿主的输入表都带上弹窗自己的键（含没声明宿主动作的宿主）', () {
      final DictionaryPopupInputSpec spec = dictionaryPopupInputSpecFor(
        registry: userRegistry(),
        actions: const <ShortcutAction>{},
      );
      expect(
        spec.keyTokens,
        containsAll(<String>[
          keyN.serialize(),
          keyP.serialize(),
          keyR.serialize(),
          ctrlEnter.serialize(),
        ]),
      );
    });

    test('有宿主界面：token 按界面计划解析，弹窗动作在弹窗上执行', () {
      final List<String> calls = <String>[];
      DictionaryPopupGamepadRegistry.push(recordingHooks(calls));
      final SurfaceShortcutHit? hit = resolveDictionaryPopupInputToken(
        registry: userRegistry(),
        token: keyN.serialize(),
        surface: ShortcutSurface.video,
      );
      expect(hit?.ranOnPopup, isTrue);
      expect(calls, <String>['entry:next']);
    });

    test('没声明宿主界面：只问弹窗覆盖层，宿主回调不被调用', () {
      final List<String> calls = <String>[];
      DictionaryPopupGamepadRegistry.push(recordingHooks(calls));
      bool hostCalled = false;
      final bool handled = routeDictionaryPopupInputToken(
        registry: userRegistry(),
        token: keyR.serialize(),
        hostSurface: null,
        onHostToken: (String _) => hostCalled = true,
      );
      expect(handled, isTrue);
      expect(hostCalled, isFalse);
      expect(calls, <String>['audio']);
    });
  });

  group('正文 / 卡面键桥把弹窗的键交回 Dart（只在弹窗可见时截获）', () {
    // 弹窗动作的键走各键桥的 `popupKeys`（只在有可见弹窗时截获），恒截获表里不许有：
    // 平时截走就是从文档手里抢键。逐桥的拆分与开关推送在 popup_web_key_bridge_test。
    final List<String> popupTokens = <String>[
      keyN.serialize(),
      keyP.serialize(),
      keyR.serialize(),
      ctrlEnter.serialize(),
    ];

    test('阅读器正文、歌词文档、漫画命令键的恒截获动作表不含弹窗动作', () {
      final Set<ShortcutAction> popupActions = ShortcutAction.actionsForScope(
        ShortcutScope.dictionaryPopup,
      ).toSet();
      expect(kSpreadBridgedActions.toSet().intersection(popupActions), isEmpty);
      expect(kLyricsBridgedActions.toSet().intersection(popupActions), isEmpty);
      expect(
        kMangaCommandKeyActions.toSet().intersection(popupActions),
        isEmpty,
      );
    });

    test('漫画：弹窗动作与输入动作一一对应', () {
      final Set<ShortcutAction> popupActions = ShortcutAction.actionsForScope(
        ShortcutScope.dictionaryPopup,
      ).toSet();
      expect(kMangaPopupInputActions.keys.toSet(), popupActions);
      expect(
        kMangaPopupInputActions.values.toSet().length,
        popupActions.length,
      );
    });

    test('网页视频页面键桥：弹窗动作的键只在 popupKeys 里', () {
      final ({List<String> keys, List<String> popupKeys}) t =
          webVideoKeyBridgeTokens(userRegistry());
      expect(t.popupKeys, containsAll(popupTokens));
      expect(t.keys.toSet().intersection(popupTokens.toSet()), isEmpty);
      final String script = webVideoKeyBridgeScript(userRegistry());
      expect(script, contains(keyN.serialize()));
      expect(script, contains('__fushiKeyBridgePopupKeys_'));
    });

    test('复习页卡面键桥：弹窗动作的键只在 popupKeys 里', () {
      final FushiShortcutRegistry registry = userRegistry();
      expect(
        srsReviewPopupBridgeTokens(registry),
        containsAll(<String>[keyN.bridgeToken, ctrlEnter.bridgeToken]),
      );
      expect(
        srsReviewBridgeTokens(registry).toSet().intersection(<String>{
          keyN.bridgeToken,
          ctrlEnter.bridgeToken,
        }),
        isEmpty,
      );
    });
  });

  group('app 根兜底', () {
    testWidgets('没有页面处理器的界面上，弹窗动作的键盘绑定落在弹窗上', (WidgetTester tester) async {
      final List<String> calls = <String>[];
      DictionaryPopupGamepadRegistry.push(recordingHooks(calls));
      final GlobalKey<NavigatorState> navKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navKey,
          home: const Scaffold(body: Focus(autofocus: true, child: Text('x'))),
          builder: (BuildContext context, Widget? child) =>
              wrapWithGlobalNavigation(
                navigatorKey: navKey,
                registry: userRegistry(),
                child: child!,
              ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      expect(calls, <String>['entry:next', 'mine']);
    });
  });

  group('源码守卫', () {
    // 守的是「页面键盘 / 手柄解析绕开查词弹窗覆盖层」这一类：注册表的 resolve /
    // resolveAll 只走界面自己的层，带覆盖层的界面上拿它解析非鼠标输入，弹窗动作就解析
    // 不到（BUG-5968 的结构根因）。只放行：鼠标输入（页面鼠标处理器只收得到弹窗不可见
    // 时的按下：弹窗可见时 barrier 盖住页面、弹窗矩形归弹窗表面，这两处经
    // routeDictionaryPopupInputToken 连同覆盖层解析，见 popup_mouse_binding_test）、
    // 没有覆盖层的界面、app 根（它的覆盖层由同文件里先调用的 tryDictionaryPopup* 派发）。
    const Set<String> coreFiles = <String>{
      'lib/src/shortcuts/shortcut_registry.dart',
      'lib/src/shortcuts/surface_shortcut_dispatch.dart',
    };

    Iterable<({String path, String src})> libSources() sync* {
      for (final SourceFile f in dartSourcesUnder(
        'lib',
        generated: GeneratedSources.include,
      )) {
        if (coreFiles.contains(f.path)) continue;
        yield (path: f.path, src: f.maskedCode);
      }
    }

    String callText(String src, int openParen) {
      int depth = 0;
      for (int i = openParen; i < src.length; i++) {
        final String c = src[i];
        if (c == '(') depth++;
        if (c == ')') {
          depth--;
          if (depth == 0) return src.substring(openParen, i + 1);
        }
      }
      return src.substring(openParen);
    }

    test('带覆盖层的界面上不拿 resolve / resolveAll 解析键盘或手柄输入', () {
      // 调用点按语法树取（注释 / 字符串里的同名文本不是 AST 节点），不用正则从原文
      // 捕获界面名（regex_declaration_body_guard_test）：带接收者的 resolve / resolveAll，
      // 第一个实参是 `ShortcutSurface.<界面>` 字面量或名为 `surface` 的变量，且后面还有实参。
      final List<String> offenders = <String>[];
      int checked = 0;
      for (final SourceFile f in dartSourcesUnder(
        'lib',
        generated: GeneratedSources.include,
      )) {
        if (coreFiles.contains(f.path)) continue;
        final String code = f.maskedCode;
        if (!code.contains('.resolve')) continue;
        for (final ast.MethodInvocation call in nodesOf<ast.MethodInvocation>(
          f.unit,
        )) {
          final String name = call.methodName.name;
          if (isBareCall(call) || (name != 'resolve' && name != 'resolveAll')) {
            continue;
          }
          final List<ast.Argument> args = call.argumentList.arguments;
          if (args.length < 2) continue;
          final ast.Argument first = args.first;
          final String? literal = switch (first) {
            ast.PrefixedIdentifier(
              :final ast.SimpleIdentifier prefix,
              :final ast.SimpleIdentifier identifier,
            )
                when prefix.name == 'ShortcutSurface' =>
              identifier.name,
            _ => null,
          };
          if (literal == null &&
              !(first is ast.SimpleIdentifier && first.name == 'surface')) {
            continue;
          }
          checked++;
          if (call.argumentList.arguments.any(
            (ast.Argument a) => a.toSource().contains('MouseShortcutInput('),
          )) {
            continue;
          }
          if (literal != null) {
            final ShortcutSurface surface = ShortcutSurface.values.byName(
              literal,
            );
            if (!hasOverlay(surface)) continue;
            if (surface == ShortcutSurface.appRoot &&
                (code.contains('tryDictionaryPopupShortcut(') ||
                    code.contains('tryDictionaryPopupGamepadButton('))) {
              continue;
            }
          }
          final int line = f.unit.lineInfo.getLocation(call.offset).lineNumber;
          offenders.add('${f.path}:$line');
        }
      }
      expect(checked, greaterThan(0), reason: '扫描没命中任何调用，守卫失效');
      expect(
        offenders,
        isEmpty,
        reason:
            '这些解析绕开了查词弹窗覆盖层，改走 surface_shortcut_dispatch.dart 的 '
            'resolveSurfaceShortcut / resolveSurfaceShortcutAction：\n'
            '${offenders.join('\n')}',
      );
    });

    test('resolveInLayers 在页面代码里只配显式的 resolutionLayers 层序', () {
      final List<String> offenders = <String>[];
      for (final ({String path, String src}) f in libSources()) {
        int at = f.src.indexOf('.resolveInLayers(');
        while (at >= 0) {
          final String text = callText(f.src, f.src.indexOf('(', at));
          if (!text.contains('resolutionLayers(')) {
            final int line = '\n'
                .allMatches(f.src)
                .takeWhile((Match m) => m.start < at)
                .length;
            offenders.add('${f.path}:${line + 1}');
          }
          at = f.src.indexOf('.resolveInLayers(', at + 1);
        }
      }
      expect(offenders, isEmpty, reason: offenders.join('\n'));
    });

    test('用纯解析入口的库，执行体里一定接了弹窗执行体', () {
      // resolveSurfaceShortcutAction 只解析、可能返回弹窗动作；同一个库（含 part）的
      // 执行体必须调 runDictionaryPopupShortcut，否则解析到了也是死键。视频页的判决
      // 函数在独立库里，它用专门的 VideoKeyboardDispatch.popup 判决交给页面，消费方
      // 的 switch 由编译器强制处理，不按库配对。
      const Set<String> typedVerdict = <String>{
        'lib/src/media/video/video_player_shortcuts.dart',
      };
      final Map<String, String> sources = <String, String>{
        for (final ({String path, String src}) f in libSources()) f.path: f.src,
      };
      final Map<String, StringBuffer> libraries = <String, StringBuffer>{};
      for (final MapEntry<String, String> e in sources.entries) {
        final String library = libraryOf(e.key, File(e.key).readAsStringSync());
        (libraries[library] ??= StringBuffer()).write(e.value);
      }
      final List<String> offenders = <String>[];
      for (final MapEntry<String, StringBuffer> e in libraries.entries) {
        final String src = e.value.toString();
        if (!src.contains('resolveSurfaceShortcutAction(')) continue;
        if (typedVerdict.contains(e.key)) continue;
        if (!src.contains('runDictionaryPopupShortcut(')) offenders.add(e.key);
      }
      expect(offenders, isEmpty, reason: offenders.join('\n'));
    });
  });
}
