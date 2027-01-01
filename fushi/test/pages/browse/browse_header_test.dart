import 'dart:io';
import 'dart:ui' as ui;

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
import 'package:fushi/src/utils/components/glass/fushi_glass_bars.dart'
    show FushiShellActionsSlot, FushiShellTitleScope;
import 'package:fushi/src/utils/components/library_section_tab.dart';

import 'browse_shell_harness.dart';

/// 预览图输出目录；不设就不出图。
final String? _shots = Platform.environment['FUSHI_PREVIEW_DIR'];

/// 浏览页页头（2027-01-01，与视频库同一套）：大标题 = 三个页签（下载带角标），下面
/// 一行 = 内容域；宽窄两档 × Fushi / 墨水屏。Apple 的一级在标题菜单 / 侧栏里，只验
/// 独立 push 时用到的分段。
void main() {
  setUp(() => LocaleSettings.setLocale(AppLocale.zhCn));

  const List<String> domains = <String>['视频', '漫画', '书', '游戏'];
  final Finder tier = find.byKey(const ValueKey<String>('tier'));

  Widget tierTabs(
    String selected, {
    int badge = 0,
    ValueChanged<String>? onChanged,
  }) => LibrarySectionTabs<String>(
    key: const ValueKey<String>('tier'),
    tabs: <LibrarySectionTab<String>>[
      const LibrarySectionTab<String>(value: 'discover', label: '发现'),
      const LibrarySectionTab<String>(value: 'sources', label: '在线源'),
      LibrarySectionTab<String>(
        value: 'downloads',
        label: '下载',
        badge: badge,
        badgeLabel: '$badge 个未完成任务',
      ),
    ],
    selected: selected,
    onChanged: onChanged ?? (_) {},
    focusIdPrefix: 'browse-tab',
    floating: true,
  );

  Widget page({
    required FushiFloatingChromeController chrome,
    required FushiShellActionsSlot slot,
    required ValueChanged<String> onTab,
    required ValueChanged<String> onDomain,
    required int badge,
  }) {
    final Widget sections = LibrarySectionTabs<Object>(
      key: const ValueKey<String>('domains'),
      tabs: <LibrarySectionTab<Object>>[
        for (final String d in domains)
          LibrarySectionTab<Object>(value: d, label: d),
      ],
      selected: domains.first,
      onChanged: (Object v) => onDomain(v as String),
      focusIdPrefix: 'browse-discover-domain',
      secondary: true,
    );
    return FushiShellTitleScope(
      title: '浏览',
      actionsSlot: slot,
      child: FushiFloatingChromeScope(
        controller: chrome,
        child: FushiFloatingChromeOverlay(
          masthead: true,
          chrome: FushiFloatingChromeBar(
            slot: slot,
            tabs: tierTabs('discover', badge: badge, onChanged: onTab),
            secondary: sections,
          ),
          child: FushiFloatingChromeOverlay(
            nestedGap: 0,
            opaqueChrome: true,
            masthead: true,
            chrome: Align(
              alignment: AlignmentDirectional.centerStart,
              child: sections,
            ),
            child: Builder(
              builder: (BuildContext context) => ListView(
                padding: EdgeInsets.only(
                  top: FushiFloatingChromeInset.of(context),
                ),
                children: const <Widget>[
                  SizedBox(height: 40, child: Text('正文')),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> loadFonts() async {
    for (final (String family, String file) in <(String, String)>[
      ('Roboto', r'C:\Windows\Fonts\msyhbd.ttc'),
      ('Segoe UI', r'C:\Windows\Fonts\msyhbd.ttc'),
    ]) {
      final Uint8List bytes = await File(file).readAsBytes();
      await (FontLoader(
        family,
      )..addFont(Future<ByteData>.value(ByteData.sublistView(bytes)))).load();
    }
  }

  Future<void> pumpPage(
    WidgetTester tester, {
    required BrowseSkin skin,
    required Size size,
    ValueChanged<String>? onTab,
    ValueChanged<String>? onDomain,
    int badge = 0,
  }) async {
    if (_shots != null) await tester.runAsync(loadFonts);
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
      RepaintBoundary(
        key: const ValueKey<String>('shot'),
        child: page(
          chrome: chrome,
          slot: slot,
          onTab: onTab ?? (_) {},
          onDomain: onDomain ?? (_) {},
          badge: badge,
        ),
      ),
      skin: skin,
      size: size,
    );
    expect(tester.takeException(), isNull);
    if (_shots != null) {
      await tester.runAsync(() async {
        final ui.Image image = await tester
            .renderObject<RenderRepaintBoundary>(
              find.byKey(const ValueKey<String>('shot')),
            )
            .toImage(pixelRatio: 2);
        final ByteData? png = await image.toByteData(
          format: ui.ImageByteFormat.png,
        );
        File(
          '$_shots/header-${skin.name}-${size.width.toInt()}-$badge.png',
        ).writeAsBytesSync(png!.buffer.asUint8List());
        image.dispose();
      });
    }
  }

  for (final BrowseSkin skin in <BrowseSkin>[
    BrowseSkin.fushi,
    BrowseSkin.eink,
  ]) {
    for (final Size size in <Size>[kBrowseWide, kBrowseNarrow]) {
      testWidgets('$skin ${size.width.toInt()}：大标题是页签，内容域在它下面一行', (
        WidgetTester tester,
      ) async {
        await pumpPage(tester, skin: skin, size: size, badge: 4);
        final Rect title = tester.getRect(find.text('发现'));
        final Rect domain = tester.getRect(find.text('视频'));
        final Rect action = tester.getRect(
          find.byKey(const ValueKey<String>('action')),
        );
        expect(title.left, lessThan(60));
        expect(domain.top, greaterThanOrEqualTo(title.bottom - 1));
        expect(
          tester.getRect(find.text('游戏')).right,
          lessThanOrEqualTo(size.width),
        );
        expect(
          tester.getRect(find.textContaining('下载').first).right,
          lessThanOrEqualTo(action.left),
          reason: '页签不压到右侧动作',
        );
        expect(action.right, greaterThan(size.width - 80));
        expect(
          tester.getTopLeft(find.text('正文')).dy,
          greaterThanOrEqualTo(domain.bottom - 1),
          reason: '正文按两行页头让位',
        );
        expect(find.text('视频'), findsOneWidget, reason: '二级只画一份');
      });
    }

    testWidgets('$skin 点大标题切页签，点下面的按钮切内容域', (WidgetTester tester) async {
      String? tab;
      String? domain;
      await pumpPage(
        tester,
        skin: skin,
        size: kBrowseNarrow,
        onTab: (String v) => tab = v,
        onDomain: (String v) => domain = v,
      );
      await tester.tap(find.text('在线源'));
      await tester.tap(find.text('漫画'));
      await tester.pump(const Duration(seconds: 1));
      expect((tab, domain), ('sources', '漫画'));
    });
  }

  testWidgets('Fushi：当前页签字大、其余收小，同一条基线，角标跟在下载后面', (WidgetTester tester) async {
    await pumpPage(
      tester,
      skin: BrowseSkin.fushi,
      size: kBrowseNarrow,
      badge: 120,
    );
    final Rect selected = tester.getRect(find.text('发现'));
    final Rect idle = tester.getRect(find.text('下载'));
    final Rect badge = tester.getRect(find.text('99+'));
    expect(selected.height, greaterThan(idle.height));
    expect(badge.left, greaterThan(idle.right));
    expect(find.text('/'), findsNWidgets(2));
    expect(
      find.bySemanticsLabel(RegExp('下载, 120 个未完成任务')),
      findsOneWidget,
      reason: '读屏念完整数量',
    );
  });

  testWidgets('窄屏大字号 + 角标：不溢出', (WidgetTester tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await pumpPage(
      tester,
      skin: BrowseSkin.fushi,
      size: const Size(320, 700),
      badge: 120,
    );
    expect(tester.getRect(tier).right, lessThanOrEqualTo(320));
    expect(tester.getRect(find.text('99+')).right, lessThanOrEqualTo(320));
  });

  for (final BrowseSkin skin in BrowseSkin.values) {
    testWidgets('$skin 页签：角标、点按切页签、方向键切页签', (WidgetTester tester) async {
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
        reason: '整排是一个焦点停靠点',
      );
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pumpAndSettle();
      expect(selected, 'sources');
      expect(tester.takeException(), isNull);
    });
  }
}
