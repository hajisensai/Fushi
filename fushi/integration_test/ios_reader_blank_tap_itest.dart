import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/reader_fushi_page.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi/src/reader/reader_view_mode.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/design_system_preference.dart';
import 'package:fushi/src/utils/components/fushi_floating_toolbar.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_menu.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers/library_fixture.dart';
import 'support/ios_real_touch.dart';
import 'support/test_app_launcher.dart';
import 'test_helpers.dart';

/// 视口里离中心最近、周围一圈也没有字的点；找不到返回 null。
const String _findBlank = r'''
(function(){
  var W = innerWidth, H = innerHeight, s = window.fushiSelection, best = null;
  function blank(x, y) { return !s.getCharacterAtPoint(x, y); }
  for (var y = 60; y < H - 60; y += 12) {
    for (var x = 24; x < W - 24; x += 12) {
      if (!blank(x, y) || !blank(x - 9, y) || !blank(x + 9, y) ||
          !blank(x, y - 9) || !blank(x, y + 9)) continue;
      var d = Math.abs(x - W / 2) + Math.abs(y - H / 2);
      if (!best || d < best.d) best = {x: x, y: y, d: d};
    }
  }
  return JSON.stringify(best);
})()
''';

/// BUG-6471：控制栏「占位」时点正文空白没有反应，只有屏底那条能收放。
///
/// 三种阅读模式 × 控制栏浮动 / 占位各验一遍：真触摸点正文空白，栏收起；再点一次，
/// 栏回来。另在正文（WKWebView）上点按、按住「⋯」各展开一次菜单（BUG-6469 的菜单也在
/// 这里留截图）。按住后不抬手滑选靠 `FushiHeldFingerBinding`，集成测试的绑定没有它，
/// 由 `test/widgets/glass/fushi_menu_press_hold_test.dart` 覆盖。
///
/// 真触摸由外部 XCUITest 投递，编排：
/// `TEST=integration_test/ios_reader_blank_tap_itest.dart bash integration_test/support/run_sim_touch_itest.sh <udid>`
/// （Mac 上，在 `fushi/` 下）。坐标触摸只用于「手指点空白能否收放栏」「按住能否展开」
/// 这两件被测事实本身。
void main() {
  final IntegrationTestWidgetsFlutterBinding binding =
      IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    '点正文空白收放控制栏；点按、按住「⋯」都展开菜单',
    timeout: const Timeout(Duration(minutes: 12)),
    (WidgetTester tester) async {
      await launchFushiTestApp();
      expect(await waitForHome(tester), isTrue);
      await _settle(tester, 2);
      final AppModel appModel = await readyAppModel(tester);
      // 阅读器读的是进程里那一份活设置。
      final ReaderSettings settings =
          ReaderFushiSource.resolveEffectiveReaderSettings(appModel);
      final DesignSystemPreference design =
          appModel.themeNotifier.designSystemPreference;
      final String designBefore = design.designSystem;
      final FushiGlassMaterial tierBefore = design.glassMaterialTier;
      final ReaderViewMode modeBefore = settings.viewMode;
      final bool floatingBefore = settings.tapEmptyToHideChrome;
      final IosRealTouchSession touch = IosRealTouchSession.start(binding);
      try {
        await design.setDesignSystem('glass');
        final String bookKey = await seedReaderBook(tester);
        for (final ReaderViewMode mode in ReaderViewMode.values) {
          for (final bool floating in <bool>[false, true]) {
            final String tag = '${mode.storedName}/${floating ? '浮动' : '占位'}';
            await settings.setViewMode(mode);
            if (settings.tapEmptyToHideChrome != floating) {
              await settings.toggleTapEmptyToHideChrome();
            }
            await openBookViaProductionPath(tester, bookKey);
            await _waitReady(tester);

            final bool start = _barShown();
            for (final bool want in <bool>[!start, start]) {
              final Offset at = await _blankPoint(tester, tag);
              expect(await touch.touch(tester, at), isTrue, reason: tag);
              await _settle(tester, 2);
              debugPrint('[blank-tap] $tag at=$at shown=${_barShown()}');
              expect(
                _barShown(),
                want,
                reason: '$tag：点空白后栏应${want ? '出现' : '收起'}',
              );
            }

            if (mode == ReaderViewMode.paginated && !floating) {
              await _openMenuOverBook(tester, touch, design);
            }
            await _leaveReader(tester);
          }
        }
      } finally {
        touch.dispose();
        await settings.setViewMode(modeBefore);
        if (settings.tapEmptyToHideChrome != floatingBefore) {
          await settings.toggleTapEmptyToHideChrome();
        }
        await design.setGlassMaterial(tierBefore);
        await design.setDesignSystem(designBefore);
      }
    },
  );
}

/// 三个玻璃画质档位各点按打开一次，最后按住打开一次。
Future<void> _openMenuOverBook(
  WidgetTester tester,
  IosRealTouchSession touch,
  DesignSystemPreference design,
) async {
  final Offset more = tester.getCenter(find.byKey(kFushiToolbarOverflowKey));
  final Size screen = tester.view.physicalSize / tester.view.devicePixelRatio;
  for (final (FushiGlassMaterial tier, double press)
      in const <(FushiGlassMaterial, double)>[
        (FushiGlassMaterial.minimal, 0),
        (FushiGlassMaterial.standard, 0),
        (FushiGlassMaterial.premium, 0),
        (FushiGlassMaterial.premium, 1),
      ]) {
    final String how = '${tier.name} ${press == 0 ? '点按' : '按住'}';
    await design.setGlassMaterial(tier);
    await _settle(tester, 2);
    // 按住时菜单在抬手前就打开，路由顺带取消这根手指，框架收不到抬起，不看返回值。
    await touch.touch(
      tester,
      more,
      pressSeconds: press,
      timeout: const Duration(seconds: 8),
    );
    await _settle(tester, 3);
    expect(find.byType(FushiGlassMenu), findsOneWidget, reason: '$how打开菜单');
    debugPrint('[blank-tap] menu open: $how');
    expect(
      await touch.touch(tester, Offset(screen.width / 2, screen.height * 0.7)),
      isTrue,
    );
    await _settle(tester, 2);
    expect(find.byType(FushiGlassMenu), findsNothing, reason: '点菜单外关闭');
  }
}

bool _barShown() =>
    find.byKey(kFushiToolbarOverflowKey).hitTestable().evaluate().isNotEmpty;

Future<Offset> _blankPoint(WidgetTester tester, String tag) async {
  final String raw = (await ReaderFushiPage.debugEvaluateJavascript!(
    _findBlank,
  )).toString();
  final Object? point = jsonDecode(raw);
  expect(point, isNotNull, reason: '$tag：视口里没有空白点');
  final Map<String, dynamic> p = point! as Map<String, dynamic>;
  final Rect web = tester.getRect(
    find.byKey(const ValueKey<String>('fushi_webview')),
  );
  return web.topLeft +
      Offset((p['x'] as num).toDouble(), (p['y'] as num).toDouble());
}

Future<void> _waitReady(WidgetTester tester) async {
  for (int i = 0; i < 160; i++) {
    await tester.pump(const Duration(milliseconds: 250));
    if (find
        .byKey(const ValueKey<String>('fushi_content_ready'))
        .evaluate()
        .isNotEmpty) {
      await _settle(tester, 2);
      return;
    }
  }
  fail('阅读器没有就绪');
}

Future<void> _leaveReader(WidgetTester tester) async {
  final NavigatorState nav = tester.state<NavigatorState>(
    find.byType(Navigator).first,
  );
  for (int i = 0; i < 6 && nav.canPop(); i++) {
    await nav.maybePop();
    await _settle(tester, 1);
  }
  expect(nav.canPop(), isFalse, reason: '应已回到主页');
}

Future<void> _settle(WidgetTester tester, int seconds) async {
  for (int i = 0; i < seconds * 5; i++) {
    await tester.pump(const Duration(milliseconds: 200));
  }
}
