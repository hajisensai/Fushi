import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_input_bridge.dart';
import 'package:fushi/src/pages/implementations/shortcut_settings_page.dart';
import 'package:fushi/src/shortcuts/dictionary_popup_gamepad.dart';
import 'package:fushi/src/shortcuts/global_navigation.dart';
import 'package:fushi/src/shortcuts/input_binding.dart';
import 'package:fushi/src/shortcuts/mouse_binding_dispatch.dart';
import 'package:fushi/src/shortcuts/shortcut_action.dart';
import 'package:fushi/src/shortcuts/shortcut_defaults.dart';
import 'package:fushi/src/shortcuts/shortcut_registry.dart';
import 'package:fushi/src/shortcuts/shortcut_surface.dart';
import 'package:fushi/src/utils/misc/lookup_dismiss_barrier.dart';

import '../helpers/source_guard.dart';

/// 查词弹窗的四个动作（上 / 下一个词条、制卡、发音）可以绑鼠标键（中键 / 右键 / 侧键）。
/// 此前弹窗 scope 不开鼠标通道，设置里连「添加鼠标按键」的入口都没有。社区诉求：指针停在
/// 视频字幕上，用侧键切词条 / 重放发音。
///
/// 弹窗可见时鼠标按下只有两个落点，两半都按宿主界面的分派计划（含弹窗覆盖层）解析：
///   * 弹窗矩形之外：`LookupDismissBarrier` 的非主键回调；
///   * 弹窗矩形之内：弹窗表面回传的 `Mouse<n>` token（Windows 宿主 Listener / 其余平台
///     JS 桥）。
/// 没被这两处认领的按下落到 app 根兜底，它的计划里覆盖层排在最前。
void main() {
  setUp(() {
    LocaleSettings.setLocale(AppLocale.en);
    MouseBindingDispatch.resetForTest();
  });
  tearDown(() {
    DictionaryPopupGamepadRegistry.debugClear();
    MouseBindingDispatch.resetForTest();
  });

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

  /// 出厂表 + 用户把前进侧键（4）绑给「发音」、后退侧键（3）绑给「下一个词条」。
  FushiShortcutRegistry userRegistry() => FushiShortcutRegistry()
    ..loadDefaults(TargetPlatform.windows)
    ..updateBinding(
      ShortcutAction.popupPlayAudio,
      const ShortcutBindingSet(mouseBindings: <MouseBinding>[MouseBinding(4)]),
    )
    ..updateBinding(
      ShortcutAction.popupNextEntry,
      const ShortcutBindingSet(mouseBindings: <MouseBinding>[MouseBinding(3)]),
    );

  bool hasOverlay(ShortcutSurface s) =>
      s.resolutionLayers(dictionaryPopupVisible: true).length !=
      s.resolutionLayers(dictionaryPopupVisible: false).length;

  final List<ShortcutSurface> overlaySurfaces = ShortcutSurface.values
      .where(hasOverlay)
      .toList();

  group('通道', () {
    test('弹窗 scope 开鼠标通道，四个动作都可绑、不限按钮号', () {
      expect(
        ShortcutScope.dictionaryPopup.channels,
        contains(ShortcutChannel.mouse),
      );
      for (final ShortcutAction action in ShortcutAction.actionsForScope(
        ShortcutScope.dictionaryPopup,
      )) {
        expect(action.channels, contains(ShortcutChannel.mouse));
        expect(action.allowedMouseButtons, isNull);
      }
    });

    test('出厂表不给弹窗动作配鼠标键（默认行为不变）', () {
      for (final TargetPlatform platform in TargetPlatform.values) {
        final Map<ShortcutAction, ShortcutBindingSet> table =
            ShortcutDefaults.forPlatform(platform);
        for (final ShortcutAction action in ShortcutAction.actionsForScope(
          ShortcutScope.dictionaryPopup,
        )) {
          expect(
            table[action]?.mouseBindings ?? const <MouseBinding>[],
            isEmpty,
            reason: '$platform $action',
          );
        }
      }
    });

    test('每个带弹窗覆盖层的界面：覆盖层在鼠标上覆盖全部弹窗动作', () {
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
              (ScopeLayer l) => l.covers(action, ShortcutChannel.mouse),
            ),
            isTrue,
            reason: '$surface 的弹窗覆盖层不覆盖 $action 的鼠标通道',
          );
        }
      }
    });

    test('弹窗输入表带上弹窗动作的鼠标键（弹窗表面那一半才回传得到）', () {
      final DictionaryPopupInputSpec spec = dictionaryPopupInputSpecFor(
        registry: userRegistry(),
        actions: const <ShortcutAction>{},
      );
      expect(spec.mouseButtons, containsAll(<int>[3, 4]));
    });
  });

  group('回传 token（弹窗表面 / barrier 两半同一个落地）', () {
    test('每个有覆盖层的界面：弹窗可见时 Mouse<n> 落在弹窗上执行', () {
      for (final ShortcutSurface surface in overlaySurfaces) {
        final List<String> calls = <String>[];
        DictionaryPopupGamepadRegistry.push(recordingHooks(calls));
        final SurfaceShortcutHit? hit = resolveDictionaryPopupInputToken(
          registry: userRegistry(),
          token: 'Mouse4',
          surface: surface,
        );
        expect(hit?.action, ShortcutAction.popupPlayAudio, reason: '$surface');
        expect(hit?.ranOnPopup, isTrue, reason: '$surface');
        expect(calls, <String>['audio'], reason: '$surface');
        DictionaryPopupGamepadRegistry.debugClear();
      }
    });

    test('没声明宿主界面：只问弹窗覆盖层，鼠标 token 同样落地', () {
      final List<String> calls = <String>[];
      DictionaryPopupGamepadRegistry.push(recordingHooks(calls));
      bool hostCalled = false;
      final bool handled = routeDictionaryPopupInputToken(
        registry: userRegistry(),
        token: 'Mouse3',
        hostSurface: null,
        onHostToken: (String _) => hostCalled = true,
      );
      expect(handled, isTrue);
      expect(hostCalled, isFalse);
      expect(calls, <String>['entry:next']);
    });

    test('没有可见弹窗时弹窗的鼠标键不参与解析', () {
      final List<String> calls = <String>[];
      DictionaryPopupGamepadRegistry.push(
        recordingHooks(calls, visible: false),
      );
      expect(
        resolveDictionaryPopupInputToken(
          registry: userRegistry(),
          token: 'Mouse4',
          surface: ShortcutSurface.video,
        ),
        isNull,
      );
      expect(
        routeDictionaryPopupInputToken(
          registry: userRegistry(),
          token: 'Mouse4',
          hostSurface: null,
          onHostToken: (String _) => false,
        ),
        isFalse,
      );
      expect(calls, isEmpty);
    });
  });

  group('与页面鼠标键撞键：覆盖层的位置决定谁赢，冲突检测看得见', () {
    FushiShortcutRegistry clash(ShortcutAction pageAction) =>
        FushiShortcutRegistry()
          ..loadDefaults(TargetPlatform.windows)
          ..updateBinding(
            pageAction,
            const ShortcutBindingSet(
              mouseBindings: <MouseBinding>[MouseBinding(4)],
            ),
          )
          ..updateBinding(
            ShortcutAction.popupPlayAudio,
            const ShortcutBindingSet(
              mouseBindings: <MouseBinding>[MouseBinding(4)],
            ),
          );

    test('阅读器 / 视频页：覆盖层在页面层之前，弹窗可见时归弹窗', () {
      for (final (ShortcutSurface surface, ShortcutAction page)
          in <(ShortcutSurface, ShortcutAction)>[
            (ShortcutSurface.reader, ShortcutAction.readerPageForward),
            (ShortcutSurface.video, ShortcutAction.videoNextSubtitle),
          ]) {
        final List<String> calls = <String>[];
        DictionaryPopupGamepadRegistry.push(recordingHooks(calls));
        final SurfaceShortcutHit? hit = resolveDictionaryPopupInputToken(
          registry: clash(page),
          token: 'Mouse4',
          surface: surface,
        );
        expect(hit?.ranOnPopup, isTrue, reason: '$surface');
        expect(calls, <String>['audio'], reason: '$surface');
        DictionaryPopupGamepadRegistry.debugClear();
      }
    });

    test('漫画页：覆盖层在页面层之后，页面键优先（宿主照旧执行页面动作）', () {
      final List<String> calls = <String>[];
      DictionaryPopupGamepadRegistry.push(recordingHooks(calls));
      final SurfaceShortcutHit? hit = resolveDictionaryPopupInputToken(
        registry: clash(ShortcutAction.mangaPageForward),
        token: 'Mouse4',
        surface: ShortcutSurface.manga,
      );
      expect(hit?.action, ShortcutAction.mangaPageForward);
      expect(hit?.ranOnPopup, isFalse);
      expect(calls, isEmpty);
    });

    test('设置页的冲突检测报出这些撞键（不是静默遮蔽）', () {
      for (final ShortcutAction page in <ShortcutAction>[
        ShortcutAction.readerPageForward,
        ShortcutAction.videoNextSubtitle,
        ShortcutAction.mangaPageForward,
      ]) {
        expect(
          shortcutBindingsConflict(
            ShortcutAction.popupPlayAudio,
            page,
            const MouseBinding(4),
          ),
          isTrue,
          reason: '$page',
        );
      }
    });
  });

  group('app 根兜底', () {
    Future<void> pumpRoot(
      WidgetTester tester, {
      required FushiShortcutRegistry registry,
      Widget? overlay,
    }) async {
      final GlobalKey<NavigatorState> navKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navKey,
          home: Scaffold(
            body: Stack(
              children: <Widget>[
                const SizedBox.expand(),
                if (overlay != null) Positioned.fill(child: overlay),
              ],
            ),
          ),
          builder: (BuildContext context, Widget? child) =>
              wrapWithGlobalNavigation(
                navigatorKey: navKey,
                registry: registry,
                child: child!,
              ),
        ),
      );
      await tester.pumpAndSettle();
    }

    Future<void> press(WidgetTester tester, int buttons) async {
      final TestGesture gesture = await tester.startGesture(
        const Offset(400, 300),
        kind: PointerDeviceKind.mouse,
        buttons: buttons,
      );
      await gesture.up();
      await tester.pump();
    }

    testWidgets('没有页面鼠标处理器的地方：弹窗动作的鼠标键落在弹窗上', (WidgetTester tester) async {
      final List<String> calls = <String>[];
      DictionaryPopupGamepadRegistry.push(recordingHooks(calls));
      await pumpRoot(tester, registry: userRegistry());
      await press(tester, kForwardMouseButton);
      await press(tester, kBackMouseButton);
      expect(calls, <String>['audio', 'entry:next']);
    });

    testWidgets('barrier 已认领的按下：app 根不再执行第二次', (WidgetTester tester) async {
      final List<String> calls = <String>[];
      DictionaryPopupGamepadRegistry.push(recordingHooks(calls));
      final FushiShortcutRegistry registry = userRegistry();
      await pumpRoot(
        tester,
        registry: registry,
        // 与宿主 `onDismissBarrierNonPrimaryButton` 同形：折 token → 统一落地 → 认领。
        overlay: LookupDismissBarrier(
          shortcutSurface: null,
          onTapDismiss: (Offset _) {},
          onSwipeDismiss: () {},
          swipeEnabled: false,
          sensitivity: 0.5,
          onNonPrimaryButtonDown: (PointerDownEvent event) =>
              dispatchClaimedMouseAction(event, () {
                final String? token = dictionaryPopupPointerToken(
                  buttons: event.buttons,
                  spec: dictionaryPopupInputSpecFor(
                    registry: registry,
                    actions: const <ShortcutAction>{},
                  ),
                );
                return token != null &&
                    routeDictionaryPopupInputToken(
                      registry: registry,
                      token: token,
                      hostSurface: null,
                      onHostToken: (String _) => false,
                    );
              }),
        ),
      );
      await press(tester, kForwardMouseButton);
      expect(calls, <String>['audio']);
    });

    testWidgets('没有可见弹窗：鼠标键照旧归 app 根自己的绑定', (WidgetTester tester) async {
      final List<String> calls = <String>[];
      DictionaryPopupGamepadRegistry.push(
        recordingHooks(calls, visible: false),
      );
      await pumpRoot(tester, registry: userRegistry());
      await press(tester, kForwardMouseButton);
      expect(calls, isEmpty);
    });
  });

  group('设置页可以给弹窗动作录鼠标键', () {
    for (final TargetPlatform platform in <TargetPlatform>[
      TargetPlatform.windows,
      TargetPlatform.macOS,
    ]) {
      testWidgets('$platform：录到前进侧键', (WidgetTester tester) async {
        debugDefaultTargetPlatformOverride = platform;
        tester.view.physicalSize = const Size(1200, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(
          TranslationProvider(
            child: MaterialApp(
              home: Scaffold(
                body: Center(
                  child: ShortcutBindingEditDialog(
                    action: ShortcutAction.popupPlayAudio,
                    registry: FushiShortcutRegistry()..loadDefaults(platform),
                    initial: const ShortcutBindingSet(),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shortcut_add_mouse')));
        await tester.pumpAndSettle();
        final TestGesture gesture = await tester.startGesture(
          tester.getCenter(
            find.byKey(const Key('shortcut_mouse_capture_region')),
          ),
          buttons: kForwardMouseButton,
          kind: PointerDeviceKind.mouse,
        );
        await tester.pumpAndSettle();
        await gesture.up();
        await tester.pumpAndSettle();
        expect(find.text(t.shortcut_mouse_forward), findsOneWidget);
        debugDefaultTargetPlatformOverride = null;
      });
    }
  });

  group('源码守卫', () {
    String body(String path, String signature) {
      final String src = maskCommentsAndStrings(File(path).readAsStringSync());
      final int at = src.indexOf(signature);
      expect(at, greaterThanOrEqualTo(0), reason: '$path 里找不到 $signature');
      final int open = src.indexOf('{', at);
      int depth = 0;
      for (int i = open; i < src.length; i++) {
        if (src[i] == '{') depth++;
        if (src[i] == '}' && --depth == 0) return src.substring(open, i + 1);
      }
      return src.substring(open);
    }

    test('barrier 的非主键入口与弹窗表面回传走同一个落地（含没声明界面的宿主）', () {
      // 弹窗矩形之外那一半此前直接调 onDictionaryPopupInputToken，没声明界面的宿主
      // （复习页、texthooker、远程视频……）默认实现恒 false：弹窗动作的鼠标键在弹窗上
      // 能按、移开一点就失效。两半都必须经 routeDictionaryPopupInputToken。
      for (final String path in <String>[
        'lib/src/pages/base_source_page.dart',
        'lib/src/pages/implementations/dictionary_page_mixin.dart',
      ]) {
        final String b = body(
          path,
          'void onDismissBarrierNonPrimaryButton(PointerDownEvent event)',
        );
        expect(
          b.contains('routeDictionaryPopupInputToken('),
          isTrue,
          reason: path,
        );
      }
    });

    test('app 根鼠标兜底先问弹窗覆盖层（app 根计划里它排在最前）', () {
      final String b = body(
        'lib/src/shortcuts/global_navigation.dart',
        'void _handleGlobalPointerDown(',
      );
      final int popup = b.indexOf('tryDictionaryPopupShortcut(');
      final int root = b.indexOf('resolveMouseBindingAction(');
      expect(popup, greaterThanOrEqualTo(0));
      expect(root, greaterThan(popup));
    });
  });
}
