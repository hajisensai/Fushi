import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/lyrics_player/lyrics_speed_panel.dart'
    show showLyricsAnchoredPanel;
import 'package:fushi/src/reader/reader_desktop_chrome.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/fushi_floating_toolbar.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi/src/utils/components/glass/fushi_menu_finger.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:material_ui/material_ui.dart';

/// 阅读器播放条 / 悬浮工具栏上点按弹锚定面板的键（音量）：触摸按住立刻展开，不弹名称
/// 提示。从 [ReaderHeaderAction] 起测，两条转按钮的路（[ReaderHeaderAction.toButton] /
/// [ReaderHeaderAction.toToolbarItem]）漏传 `opensMenu` 都会红。
///
/// 面板是路由，push 会取消按着的指针，测试 binding 因此和真 App 一样混入
/// [FushiHeldFingerBinding]。
class _Binding extends AutomatedTestWidgetsFlutterBinding
    with FushiHeldFingerBinding {}

enum _Skin { fushi, apple, eink }

const ValueKey<String> _key = ValueKey<String>('volume');
const String _tip = 'Volume 100%';
const String _panel = 'volume panel';

void main() {
  _Binding();

  setUp(FushiHeldFinger.instance.reset);

  int opened = 0;

  ReaderHeaderAction volume(
    BuildContext anchor, {
    bool opensMenu = true,
    bool enabled = true,
  }) => ReaderHeaderAction(
    key: _key,
    icon: FushiIcons.volumeUp,
    label: 'Volume',
    tooltip: _tip,
    opensMenu: opensMenu,
    onPressed: enabled
        ? () {
            opened++;
            unawaited(
              showLyricsAnchoredPanel(
                anchorContext: anchor,
                builder: (_) => const SizedBox(height: 80, child: Text(_panel)),
              ),
            );
          }
        : null,
  );

  Future<void> pumpHost(
    WidgetTester tester,
    _Skin skin,
    WidgetBuilder child,
  ) async {
    opened = 0;
    final bool apple = skin == _Skin.apple;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildFushiThemeData(
          scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
          textTheme: Typography.material2021().black,
          glass: apple ? FushiGlassMaterial.premium : FushiGlassMaterial.off,
          glassDesign: apple,
          eink: skin == _Skin.eink,
        ).copyWith(platform: TargetPlatform.iOS),
        builder: (BuildContext context, Widget? child) =>
            FushiGlassScope(child: child!),
        home: Scaffold(
          body: Center(child: Builder(builder: child)),
        ),
      ),
    );
    await tester.pump();
  }

  Future<void> settle(WidgetTester tester) async {
    for (int i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  /// 按住 400ms：过了按住即开的 300ms，还没到名称提示的 500ms。
  Future<TestGesture> hold(WidgetTester tester, Finder target) async {
    final TestGesture finger = await tester.startGesture(
      tester.getCenter(target),
      kind: PointerDeviceKind.touch,
    );
    await tester.pump(const Duration(milliseconds: 400));
    return finger;
  }

  Widget toolbar(ReaderHeaderAction action, {bool labels = false}) =>
      FushiFloatingToolbar(
        showLabels: labels,
        groups: <List<FushiToolbarItem>>[
          <FushiToolbarItem>[
            FushiToolbarItem(
              icon: FushiIcons.sort,
              label: 'Other',
              onPressed: () {},
            ),
            action.toToolbarItem(),
          ],
        ],
      );

  final Map<String, WidgetBuilder> bars = <String, WidgetBuilder>{
    '播放条图标按钮': (BuildContext c) => volume(c).toButton(color: Colors.black),
    '悬浮工具栏': (BuildContext c) => toolbar(volume(c)),
    '带标签的悬浮工具栏': (BuildContext c) => toolbar(volume(c), labels: true),
  };

  for (final _Skin skin in _Skin.values) {
    bars.forEach((String name, WidgetBuilder bar) {
      testWidgets('${skin.name}：$name 按住即开，不弹名称提示', (
        WidgetTester tester,
      ) async {
        await pumpHost(tester, skin, bar);
        final TestGesture finger = await hold(tester, find.byKey(_key));
        expect(opened, 1, reason: '手指还按着就打开');
        await settle(tester);
        expect(find.text(_panel), findsOneWidget);
        expect(find.text(_tip), findsNothing);
        await finger.up();
        await settle(tester);
        expect(opened, 1, reason: '抬手不再算一次点按');
        expect(find.text(_panel), findsOneWidget, reason: '原地松开面板留着');
      });
    });

    testWidgets('${skin.name}：收进「⋯」后按住「⋯」滑到这一项松开，面板照常打开', (
      WidgetTester tester,
    ) async {
      await pumpHost(
        tester,
        skin,
        (BuildContext c) => FushiFloatingToolbar(
          groups: const <List<FushiToolbarItem>>[],
          overflow: <FushiToolbarItem>[
            volume(c).toToolbarItem(),
            FushiToolbarItem(
              icon: FushiIcons.sort,
              label: 'Other',
              onPressed: () {},
            ),
          ],
        ),
      );
      final Finder more = find.byKey(kFushiToolbarOverflowKey);
      final Offset from = tester.getCenter(more);
      final TestGesture finger = await hold(tester, more);
      await settle(tester);
      expect(opened, 0, reason: '菜单里的一项，选中才打开');
      final Offset to = tester.getCenter(find.text('Volume'));
      for (int i = 1; i <= 6; i++) {
        await finger.moveTo(Offset.lerp(from, to, i / 6)!);
        await tester.pump(const Duration(milliseconds: 16));
      }
      await finger.up();
      await settle(tester);
      await settle(tester);
      expect(opened, 1);
      expect(find.text(_panel), findsOneWidget);
    });
  }

  testWidgets('桌面顶栏：平铺时按住即开，在 ⋮ 菜单里点选打开', (WidgetTester tester) async {
    Widget header(BuildContext c, {required bool folded}) =>
        ReaderDesktopHeader(
          title: 'Book',
          leading: const <ReaderHeaderAction>[],
          trailing: <ReaderHeaderAction>[if (!folded) volume(c)],
          overflowActions: <ReaderHeaderAction>[if (folded) volume(c)],
          textColor: Colors.black,
          backgroundColor: Colors.white,
        );
    await pumpHost(
      tester,
      _Skin.fushi,
      (BuildContext c) => header(c, folded: false),
    );
    final TestGesture finger = await hold(tester, find.byKey(_key));
    await settle(tester);
    expect(find.text(_panel), findsOneWidget);
    await finger.up();
    await tester.pumpWidget(const SizedBox());

    await pumpHost(
      tester,
      _Skin.fushi,
      (BuildContext c) => header(c, folded: true),
    );
    await tester.tap(
      find.byKey(const ValueKey<String>('fushi_desktop_header_overflow')),
    );
    await settle(tester);
    await tester.tap(find.text('Volume'));
    await settle(tester);
    await settle(tester);
    expect(opened, 1);
    expect(find.text(_panel), findsOneWidget);
  });

  for (final bool inToolbar in <bool>[false, true]) {
    final String where = inToolbar ? '悬浮工具栏' : '播放条图标按钮';
    Widget place(ReaderHeaderAction a) =>
        inToolbar ? toolbar(a) : a.toButton(color: Colors.black);

    testWidgets('$where：禁用时按住不开', (WidgetTester tester) async {
      await pumpHost(
        tester,
        _Skin.fushi,
        (BuildContext c) => place(volume(c, enabled: false)),
      );
      final TestGesture finger = await hold(tester, find.byKey(_key));
      await settle(tester);
      expect(opened, 0);
      expect(find.text(_panel), findsNothing);
      await finger.up();
      await settle(tester);
    });

    testWidgets('$where：不弹菜单的键长按仍显示名称提示', (WidgetTester tester) async {
      await pumpHost(
        tester,
        _Skin.fushi,
        (BuildContext c) => place(volume(c, opensMenu: false)),
      );
      final TestGesture finger = await hold(tester, find.byKey(_key));
      await settle(tester);
      expect(opened, 0);
      expect(find.text(_tip), findsOneWidget);
      await finger.up();
      await settle(tester);
    });
  }
}
