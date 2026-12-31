import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/pages/shared/library_section_tabs.dart';
import 'package:fushi/src/utils/components/fushi_floating_chrome.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart'
    show FushiShellHeaderActions;
import 'package:fushi/src/utils/components/fushi_page_title_metrics.dart';
import 'package:fushi/src/utils/components/fushi_tier_tabs.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_bars.dart'
    show FushiShellActionsSlot, FushiShellTitleScope;
import 'package:fushi/src/utils/components/library_section_tab.dart';

import 'browse_shell_harness.dart';

/// 浏览页页头：内容域当大标题、三个页签收成右上分段（[FushiFloatingChromeBar.tier]），
/// 宽窄两档 × Fushi / 墨水屏；Apple 只用 [FushiTierTabs] 本体（独立 push 时）。
void main() {
  setUp(() => LocaleSettings.setLocale(AppLocale.zhCn));

  const List<String> domains = <String>['视频', '漫画', '书', '游戏'];
  final Finder tier = find.byKey(const ValueKey<String>('tier'));

  FushiTierTabs<String> tierTabs(
    String selected, {
    int badge = 0,
    ValueChanged<String>? onChanged,
  }) => FushiTierTabs<String>(
    key: const ValueKey<String>('tier'),
    tabs: <FushiTierTab<String>>[
      const FushiTierTab<String>(value: 'discover', label: '发现'),
      const FushiTierTab<String>(value: 'sources', label: '在线源'),
      FushiTierTab<String>(
        value: 'downloads',
        label: '下载',
        badge: badge,
        badgeLabel: '$badge 个未完成任务',
      ),
    ],
    selected: selected,
    onChanged: onChanged ?? (_) {},
    focusIdPrefix: 'browse-tab',
  );

  Widget page({
    required FushiFloatingChromeController chrome,
    required FushiShellActionsSlot slot,
    required String domain,
    required ValueChanged<String> onDomain,
    List<String> visible = domains,
    int badge = 0,
  }) => FushiShellTitleScope(
    title: '浏览',
    actionsSlot: slot,
    child: FushiFloatingChromeScope(
      controller: chrome,
      child: FushiFloatingChromeOverlay(
        masthead: true,
        chrome: FushiFloatingChromeBar(
          slot: slot,
          tier: tierTabs('discover', badge: badge),
          tabs: LibrarySectionTabs<Object>(
            key: const ValueKey<String>('domains'),
            tabs: <LibrarySectionTab<Object>>[
              for (final String d in visible)
                LibrarySectionTab<Object>(value: d, label: d),
            ],
            selected: domain,
            onChanged: (Object v) => onDomain(v as String),
            focusIdPrefix: 'browse-discover-domain',
            floating: true,
          ),
        ),
        child: Builder(
          builder: (BuildContext context) => ListView(
            padding: EdgeInsets.only(top: FushiFloatingChromeInset.of(context)),
            children: const <Widget>[SizedBox(height: 40, child: Text('正文'))],
          ),
        ),
      ),
    ),
  );

  Future<void> pumpPage(
    WidgetTester tester, {
    required BrowseSkin skin,
    required Size size,
    ValueChanged<String>? onDomain,
    List<String> visible = domains,
    int badge = 0,
  }) async {
    final FushiFloatingChromeController chrome =
        FushiFloatingChromeController();
    addTearDown(chrome.dispose);
    final FushiShellActionsSlot slot = FushiShellActionsSlot();
    addTearDown(slot.dispose);
    slot.claim(
      tester,
      visible: true,
      actions: FushiShellHeaderActions(
        actions: <Widget>[
          FushiIconButton(
            key: const ValueKey<String>('action'),
            icon: Icons.add,
            tooltip: '添加',
            onTap: () {},
          ),
        ],
      ),
    );
    await pumpBrowseShell(
      tester,
      page(
        chrome: chrome,
        slot: slot,
        domain: visible.first,
        onDomain: onDomain ?? (_) {},
        visible: visible,
        badge: badge,
      ),
      skin: skin,
      size: size,
    );
    expect(tester.takeException(), isNull);
  }

  for (final BrowseSkin skin in <BrowseSkin>[
    BrowseSkin.fushi,
    BrowseSkin.eink,
  ]) {
    testWidgets('$skin 宽屏：大标题在左、分段与动作在右同一行，外壳页名不画', (
      WidgetTester tester,
    ) async {
      await pumpPage(tester, skin: skin, size: kBrowseWide);
      expect(find.text('浏览'), findsNothing);
      expect(find.text('/'), findsNothing, reason: '并列标题没有斜线');
      final Rect first = tester.getRect(find.text('视频'));
      final Rect last = tester.getRect(find.text('游戏'));
      final Rect tierRect = tester.getRect(tier);
      final Rect action = tester.getRect(
        find.byKey(const ValueKey<String>('action')),
      );
      expect(first.left, lessThan(60));
      expect(first.height, last.height, reason: '各域同一字号');
      expect(last.right, lessThan(tierRect.left));
      expect(tierRect.right, lessThanOrEqualTo(action.left));
      expect(action.right, greaterThan(kBrowseWide.width - 80));
      expect(
        first.overlaps(Rect.fromLTRB(0, tierRect.top, 400, tierRect.bottom)),
        isTrue,
      );
    });

    testWidgets('$skin 宽屏变窄屏：标题字号当帧到位，补间途中不越出', (WidgetTester tester) async {
      // 窄屏字号恰好放得下、宽屏字号放不下的一组：字号若跟着颜色一起补间，头几帧会溢出。
      const List<String> long = <String>['视频片', '漫画书', '小说书', '游戏'];
      await pumpPage(tester, skin: skin, size: kBrowseWide, visible: long);
      tester.view.physicalSize = kBrowseNarrow * tester.view.devicePixelRatio;
      for (int i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(tester.takeException(), isNull, reason: '第 $i 帧');
        expect(
          tester.getRect(find.text(long.last)).right,
          lessThanOrEqualTo(kBrowseNarrow.width),
          reason: '第 $i 帧',
        );
      }
    });

    testWidgets('$skin 窄屏：第一行分段 + 动作，大标题换到第二行', (WidgetTester tester) async {
      await pumpPage(tester, skin: skin, size: kBrowseNarrow, badge: 4);
      final Rect tierRect = tester.getRect(tier);
      final Rect title = tester.getRect(find.text('视频'));
      final Rect action = tester.getRect(
        find.byKey(const ValueKey<String>('action')),
      );
      expect(tierRect.left, lessThan(40));
      expect(title.left, lessThan(40));
      expect(title.top, greaterThanOrEqualTo(tierRect.bottom - 8));
      expect(action.center.dy, closeTo(tierRect.center.dy, 12));
      expect(tester.getRect(find.text('游戏')).right, lessThan(390));
      expect(
        tester.getTopLeft(find.text('正文')).dy,
        greaterThanOrEqualTo(title.bottom - 1),
        reason: '正文按两行页头让位',
      );
    });

    testWidgets('$skin 窄屏长词：缩到 85% 仍放不下就折行，正文按折后高度让位', (
      WidgetTester tester,
    ) async {
      // 德语的内容域名（测试字体每字 1em 宽，一行放不下）。
      const List<String> long = <String>['Videos', 'Manga', 'Bücher', 'Spiele'];
      String? picked;
      await pumpPage(
        tester,
        skin: skin,
        size: kBrowseNarrow,
        visible: long,
        onDomain: (String d) => picked = d,
      );
      final double spec = FushiPageTitleMetrics.phone.peersFontSize;
      for (final String label in long) {
        final RenderParagraph text = tester.renderObject<RenderParagraph>(
          find.descendant(
            of: find.text(label),
            matching: find.byType(RichText),
          ),
        );
        final double scale =
            text.textScaler.scale(text.text.style!.fontSize!) / spec;
        expect(
          scale,
          moreOrLessEquals(FushiPageTitleMetrics.minTitleScale, epsilon: 0.001),
          reason: '$label：各项同字号，停在 85%',
        );
        final Rect box = tester.getRect(find.text(label));
        expect(box.left, greaterThanOrEqualTo(0));
        expect(box.right, lessThanOrEqualTo(kBrowseNarrow.width));
      }
      final Rect first = tester.getRect(find.text(long.first));
      final Rect last = tester.getRect(find.text(long.last));
      expect(last.top, greaterThanOrEqualTo(first.bottom - 1));
      expect(
        tester.getTopLeft(find.text('正文')).dy,
        greaterThanOrEqualTo(last.bottom - 1),
      );
      await tester.tap(find.text(long.last));
      await tester.pump(const Duration(seconds: 1));
      expect(picked, long.last, reason: '折到第二行的项照样能点');
    });

    testWidgets('$skin 点大标题里的另一项切内容域', (WidgetTester tester) async {
      String? picked;
      await pumpPage(
        tester,
        skin: skin,
        size: kBrowseWide,
        onDomain: (String d) => picked = d,
      );
      await tester.tap(find.text('漫画'));
      await tester.pump(const Duration(seconds: 1));
      expect(picked, '漫画');
    });

    testWidgets('$skin 只剩一个内容域：仍写成大标题', (WidgetTester tester) async {
      await pumpPage(
        tester,
        skin: skin,
        size: kBrowseWide,
        visible: <String>['视频'],
      );
      expect(find.text('视频'), findsOneWidget);
      expect(find.text('浏览'), findsNothing);
      expect(tier, findsOneWidget);
    });
  }

  testWidgets('窄屏大字号：分段与大标题都不溢出', (WidgetTester tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await pumpPage(
      tester,
      skin: BrowseSkin.fushi,
      size: const Size(320, 700),
      badge: 120,
    );
    expect(tester.getRect(tier).right, lessThanOrEqualTo(320));
    expect(find.text('99+'), findsOneWidget);
  });

  for (final BrowseSkin skin in BrowseSkin.values) {
    testWidgets('$skin 分段：角标、点按切页签、方向键切页签', (WidgetTester tester) async {
      String selected = 'discover';
      await pumpBrowseShell(
        tester,
        FushiFocusRoot(
          child: Center(
            child: StatefulBuilder(
              builder: (BuildContext context, StateSetter setState) => tierTabs(
                selected,
                badge: 4,
                onChanged: (String v) => setState(() => selected = v),
              ),
            ),
          ),
        ),
        skin: skin,
        size: kBrowseWide,
      );
      expect(find.textContaining('4'), findsWidgets);
      await tester.tap(find.textContaining('下载').first);
      await tester.pumpAndSettle();
      expect(selected, 'downloads');

      final FushiFocusController focus = FushiFocusRoot.controllerOf(
        tester.element(tier),
      );
      expect(
        focus.requestById(const FushiFocusId('browse-tab-sections')),
        isTrue,
        reason: '整枚分段是一个焦点停靠点',
      );
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pumpAndSettle();
      expect(selected, 'sources');
      expect(tester.takeException(), isNull);
    });
  }
}
