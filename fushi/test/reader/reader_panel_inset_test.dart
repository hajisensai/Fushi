import 'dart:ui' show DisplayFeature, DisplayFeatureState, DisplayFeatureType;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/reader/reader_desktop_chrome.dart';
import 'package:fushi/src/reader/reader_panel_inset.dart';
import 'package:fushi/src/reader/reader_settings_side_dialog.dart';
import 'package:fushi/src/utils/app_ui_scale.dart';
import 'package:fushi_engine/foundation/pref_store.dart';
import 'package:material_ui/material_ui.dart';

class _MemoryPrefs implements PrefStore {
  final Map<String, dynamic> values = <String, dynamic>{};

  @override
  dynamic getPref(String key, {dynamic defaultValue}) =>
      values[key] ?? defaultValue;

  @override
  Future<void> setPref(String key, dynamic value) async => values[key] = value;
}

/// 侧板打开时正文让位的几何与上报（页面何时重排见 reader_panel_inset_page_test.dart，
/// 位置不漂移见 reader_viewport_inset_chrome_test.dart）。
void main() {
  group('让出多少', () {
    const ReaderPanelOccupancy right = ReaderPanelOccupancy(
      side: ReaderSideSheetSide.right,
      fraction: 0.4,
    );

    test('按占窗宽的比例算，停靠哪边让哪边', () {
      expect(right.insetsFor(1000), const EdgeInsets.only(right: 400));
      expect(
        const ReaderPanelOccupancy(
          side: ReaderSideSheetSide.left,
          fraction: 0.4,
        ).insetsFor(1000),
        const EdgeInsets.only(left: 400),
      );
    });

    test('剩不下最小正文宽就不让', () {
      const ReaderPanelOccupancy wide = ReaderPanelOccupancy(
        side: ReaderSideSheetSide.right,
        fraction: 0.6,
      );
      expect(
        wide.insetsFor(kReaderPanelMinContentWidth / 0.4 - 10),
        EdgeInsets.zero,
      );
      expect(
        wide.insetsFor(kReaderPanelMinContentWidth / 0.4 + 10).right,
        greaterThan(0),
      );
    });

    test('正文区的 MediaQuery：变窄、停靠侧不再贴屏幕边、只留横向折痕', () {
      const DisplayFeature spine = DisplayFeature(
        bounds: Rect.fromLTRB(600, 0, 600, 800),
        type: DisplayFeatureType.fold,
        state: DisplayFeatureState.postureFlat,
      );
      const DisplayFeature tabletop = DisplayFeature(
        bounds: Rect.fromLTRB(0, 400, 1200, 400),
        type: DisplayFeatureType.fold,
        state: DisplayFeatureState.postureHalfOpened,
      );
      const MediaQueryData window = MediaQueryData(
        size: Size(1200, 800),
        padding: EdgeInsets.fromLTRB(44, 20, 30, 10),
        viewPadding: EdgeInsets.fromLTRB(44, 20, 30, 10),
        displayFeatures: <DisplayFeature>[spine, tabletop],
      );
      final MediaQueryData content = readerContentMediaQuery(
        window,
        const EdgeInsets.only(right: 460),
      );
      expect(content.size, const Size(740, 800));
      expect(content.viewPadding, const EdgeInsets.fromLTRB(44, 20, 0, 10));
      expect(content.padding, const EdgeInsets.fromLTRB(44, 20, 0, 10));
      expect(content.displayFeatures, <DisplayFeature>[tabletop]);
      expect(
        readerContentMediaQuery(window, EdgeInsets.zero),
        same(window),
        reason: '不让位时原样透传',
      );
    });
  });

  testWidgets('宿主：换占位与拖窗口都只改正文区，页面 State 不重建', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      const MaterialApp(home: ReaderPanelInsetHost(child: _Page())),
    );
    final _PageState page = tester.state(find.byType(_Page));
    final ReaderPanelInsetHostState host = ReaderPanelInsetHost.maybeOf(
      page.context,
    )!;
    expect((page.seenWidth, page.seenInset), (1200, EdgeInsets.zero));

    const ReaderPanelOccupancy docked = ReaderPanelOccupancy(
      side: ReaderSideSheetSide.left,
      fraction: 0.35,
    );
    expect(host.wouldChange(docked), isTrue);
    host.adopt(docked);
    await tester.pump();
    expect(page.seenWidth, 780);
    expect(page.seenInset, const EdgeInsets.only(left: 420));
    expect(host.wouldChange(docked), isFalse);

    tester.view.physicalSize = const Size(1000, 800);
    await tester.pump();
    expect(page.seenWidth, 650);

    host.adopt(null);
    await tester.pump();
    expect((page.seenWidth, page.seenInset), (1000, EdgeInsets.zero));
    expect(tester.state(find.byType(_Page)), same(page));
  });

  group('侧板上报占位', () {
    Future<({List<ReaderPanelOccupancy?> reports, _MemoryPrefs prefs})> open(
      WidgetTester tester, {
      required Size window,
      double uiScale = 1,
      String? side,
      ValueNotifier<String>? kind,
    }) async {
      tester.view.physicalSize = window;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final _MemoryPrefs prefs = _MemoryPrefs();
      if (side != null) prefs.values[kReaderSettingsPanelSidePref] = side;
      final ValueNotifier<String> current =
          kind ?? ValueNotifier<String>('settings');
      final ValueNotifier<ReaderPanelOccupancy?> occupancy =
          ValueNotifier<ReaderPanelOccupancy?>(null);
      final List<ReaderPanelOccupancy?> reports = <ReaderPanelOccupancy?>[];
      occupancy.addListener(() => reports.add(occupancy.value));
      late BuildContext owner;
      await tester.pumpWidget(
        MaterialApp(
          builder: (BuildContext context, Widget? child) =>
              FushiAppUiScale(scale: uiScale, child: child!),
          home: Builder(
            builder: (BuildContext context) {
              owner = context;
              return const SizedBox.expand();
            },
          ),
        ),
      );
      showReaderSettingsSideDialog<void>(
        context: owner,
        preferences: prefs,
        bottomSheetWhenCompact: true,
        occupancy: occupancy,
        switcher: ReaderPanelSwitcher(
          current: current,
          onSelect: (String id) => current.value = id,
          items: const <({String id, IconData icon, String label})>[
            (id: 'settings', icon: Icons.settings, label: 'Settings'),
            (id: 'navigation', icon: Icons.list, label: 'Navigation'),
          ],
        ),
        builder: (BuildContext context) => ReaderSideSheet(
          title: 'Reading settings',
          headerActions: const <Widget>[ReaderSettingsSideButton()],
          onClose: () => Navigator.of(context).pop(),
          child: const SizedBox(height: 200),
        ),
      );
      await tester.pumpAndSettle();
      return (reports: reports, prefs: prefs);
    }

    final Finder panel = find.byKey(
      const ValueKey<String>('fushi_reader_side_sheet'),
    );
    final Finder rail = find.byKey(
      const ValueKey<String>('fushi_reader_panel_switcher'),
    );

    for (final String side in <String>['right', 'left']) {
      testWidgets('停靠 $side：盖住切换条与面板，进场动画期间只报一次', (WidgetTester tester) async {
        final List<ReaderPanelOccupancy?> reports = (await open(
          tester,
          window: const Size(1280, 800),
          side: side,
        )).reports;
        expect(reports, hasLength(1));
        final EdgeInsets inset = reports.single!.insetsFor(1280);
        if (side == 'right') {
          expect(
            1280 - inset.right,
            lessThanOrEqualTo(tester.getRect(rail).left),
          );
          expect(inset.left, 0);
        } else {
          expect(inset.left, greaterThanOrEqualTo(tester.getRect(rail).right));
          expect(inset.right, 0);
        }
        expect(
          inset.horizontal,
          lessThan(tester.getSize(panel).width + 100),
          reason: '只让出实际占的宽度',
        );
      });
    }

    testWidgets('切换面板不再上报；换停靠边只报换边，宽度不变', (WidgetTester tester) async {
      final ValueNotifier<String> kind = ValueNotifier<String>('settings');
      addTearDown(kind.dispose);
      final List<ReaderPanelOccupancy?> reports = (await open(
        tester,
        window: const Size(1280, 800),
        kind: kind,
      )).reports;
      kind.value = 'navigation';
      await tester.pumpAndSettle();
      expect(reports, hasLength(1));
      await tester.tap(
        find.byKey(const ValueKey<String>('reader_settings_side_toggle')),
      );
      await tester.pumpAndSettle();
      expect(reports, hasLength(2));
      expect(reports.last!.side, ReaderSideSheetSide.left);
      expect(reports.last!.fraction, reports.first!.fraction);
    });

    testWidgets('窄窗底部 sheet 不占左右；窗口拖宽成侧板才占，拖回又不占', (WidgetTester tester) async {
      final List<ReaderPanelOccupancy?> reports = (await open(
        tester,
        window: const Size(420, 800),
      )).reports;
      expect(reports, isEmpty);
      tester.view.physicalSize = const Size(1280, 800);
      await tester.pumpAndSettle();
      expect(reports.single, isNotNull);
      tester.view.physicalSize = const Size(420, 800);
      await tester.pumpAndSettle();
      expect(reports.last, isNull);
    });

    testWidgets('界面缩放：面板画在缩放画布上，让位按屏幕上看到的宽度', (WidgetTester tester) async {
      final List<ReaderPanelOccupancy?> reports = (await open(
        tester,
        window: const Size(1600, 1000),
        uiScale: 1.25,
      )).reports;
      final EdgeInsets inset = reports.single!.insetsFor(1600);
      expect(
        1600 - inset.right,
        lessThanOrEqualTo(tester.getRect(rail).left + 0.5),
      );
      expect(
        inset.right,
        greaterThanOrEqualTo(1600 - tester.getRect(panel).left),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(panel, findsNothing);
    });
  });
}

class _Page extends StatefulWidget {
  const _Page();

  @override
  State<_Page> createState() => _PageState();
}

class _PageState extends State<_Page> {
  double seenWidth = 0;
  EdgeInsets seenInset = EdgeInsets.zero;

  @override
  Widget build(BuildContext context) {
    seenWidth = MediaQuery.sizeOf(context).width;
    seenInset = ReaderPanelInsetHost.insetOf(context);
    return const SizedBox.expand();
  }
}
