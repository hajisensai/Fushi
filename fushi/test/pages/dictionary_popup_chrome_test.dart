import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/popup_header_buttons.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_layer.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_controls.dart'
    show FushiDividerControl;
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi_engine/dictionary/effective_lookup_size.dart'
    show kLookupPopupMinWidth;
import 'package:material_ui/material_ui.dart';

import '../helpers/fake_inappwebview_platform.dart';
import '../helpers/memory_prefs.dart';
import '../helpers/popup_mining_target_overrides.dart';
import '../helpers/test_platform_services.dart';
import '../widgets/widget_test_helpers.dart';

/// 弹窗顶上那一行里归宿主的控件只有一份声明（[PopupChromeBridge]）：有网页词头时推给
/// popup.js 画（行为见 test/dictionary/popup_entry_head_test.dart），没有时由
/// [DictionaryPopupFallbackBar] 画。这里钉声明本身与兜底条。
class _PopupAppModel extends AppModel {
  _PopupAppModel() : super(testPlatformServices()) {
    wirePreferencesForTesting(fixedTestPrefs());
    themeNotifier = _PopupTheme();
  }
}

class _PopupTheme extends Fake implements ThemeNotifier {
  @override
  double get appUiScale => 1.0;
}

void main() {
  // 搜索中也挂着 WebView（占位内容），平台层用假的。
  setUpAll(installFakeInAppWebViewPlatform);
  // 弹窗读来源偏好：每条用例接一份内存库（生产由库会话接上）。
  declareMemoryMediaSourceDb();

  DictionaryPopupHostAction action(
    PopupHeaderButton slot, {
    bool enabled = true,
    bool active = false,
    VoidCallback? onTap,
  }) => DictionaryPopupHostAction(
    slot: slot,
    glyph: DictionaryPopupHostGlyph.replay,
    label: slot.wire,
    enabled: enabled,
    active: active,
    onTap: onTap ?? () {},
  );

  PopupChromeBridge bridge({
    VoidCallback? onClose,
    VoidCallback? onBack,
    DictionaryPopupHistoryNav? history,
    VoidCallback? onOpenSettings,
    List<DictionaryPopupHostAction>? actions,
    bool miningTargetSwitch = false,
  }) => PopupChromeBridge(
    onClose: onClose,
    onBack: onBack,
    history: history,
    onOpenSettings: onOpenSettings,
    actionsOf: actions == null ? null : () => actions,
    actionsListenable: null,
    miningTargetSwitch: miningTargetSwitch,
  );

  group('PopupChromeBridge', () {
    test('一样都没有时不接桥；给了什么推什么', () {
      expect(bridge().isEmpty, isTrue);
      expect(bridge(onClose: () {}).isEmpty, isFalse);
      expect(bridge(miningTargetSwitch: true).isEmpty, isFalse);
      expect(
        bridge(
          onClose: () {},
          actions: <DictionaryPopupHostAction>[
            action(PopupHeaderButton.favoriteSentence, active: true),
            action(PopupHeaderButton.replaySentence, enabled: false),
          ],
        ).toJson(),
        <String, Object?>{
          'close': true,
          'back': false,
          'forward': false,
          'settings': false,
          'actions': <Map<String, Object?>>[
            <String, Object?>{
              'slot': 'favoriteSentence',
              'icon': 'replay',
              'label': 'favoriteSentence',
              'active': true,
              'enabled': true,
            },
            <String, Object?>{
              'slot': 'replay',
              'icon': 'replay',
              'label': 'replay',
              'enabled': false,
            },
          ],
        },
      );
    });

    test('网页回传的动作名落到各自的回调；给不出 / 置灰 / 认不出的不执行', () {
      final List<String> ran = <String>[];
      final PopupChromeBridge chrome = bridge(
        onClose: () => ran.add('close'),
        onOpenSettings: () => ran.add('settings'),
        history: DictionaryPopupHistoryNav(
          canGoBack: true,
          canGoForward: false,
          onBack: () => ran.add('back'),
          onForward: () => ran.add('forward'),
        ),
        actions: <DictionaryPopupHostAction>[
          action(
            PopupHeaderButton.replaySentence,
            onTap: () => ran.add('replay'),
          ),
          action(
            PopupHeaderButton.playPause,
            enabled: false,
            onTap: () => ran.add('playPause'),
          ),
        ],
      );
      final List<DictionaryPopupHostAction> own = <DictionaryPopupHostAction>[
        action(PopupHeaderButton.miningTarget, onTap: () => ran.add('deck')),
      ];
      expect(chrome.run('close'), isTrue);
      expect(chrome.run('settings'), isTrue);
      expect(chrome.run('back'), isTrue);
      expect(chrome.run('forward'), isFalse, reason: '没有前进页');
      expect(chrome.run('replay'), isTrue);
      expect(chrome.run('playPause'), isFalse, reason: '此刻置灰');
      expect(chrome.run('miningTarget'), isFalse, reason: '本层没给');
      expect(chrome.run('miningTarget', extra: own), isTrue);
      expect(chrome.run('nonsense'), isFalse);
      expect(ran, <String>['close', 'settings', 'back', 'replay', 'deck']);
      expect(bridge().run('close'), isFalse);
    });

    test('返回先退本层的跳转历史，退完了才回父层', () {
      final List<String> ran = <String>[];
      DictionaryPopupHistoryNav nav({required bool canGoBack}) =>
          DictionaryPopupHistoryNav(
            canGoBack: canGoBack,
            canGoForward: true,
            onBack: () => ran.add('history'),
            onForward: () {},
          );
      bridge(
        onBack: () => ran.add('parent'),
        history: nav(canGoBack: true),
      ).goBack();
      bridge(
        onBack: () => ran.add('parent'),
        history: nav(canGoBack: false),
      ).goBack();
      expect(ran, <String>['history', 'parent']);
      expect(bridge(history: nav(canGoBack: false)).canGoBack, isFalse);
    });
  });

  test('兜底条的缩放跟随 界面大小 × 词典字号，夹在 0.8～1.5', () {
    double scale(double ui, double font) =>
        dictionaryPopupTopBarScale(appUiScale: ui, dictionaryFontSize: font);
    expect(scale(1, 16), 1.0);
    expect(scale(1, 20), 1.25);
    expect(scale(1, 8), 0.8);
    expect(scale(2, 40), 1.5);
    expect(scale(1, double.nan), 1.0);
  });

  group('没有网页词头时的兜底条', () {
    final Finder bar = find.byType(DictionaryPopupFallbackBar);
    Finder button(String name) =>
        find.byKey(ValueKey<String>('popup-fallback-$name'));

    Future<void> pumpLayer(
      WidgetTester tester, {
      double width = 360,
      bool isSearching = false,
      double topBarScale = 1,
      VoidCallback? onClose,
      DictionaryPopupHistoryNav? historyNav,
      List<DictionaryPopupHostAction> Function()? hostActions,
      Listenable? listenable,
      VoidCallback? onDismiss,
    }) async {
      final _PopupAppModel model = _PopupAppModel();
      await ensureMemoryPrefs(model, tester: tester);
      await tester.pumpWidget(
        ProviderScope(
          overrides: <Override>[
            appProvider.overrideWith((ref) => model),
            ...popupMiningTargetTestOverrides(),
          ],
          child: TranslationProvider(
            child: buildTestApp(
              Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: width,
                  height: 240,
                  child: DictionaryPopupLayer(
                    result: null,
                    isSearching: isSearching,
                    webViewKey: GlobalKey<DictionaryPopupWebViewState>(),
                    topBarScale: topBarScale,
                    onClose: onClose,
                    historyNav: historyNav,
                    hostActions: hostActions,
                    hostActionsListenable: listenable,
                    onDismiss: onDismiss ?? () {},
                    onTextSelected: (text, rect, _, _) {},
                    onLinkClick: (query, rect) {},
                    onMineEntry: (fields) async => const MinePopupResult.told(),
                    onDuplicateCheck: (expression, reading, _) async => false,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    for (final bool searching in <bool>[true, false]) {
      testWidgets('${searching ? '搜索中' : '查无结果'}：能关闭、能返回，不画分隔线', (
        WidgetTester tester,
      ) async {
        final List<String> ran = <String>[];
        await pumpLayer(
          tester,
          isSearching: searching,
          onClose: () => ran.add('close'),
          historyNav: DictionaryPopupHistoryNav(
            canGoBack: true,
            canGoForward: false,
            onBack: () => ran.add('back'),
            onForward: () => ran.add('forward'),
          ),
        );
        expect(tester.takeException(), isNull);
        expect(button('forward'), findsNothing, reason: '没有前进页就没有这颗');
        await tester.tap(button('back'));
        await tester.tap(button('close'));
        expect(ran, <String>['back', 'close']);
        expect(find.byType(Divider), findsNothing);
        expect(find.byType(FushiDividerControl), findsNothing);
        expect(
          tester.getRect(button('back')).left,
          lessThan(tester.getRect(button('close')).left),
        );
      });
    }

    testWidgets('不带控件的层（应用外查词窗的基础层）没有这一条', (WidgetTester tester) async {
      await pumpLayer(tester);
      expect(bar, findsNothing);
      expect(find.byIcon(FushiIcons.close), findsNothing);
    });

    testWidgets('宿主动作：通知一次重取一次，置灰的点了不执行', (WidgetTester tester) async {
      final ValueNotifier<bool> enabled = ValueNotifier<bool>(false);
      addTearDown(enabled.dispose);
      int replays = 0;
      await pumpLayer(
        tester,
        onClose: () {},
        listenable: enabled,
        hostActions: () => <DictionaryPopupHostAction>[
          action(
            PopupHeaderButton.replaySentence,
            enabled: enabled.value,
            onTap: () => replays++,
          ),
        ],
      );
      await tester.tap(button('replay'), warnIfMissed: false);
      expect(replays, 0);
      enabled.value = true;
      await tester.pump();
      await tester.tap(button('replay'));
      expect(replays, 1);
    });

    testWidgets('最窄弹窗塞满动作：不溢出，返回与关闭仍在两端可点（BUG-826）', (
      WidgetTester tester,
    ) async {
      int closed = 0;
      await pumpLayer(
        tester,
        width: kLookupPopupMinWidth,
        onClose: () => closed++,
        historyNav: DictionaryPopupHistoryNav(
          canGoBack: true,
          canGoForward: true,
          onBack: () {},
          onForward: () {},
        ),
        hostActions: () => <DictionaryPopupHostAction>[
          for (final PopupHeaderButton slot in PopupHeaderButton.values)
            if (slot.hostAction) action(slot),
        ],
      );
      expect(tester.takeException(), isNull);
      final Rect close = tester.getRect(button('close'));
      expect(close.right, lessThanOrEqualTo(kLookupPopupMinWidth + 0.5));
      expect(tester.getRect(button('back')).left, greaterThanOrEqualTo(-0.5));
      await tester.tap(button('close'));
      expect(closed, 1);
    });

    testWidgets('放不下的动作鼠标拖得动，这一划不当成滑动关闭', (WidgetTester tester) async {
      int dismissed = 0;
      await pumpLayer(
        tester,
        width: 160,
        onClose: () {},
        onDismiss: () => dismissed++,
        hostActions: () => <DictionaryPopupHostAction>[
          for (final PopupHeaderButton slot in PopupHeaderButton.values)
            if (slot.hostAction) action(slot),
        ],
      );
      final ScrollPosition position = tester
          .state<ScrollableState>(
            find.descendant(of: bar, matching: find.byType(Scrollable)),
          )
          .position;
      expect(position.maxScrollExtent, greaterThan(40), reason: '前置：放不下');
      expect(position.pixels, 0);
      final TestGesture drag = await tester.startGesture(
        tester.getCenter(
          find.descendant(of: bar, matching: find.byType(Scrollable)),
        ),
        kind: PointerDeviceKind.mouse,
      );
      for (int i = 0; i < 12; i++) {
        await drag.moveBy(const Offset(20, 0));
        await tester.pump();
      }
      await drag.up();
      await tester.pump();
      expect(position.pixels, position.maxScrollExtent, reason: '拖了 240px');
      expect(dismissed, 0);
    });

    testWidgets('随正文一起缩放，行高与网页词头一致', (WidgetTester tester) async {
      await pumpLayer(tester, onClose: () {});
      expect(tester.getSize(bar).height, kDictionaryPopupHeadHeight);
      final Size at1 = tester.getRect(find.byIcon(FushiIcons.close)).size;
      await pumpLayer(tester, onClose: () {}, topBarScale: 1.25);
      expect(tester.takeException(), isNull);
      expect(tester.getSize(bar).height, kDictionaryPopupHeadHeight * 1.25);
      expect(
        tester.getRect(find.byIcon(FushiIcons.close)).width,
        moreOrLessEquals(at1.width * 1.25, epsilon: 0.5),
      );
    });

    for (final bool mobile in <bool>[true, false]) {
      testWidgets('命中区：${mobile ? '触屏 ≥44' : '桌面 36'}；调字号只在给了 onZoom 时有', (
        WidgetTester tester,
      ) async {
        final List<bool> zooms = <bool>[];
        await tester.pumpWidget(
          buildTestApp(
            SizedBox(
              width: 360,
              child: DictionaryPopupFallbackBar(
                chrome: bridge(onClose: () {}),
                mobile: mobile,
                onZoom: ({required bool zoomIn}) => zooms.add(zoomIn),
              ),
            ),
          ),
        );
        for (final FushiIconButton b in tester.widgetList<FushiIconButton>(
          find.byType(FushiIconButton),
        )) {
          expect(b.constraints!.minWidth, mobile ? 44 : 36);
          expect(b.constraints!.minHeight, mobile ? 44 : 36);
        }
        await tester.tap(button('zoom-out'));
        await tester.tap(button('zoom-in'));
        expect(zooms, <bool>[false, true]);
      });
    }
  });
}
