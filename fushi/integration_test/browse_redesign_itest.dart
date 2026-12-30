// 浏览页（发现 / 在线源 / 下载）在真 app 里的版式验收：三种外观 × 宽窄两档，焦点驱动
// 走遍每个页签的每个内容域，逐屏抓 Flutter 图层，并断言途中没有布局溢出等框架错误。

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/browse_navigation.dart';
import 'package:fushi/src/pages/implementations/home_page.dart'
    show HomePage, HomeTab;
import 'package:fushi/src/utils/components/settings_shared.dart'
    show FushiAdjustableSegmented;
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers/focus_driver.dart';
import 'helpers/library_fixture.dart' show readyAppModel;
import 'helpers/observe_capture.dart';
import 'support/test_app_launcher.dart';
import 'test_helpers.dart';

typedef _Look = ({String name, String design, bool eink});

const List<_Look> _looks = <_Look>[
  (name: 'fushi', design: 'material', eink: false),
  (name: 'apple', design: 'glass', eink: false),
  (name: 'eink', design: 'material', eink: true),
];

const Map<String, Size> _sizes = <String, Size>{
  '1440': Size(1440, 900),
  '390': Size(390, 844),
};

const Map<BrowseTab, String> _pickers = <BrowseTab, String>{
  BrowseTab.discover: 'downloads-resource-type-picker',
  BrowseTab.sources: 'browse-sources-domain-picker',
  BrowseTab.downloads: 'browse-downloads-section-picker',
};

Future<void> _settle(WidgetTester tester, [int frames = 8]) async {
  for (int i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 150));
  }
}

Finder _segmentIn(String key) => find.descendant(
  of: find.byKey(ValueKey<String>(key)),
  matching: find.byWidgetPredicate((Widget w) => w is FushiAdjustableSegmented),
  matchRoot: true,
);

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('浏览页各页签各内容域在真 app 里排得下', (WidgetTester tester) async {
    final List<FlutterErrorDetails> errors = <FlutterErrorDetails>[];
    final FlutterExceptionHandler? oldHandler = FlutterError.onError;
    FlutterError.onError = (FlutterErrorDetails details) {
      errors.add(details);
      debugPrint('[browse-itest] ${details.exceptionAsString()}');
    };
    AppModel? model;
    String? design;
    bool? eink;
    try {
      await launchFushiTestApp();
      expect(await waitForHome(tester), isTrue);
      model = await readyAppModel(tester);
      design = model.themeNotifier.designSystemPreference.designSystem;
      eink = model.themeNotifier.einkMode;
      await enableFocusNavigation(tester);
      final FocusDriver focus = FocusDriver(tester);
      int shots = 0;

      for (final MapEntry<String, Size> size in _sizes.entries) {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = size.value;
        for (final _Look look in _looks) {
          await model.themeNotifier.designSystemPreference.setDesignSystem(
            look.design,
          );
          await model.themeNotifier.setEinkMode(look.eink);
          HomePage.debugSelectTab!(HomeTab.browse);
          await _settle(tester, 12);
          for (final MapEntry<BrowseTab, String> tab in _pickers.entries) {
            final Finder tiers = _segmentIn('browse-tier-tabs');
            if (look.design == 'glass') {
              // Apple 外观的一级在侧栏子项 / 大标题菜单里，走跨页跳转的同一个入口。
              expect(tiers, findsNothing);
              externalBrowseRequest.value = BrowseNavigationRequest(tab.key);
            } else {
              expect(
                await focus.selectSegment(tiers, tab.key),
                isTrue,
                reason: '${look.name} ${size.key} 切到 ${tab.key.name}',
              );
            }
            await _settle(tester);
            final Finder domains = _segmentIn(tab.value);
            expect(domains, findsOneWidget);
            final List<Object> values = tester
                .widget<FushiAdjustableSegmented<Object>>(domains)
                .values;
            for (final Object value in values) {
              expect(
                await focus.selectSegment(
                  find.byKey(ValueKey<String>(tab.value)),
                  value,
                ),
                isTrue,
              );
              await _settle(tester, 12);
              final String name =
                  '${tab.key.name}-${(value as Enum).name}-'
                  '${look.name}-${size.key}';
              final ObserveShot shot = await captureFlutterFrame(tester, name);
              expect(shot.saved && shot.nonBlank, isTrue, reason: name);
              shots++;
            }
          }
        }
      }
      debugPrint('[browse-itest] shots=$shots errors=${errors.length}');
      assertStrictErrors(errors);
    } finally {
      tester.view.reset();
      if (model != null && design != null && eink != null) {
        await model.themeNotifier.designSystemPreference.setDesignSystem(
          design,
        );
        await model.themeNotifier.setEinkMode(eink);
      }
      FlutterError.onError = oldHandler;
    }
  });
}
