import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/media/online/host/online_sources_section.dart';
import 'package:fushi/src/media/online/host/online_source_kind.dart';
import 'package:fushi/src/pages/implementations/browse/browse_online_rail.dart';
import 'package:fushi/src/pages/implementations/browse_online_sources_view.dart';
import 'package:fushi/src/utils/components/browse_rail.dart';
import 'package:fushi/src/utils/components/fushi_floating_chrome.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_popup_button.dart';
import 'package:fushi/src/utils/fushi_icons.dart';

import 'browse_shell_harness.dart';

/// 共用左栏（[BrowseRailScaffold]）：同一份条目，宽屏一栏 / 窄屏 chip / Apple 分段。
void main() {
  setUp(() => LocaleSettings.setLocale(AppLocale.zhCn));

  final Finder column = find.byKey(const ValueKey<String>('rail-column'));
  final Finder strip = find.byKey(const ValueKey<String>('rail-strip'));
  final Finder segments = find.byKey(const ValueKey<String>('rail-segments'));
  Finder item(String id) => find.byKey(ValueKey<String>('rail-$id'));

  final List<String> log = <String>[];
  setUp(log.clear);

  Widget host({
    BrowseRailCompactStyle style = BrowseRailCompactStyle.chip,
    bool empty = false,
    bool collapseRail = false,
    String initial = 'all',
  }) {
    String selected = initial;
    return FushiFocusRoot(
      child: StatefulBuilder(
        builder: (BuildContext context, StateSetter setState) {
          BrowseRailItem entry(
            String id,
            String title, {
            IconData? icon,
            String? glyph,
            String? subtitle,
            int? count,
            BrowseRailItemAction? action,
          }) => BrowseRailItem(
            id: id,
            title: title,
            icon: icon,
            glyph: glyph,
            subtitle: subtitle,
            count: count,
            action: action,
            selected: selected == id,
            onSelect: () {
              log.add(id);
              setState(() => selected = id);
            },
          );
          return BrowseRailScaffold(
            focusIdPrefix: 'rail',
            compactStyle: style,
            collapseRail: collapseRail,
            sections: empty
                ? const <BrowseRailSection>[]
                : <BrowseRailSection>[
                    BrowseRailSection(
                      id: 'status',
                      title: '状态',
                      items: <BrowseRailItem>[
                        entry(
                          'all',
                          '全部',
                          icon: FushiIcons.bulletList,
                          count: 9,
                        ),
                        entry(
                          'attention',
                          '需要处理',
                          icon: FushiIcons.warning,
                          subtitle: '连接超时',
                          count: 2,
                          action: BrowseRailItemAction.text(
                            label: '重试',
                            onTap: () => log.add('retry'),
                          ),
                        ),
                      ],
                    ),
                    BrowseRailSection(
                      id: 'kind',
                      title: '类型',
                      independent: true,
                      items: <BrowseRailItem>[
                        entry(
                          'video',
                          'Nyaa',
                          glyph: 'N',
                          count: 5,
                          action: BrowseRailItemAction.icon(
                            icon: FushiIcons.bookmark,
                            tooltip: '置顶',
                            onTap: () => log.add('pin'),
                          ),
                        ),
                      ],
                    ),
                  ],
            child: Builder(
              builder: (BuildContext context) => ListView(
                key: const ValueKey<String>('body'),
                padding: EdgeInsets.only(
                  left: 20,
                  right: 20,
                  top: FushiFloatingChromeInset.of(context),
                ),
                children: const <Widget>[Text('正文')],
              ),
            ),
          );
        },
      ),
    );
  }

  for (final BrowseSkin skin in <BrowseSkin>[
    BrowseSkin.fushi,
    BrowseSkin.eink,
  ]) {
    testWidgets('$skin 宽屏：左栏含分组标题 / 副标题 / 计数 / 动作，正文在右', (
      WidgetTester tester,
    ) async {
      await pumpBrowseShell(tester, host(), skin: skin, size: kBrowseWide);
      expect(column, findsOneWidget);
      expect(strip, findsNothing);
      expect(tester.getSize(column).width, kBrowseRailWidth);
      expect(tester.getSize(item('all')).height, greaterThanOrEqualTo(48));
      for (final String text in <String>['状态', '类型', '连接超时', '9', '重试', 'N']) {
        expect(find.text(text), findsOneWidget, reason: text);
      }
      expect(
        tester.getTopLeft(find.text('正文')).dx,
        20 + kBrowseRailWidth + kBrowseRailGap,
      );
      await tester.tap(find.text('重试'));
      await tester.pump(const Duration(seconds: 1));
      await tester.tap(find.byKey(const ValueKey<String>('rail-video-action')));
      await tester.pump(const Duration(seconds: 1));
      expect(log, <String>['retry', 'pin'], reason: '动作不触发条目选中');
      expect(tester.takeException(), isNull);
    });

    testWidgets('$skin 窄屏：同一份条目成横滑 chip，叠在正文上方', (WidgetTester tester) async {
      await pumpBrowseShell(tester, host(), skin: skin, size: kBrowseNarrow);
      expect(strip, findsOneWidget);
      expect(column, findsNothing);
      expect(find.text('状态'), findsNothing);
      expect(find.text('连接超时'), findsNothing);
      expect(find.text('重试'), findsNothing, reason: '只画选中项的动作');
      expect(tester.getSize(item('all')).height, greaterThanOrEqualTo(48));
      expect(
        tester.getTopLeft(find.text('正文')).dy,
        greaterThanOrEqualTo(tester.getBottomLeft(strip).dy),
      );
      await tester.tap(item('attention'));
      await tester.pumpAndSettle();
      expect(log, <String>['attention']);
      expect(find.text('重试'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('$skin 条目是焦点停靠点，Enter 选中', (WidgetTester tester) async {
      await pumpBrowseShell(tester, host(), skin: skin, size: kBrowseWide);
      final FushiFocusController focus = FushiFocusRoot.controllerOf(
        tester.element(column),
      );
      expect(focus.requestById(const FushiFocusId('rail-attention')), isTrue);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump(const Duration(milliseconds: 500));
      expect(log, <String>['attention']);
    });
  }

  testWidgets('Apple：非独立分组成一条分段，独立分组是 pull-down', (WidgetTester tester) async {
    for (final (Size size, TargetPlatform platform) in <(Size, TargetPlatform)>[
      (kBrowseWide, TargetPlatform.macOS),
      (kBrowseNarrow, TargetPlatform.iOS),
    ]) {
      log.clear();
      await pumpBrowseShell(
        tester,
        KeyedSubtree(key: ValueKey<TargetPlatform>(platform), child: host()),
        skin: BrowseSkin.apple,
        size: size,
        platform: platform,
      );
      expect(segments, findsOneWidget);
      expect(column, findsNothing);
      expect(strip, findsNothing);
      expect(find.byType(FushiApplePopUpButtonFace), findsOneWidget);
      await tester.tap(find.text('需要处理 2').first);
      await tester.pumpAndSettle();
      expect(log, <String>['attention']);
      await tester.tap(find.byType(FushiApplePopUpButtonFace));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Nyaa  5').last);
      await tester.pumpAndSettle();
      expect(log, <String>['attention', 'video']);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('发现来源的窄屏画法：标记在上、短名在下', (WidgetTester tester) async {
    await pumpBrowseShell(
      tester,
      host(style: BrowseRailCompactStyle.glyph),
      skin: BrowseSkin.fushi,
      size: kBrowseNarrow,
    );
    expect(
      tester.getCenter(find.text('N')).dy,
      lessThan(tester.getTopLeft(find.text('Nyaa')).dy),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('一个条目都没有：不画栏，正文占满', (WidgetTester tester) async {
    await pumpBrowseShell(
      tester,
      host(empty: true),
      skin: BrowseSkin.fushi,
      size: kBrowseWide,
    );
    expect(column, findsNothing);
    expect(tester.getTopLeft(find.text('正文')), const Offset(20, 0));
  });

  testWidgets('收起左栏：宽屏什么都不画；chip 与 Apple 分段不占宽，照常在', (
    WidgetTester tester,
  ) async {
    for (final (BrowseSkin skin, Size size, Finder? shown)
        in <(BrowseSkin, Size, Finder?)>[
          (BrowseSkin.fushi, kBrowseWide, null),
          (BrowseSkin.eink, kBrowseWide, null),
          (BrowseSkin.fushi, kBrowseNarrow, strip),
          (BrowseSkin.apple, kBrowseWide, segments),
        ]) {
      await pumpBrowseShell(
        tester,
        KeyedSubtree(
          key: ValueKey<(BrowseSkin, Size)>((skin, size)),
          child: host(collapseRail: true),
        ),
        skin: skin,
        size: size,
      );
      for (final Finder form in <Finder>[column, strip, segments]) {
        expect(
          form,
          identical(form, shown) ? findsOneWidget : findsNothing,
          reason: '$skin $size',
        );
      }
      expect(tester.getTopLeft(find.text('正文')).dx, 20);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('宽窄切换不重挂正文', (WidgetTester tester) async {
    await pumpBrowseShell(
      tester,
      host(),
      skin: BrowseSkin.fushi,
      size: kBrowseWide,
    );
    final State before = tester.state(
      find.descendant(
        of: find.byKey(const ValueKey<String>('body')),
        matching: find.byType(Scrollable),
      ),
    );
    tester.view.physicalSize = kBrowseNarrow;
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(strip, findsOneWidget);
    expect(
      tester.state(
        find.descendant(
          of: find.byKey(const ValueKey<String>('body')),
          matching: find.byType(Scrollable),
        ),
      ),
      same(before),
    );
  });

  testWidgets('左栏自己滚动不收起页头；正文滚动照常收起', (WidgetTester tester) async {
    final FushiFloatingChromeController chrome =
        FushiFloatingChromeController();
    addTearDown(chrome.dispose);
    await pumpBrowseShell(
      tester,
      FushiFloatingChromeScope(
        controller: chrome,
        child: FushiFloatingChromeOverlay(
          chrome: const SizedBox(height: 60),
          child: NotificationListener<ScrollNotification>(
            onNotification: chrome.handleScrollNotification,
            child: BrowseRailScaffold(
              focusIdPrefix: 'rail',
              sections: <BrowseRailSection>[
                BrowseRailSection(
                  id: 's',
                  items: <BrowseRailItem>[
                    for (int i = 0; i < 40; i++)
                      BrowseRailItem(id: '$i', title: '来源 $i', onSelect: () {}),
                  ],
                ),
              ],
              child: ListView(
                key: const ValueKey<String>('body'),
                children: <Widget>[
                  for (int i = 0; i < 40; i++)
                    SizedBox(height: 80, child: Text('行 $i')),
                ],
              ),
            ),
          ),
        ),
      ),
      skin: BrowseSkin.fushi,
      size: kBrowseWide,
    );
    await tester.drag(column, const Offset(0, -500));
    await tester.pumpAndSettle();
    expect(chrome.visible, isTrue);
    await tester.drag(
      find.byKey(const ValueKey<String>('body')),
      const Offset(0, -500),
    );
    await tester.pumpAndSettle();
    expect(chrome.visible, isFalse);
  });

  testWidgets('在线源左栏：三节切换；正文里的「去扩展 / 去仓库」就地切节', (WidgetTester tester) async {
    OnlineSourcesSection section = OnlineSourcesSection.sources;
    await pumpBrowseShell(
      tester,
      StatefulBuilder(
        builder: (BuildContext context, StateSetter setState) =>
            BrowseOnlineRail(
              host: null,
              focusIdPrefix: 'rail',
              selected: section,
              onSelect: (OnlineSourcesSection s) => setState(() => section = s),
              child: Builder(
                builder: (BuildContext context) => Column(
                  children: <Widget>[
                    TextButton(
                      onPressed: () => openOnlineSourceExtensions(
                        context,
                        OnlineSourceKind.manga,
                      ),
                      child: const Text('去扩展'),
                    ),
                    TextButton(
                      onPressed: () => openOnlineSourceStores(
                        context,
                        OnlineSourceKind.manga,
                      ),
                      child: const Text('去仓库'),
                    ),
                  ],
                ),
              ),
            ),
      ),
      skin: BrowseSkin.fushi,
      size: kBrowseWide,
    );
    for (final String title in <String>['已装来源', '扩展目录', '仓库']) {
      expect(find.text(title), findsOneWidget);
    }
    await tester.tap(find.text('去扩展'));
    await tester.pumpAndSettle();
    expect(section, OnlineSourcesSection.extensions);
    await tester.tap(find.text('去仓库'));
    await tester.pumpAndSettle();
    expect(section, OnlineSourcesSection.stores);
    expect(find.text('去仓库'), findsOneWidget, reason: '没有 push 新页面');
    await tester.tap(item('sources'));
    await tester.pumpAndSettle();
    expect(section, OnlineSourcesSection.sources);
  });
}
