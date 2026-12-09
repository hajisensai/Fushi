import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart' hide ModifierKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/shortcuts/context_menu_trigger.dart'
    show ShortcutBindingScope;
import 'package:fushi/src/shortcuts/dictionary_popup_gamepad.dart';
import 'package:fushi/src/shortcuts/input_binding.dart';
import 'package:fushi/src/shortcuts/shortcut_action.dart';
import 'package:fushi/src/shortcuts/shortcut_registry.dart';
import 'package:fushi/src/shortcuts/shortcut_surface.dart';
import 'package:fushi/src/shortcuts/surface_shortcut_dispatch.dart';
import 'package:fushi/src/utils/misc/lookup_dismiss_barrier.dart';

import '../helpers/source_guard.dart';

/// 查词弹窗开着时，指针**在弹窗矩形之外**（视频字幕 / 阅读器正文上）的滚轮也能触发弹窗的
/// 滚轮绑定（默认 Alt+滚轮 = 上 / 下一个词条）。此前滚轮绑定只有 popup.js 自己判定，指针
/// 一离开弹窗就失效。弹窗开着时整个宿主页面被 [LookupDismissBarrier] 盖住，它是弹窗外滚轮
/// 的唯一落点，所以解析挂在 barrier 上，按宿主界面的分派计划（含查词弹窗覆盖层）解析。
void main() {
  tearDown(DictionaryPopupGamepadRegistry.debugClear);

  DictionaryPopupGamepadHooks recordingHooks(
    List<String> calls, {
    bool visible = true,
  }) => DictionaryPopupGamepadHooks(
    hasVisiblePopup: () => visible,
    entryMove: (bool forward) async =>
        calls.add(forward ? 'entry:next' : 'entry:prev'),
    mineFirstEntry: () async => calls.add('mine'),
    playFirstAudio: () async => calls.add('audio'),
    scrollBy: (double dy) async => calls.add('scroll'),
  );

  FushiShortcutRegistry defaults() =>
      FushiShortcutRegistry()..loadDefaults(TargetPlatform.windows);

  const WheelShortcutInput altDown = WheelShortcutInput(
    WheelDirection.down,
    modifiers: <ModifierKey>{ModifierKey.alt},
  );
  const WheelShortcutInput altUp = WheelShortcutInput(
    WheelDirection.up,
    modifiers: <ModifierKey>{ModifierKey.alt},
  );
  const WheelShortcutInput bareDown = WheelShortcutInput(
    WheelDirection.down,
    modifiers: <ModifierKey>{},
  );

  bool hasOverlay(ShortcutSurface s) =>
      s.resolutionLayers(dictionaryPopupVisible: true).length !=
      s.resolutionLayers(dictionaryPopupVisible: false).length;

  final List<ShortcutSurface> overlaySurfaces = ShortcutSurface.values
      .where(hasOverlay)
      .toList();

  group('WheelDirection.fromScrollDy（录制与运行时共用的折叠）', () {
    test('按 dy 符号取方向，纯横滚不算滚轮输入', () {
      expect(WheelDirection.fromScrollDy(120), WheelDirection.down);
      expect(WheelDirection.fromScrollDy(-3.5), WheelDirection.up);
      expect(WheelDirection.fromScrollDy(0), isNull);
    });
  });

  group('分派计划', () {
    test('每个带弹窗覆盖层的界面：覆盖层在滚轮上覆盖全部弹窗动作', () {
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
          expect(
            overlay.any(
              (ScopeLayer l) => l.covers(action, ShortcutChannel.wheel),
            ),
            isTrue,
            reason: '$surface 的弹窗覆盖层不覆盖 $action 的滚轮通道',
          );
        }
      }
    });
  });

  group('resolveDictionaryPopupWheelAction', () {
    test('每个界面：弹窗可见时默认 Alt+滚轮解析成上 / 下一个词条', () {
      DictionaryPopupGamepadRegistry.push(recordingHooks(<String>[]));
      final FushiShortcutRegistry registry = defaults();
      for (final ShortcutSurface? surface in <ShortcutSurface?>[
        null,
        ...overlaySurfaces,
      ]) {
        expect(
          resolveDictionaryPopupWheelAction(registry, surface, altDown),
          ShortcutAction.popupNextEntry,
          reason: '$surface',
        );
        expect(
          resolveDictionaryPopupWheelAction(registry, surface, altUp),
          ShortcutAction.popupPrevEntry,
          reason: '$surface',
        );
      }
    });

    test('没有可见弹窗时不解析', () {
      DictionaryPopupGamepadRegistry.push(
        recordingHooks(<String>[], visible: false),
      );
      expect(
        resolveDictionaryPopupWheelAction(
          defaults(),
          ShortcutSurface.video,
          altDown,
        ),
        isNull,
      );
    });

    test('裸滚轮默认不命中（宿主的滚轮语义照旧）；用户绑了才命中', () {
      DictionaryPopupGamepadRegistry.push(recordingHooks(<String>[]));
      final FushiShortcutRegistry registry = defaults();
      expect(
        resolveDictionaryPopupWheelAction(
          registry,
          ShortcutSurface.reader,
          bareDown,
        ),
        isNull,
      );
      registry.updateBinding(
        ShortcutAction.popupPlayAudio,
        const ShortcutBindingSet(
          wheelBindings: <WheelBinding>[WheelBinding(WheelDirection.down)],
        ),
      );
      expect(
        resolveDictionaryPopupWheelAction(
          registry,
          ShortcutSurface.reader,
          bareDown,
        ),
        ShortcutAction.popupPlayAudio,
      );
    });

    test('滚轮绑定的修饰键须全等（Ctrl+Alt+滚轮不误触 Alt+滚轮）', () {
      DictionaryPopupGamepadRegistry.push(recordingHooks(<String>[]));
      expect(
        resolveDictionaryPopupWheelAction(
          defaults(),
          ShortcutSurface.video,
          const WheelShortcutInput(
            WheelDirection.down,
            modifiers: <ModifierKey>{ModifierKey.alt, ModifierKey.ctrl},
          ),
        ),
        isNull,
      );
    });
  });

  group('LookupDismissBarrier（弹窗矩形之外的滚轮）', () {
    late List<String> calls;
    late int hostSignals;
    late int ancestorScrolls;

    Future<void> pumpBarrier(
      WidgetTester tester, {
      required ShortcutSurface? surface,
    }) async {
      calls = <String>[];
      hostSignals = 0;
      ancestorScrolls = 0;
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: ShortcutBindingScope(
            registry: defaults(),
            // 祖先里登记 resolver 的滚动容器（ListView 之类）：barrier 认领了的滚动
            // 不该再让它滚。
            child: Listener(
              onPointerSignal: (PointerSignalEvent event) => GestureBinding
                  .instance
                  .pointerSignalResolver
                  .register(event, (PointerSignalEvent _) => ancestorScrolls++),
              child: LookupDismissBarrier(
                onTapDismiss: (Offset _) {},
                onSwipeDismiss: () {},
                swipeEnabled: false,
                sensitivity: 0.5,
                shortcutSurface: surface,
                onPointerSignal: (PointerSignalEvent _) => hostSignals++,
              ),
            ),
          ),
        ),
      );
    }

    Future<void> scroll(WidgetTester tester, double dy) async {
      await tester.sendEventToBinding(
        PointerScrollEvent(
          position: const Offset(400, 300),
          scrollDelta: Offset(0, dy),
        ),
      );
      await tester.pump();
    }

    for (final ShortcutSurface? surface in <ShortcutSurface?>[
      ShortcutSurface.video,
      ShortcutSurface.reader,
      null,
    ]) {
      testWidgets('$surface：Alt+滚轮在弹窗上执行，一格一次，不交给宿主也不滚祖先', (
        WidgetTester tester,
      ) async {
        await pumpBarrier(tester, surface: surface);
        DictionaryPopupGamepadRegistry.push(recordingHooks(calls));
        await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
        await scroll(tester, 120);
        await scroll(tester, -120);
        await scroll(tester, 120);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
        expect(calls, <String>['entry:next', 'entry:prev', 'entry:next']);
        expect(hostSignals, 0, reason: '命中弹窗动作的滚轮不关弹窗 / 不滚正文');
        expect(ancestorScrolls, 0, reason: '认领了的滚动不再让祖先滚动容器滚');
      });
    }

    testWidgets('裸滚轮照旧交给宿主', (WidgetTester tester) async {
      await pumpBarrier(tester, surface: ShortcutSurface.video);
      DictionaryPopupGamepadRegistry.push(recordingHooks(calls));
      await scroll(tester, 120);
      expect(calls, isEmpty);
      expect(hostSignals, 1);
      expect(ancestorScrolls, 1);
    });

    testWidgets('没有可见弹窗（搜索中）时 Alt+滚轮也照旧交给宿主', (WidgetTester tester) async {
      await pumpBarrier(tester, surface: ShortcutSurface.reader);
      DictionaryPopupGamepadRegistry.push(
        recordingHooks(calls, visible: false),
      );
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await scroll(tester, 120);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      expect(calls, isEmpty);
      expect(hostSignals, 1);
    });
  });

  group('源码守卫', () {
    test('每个 LookupDismissBarrier 构造点都传宿主自己的 dictionaryPopupInputSurface', () {
      // 弹窗外滚轮按哪张计划解析，唯一真相是宿主的 dictionaryPopupInputSurface（弹窗持焦
      // 回传 token 也按它解析）。构造点另写一个界面、或写死 null，这个宿主上弹窗外的
      // 滚轮就与弹窗持焦时的按键各按各的计划走。
      final RegExp construct = RegExp(r'(?<![A-Za-z_])LookupDismissBarrier\(');
      final List<String> offenders = <String>[];
      int sites = 0;
      for (final FileSystemEntity f in Directory(
        'lib',
      ).listSync(recursive: true)) {
        if (f is! File || !f.path.endsWith('.dart')) continue;
        final String path = f.path.replaceAll(r'\', '/');
        if (path == 'lib/src/utils/misc/lookup_dismiss_barrier.dart') continue;
        final String src = maskCommentsAndStrings(f.readAsStringSync());
        for (final RegExpMatch m in construct.allMatches(src)) {
          sites++;
          final int open = src.indexOf('(', m.start);
          int depth = 0;
          int end = open;
          for (; end < src.length; end++) {
            if (src[end] == '(') depth++;
            if (src[end] == ')' && --depth == 0) break;
          }
          final String call = src
              .substring(open, end + 1)
              .replaceAll(RegExp(r'\s+'), '');
          if (!call.contains('shortcutSurface:dictionaryPopupInputSurface,')) {
            final int line = '\n'.allMatches(src.substring(0, m.start)).length;
            offenders.add('$path:${line + 1}');
          }
        }
      }
      expect(sites, greaterThanOrEqualTo(7), reason: '扫描没命中构造点，守卫失效');
      expect(offenders, isEmpty, reason: offenders.join('\n'));
    });
  });
}
