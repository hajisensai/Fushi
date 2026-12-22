import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/media/video/video_apple_chrome.dart';
import 'package:fushi/src/models/theme_notifier.dart'
    show buildFushiColorScheme;
import 'package:fushi/src/pages/implementations/home_continue_hero_card.dart';
import 'package:fushi/src/settings/settings_schema_fields.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/fushi_floating_toolbar.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_bar_cluster.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_controls.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:material_ui/material_ui.dart';

FushiToolbarItem _item(String label, {bool emphasized = false}) =>
    FushiToolbarItem(
      icon: Icons.circle,
      label: label,
      emphasized: emphasized,
      onPressed: () {},
    );

List<List<String>> _groups(List<List<FushiToolbarItem>> groups) =>
    <List<String>>[
      for (final List<FushiToolbarItem> g in fushiAppleCapsuleGroups(groups))
        <String>[for (final FushiToolbarItem i in g) i.label],
    ];

Future<void> _pump(WidgetTester tester, Widget child) async {
  tester.view.physicalSize = const Size(900, 700);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildFushiThemeData(
        scheme: ColorScheme.fromSeed(seedColor: Colors.purple),
        textTheme: Typography.material2021().black,
        glassDesign: true,
        glass: FushiGlassMaterial.standard,
      ).copyWith(platform: TargetPlatform.windows),
      home: FushiGlassScope(
        child: FushiFocusRoot(
          child: Scaffold(body: SingleChildScrollView(child: child)),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  group('Apple 工具栏胶囊分组', () {
    test('各组并成一枚胶囊，空组不占位', () {
      expect(
        _groups(<List<FushiToolbarItem>>[
          <FushiToolbarItem>[_item('nav'), _item('audio')],
          <FushiToolbarItem>[],
          <FushiToolbarItem>[_item('settings')],
        ]),
        <List<String>>[
          <String>['nav', 'audio', 'settings'],
        ],
      );
    });

    test('强调动作单独成块', () {
      expect(
        _groups(<List<FushiToolbarItem>>[
          <FushiToolbarItem>[_item('a'), _item('b')],
          <FushiToolbarItem>[_item('c')],
          <FushiToolbarItem>[_item('go', emphasized: true)],
        ]),
        <List<String>>[
          <String>['a', 'b', 'c'],
          <String>['go'],
        ],
      );
    });
  });

  testWidgets('浮在页图上的阅读器顶栏：动作并成一枚胶囊，普通页面仍是独立圆钮', (WidgetTester tester) async {
    Widget bar({required bool overContent}) => SizedBox(
      width: 860,
      child: FushiFloatingTopBar(
        title: 'Book',
        titleBacking: overContent,
        actions: <List<FushiToolbarItem>>[
          <FushiToolbarItem>[_item('a')],
          <FushiToolbarItem>[_item('b'), _item('c')],
        ],
      ),
    );
    await _pump(tester, bar(overContent: true));
    expect(find.byType(FushiAppleBarCluster), findsNothing);
    expect(find.byType(FushiFloatingToolbar), findsOneWidget);
    await _pump(tester, bar(overContent: false));
    expect(find.byType(FushiAppleBarCluster), findsWidgets);
  });

  testWidgets('图标 + 文字的分段在 Apple 下只画文字、单行高', (WidgetTester tester) async {
    await _pump(
      tester,
      FushiSegmentedButton<int>(
        expandedInsets: EdgeInsets.zero,
        segments: <ButtonSegment<int>>[
          for (int i = 0; i < 4; i++)
            ButtonSegment<int>(
              value: i,
              icon: const FushiIcon(FushiIcons.settings),
              label: Text('Tab $i'),
            ),
        ],
        selected: const <int>{0},
        onSelectionChanged: (_) {},
      ),
    );
    expect(find.byType(FushiIcon), findsNothing);
    for (int i = 0; i < 4; i++) {
      expect(find.text('Tab $i'), findsWidgets);
    }
    expect(
      tester.getSize(find.byType(FushiAppleSegmentedControl)).height,
      lessThanOrEqualTo(36),
    );
  });

  group('Apple 设置里的数值行', () {
    Widget row({required String value}) => AdaptiveSettingsSection(
      children: <Widget>[
        SettingsNumberField(
          key: ValueKey<String>(value),
          title: 'Delay',
          subtitle: 'How long to wait',
          icon: null,
          suffixText: 'ms',
          initialValue: value,
          resetValue: '100',
          onReset: () {},
          onChanged: (_) {},
        ),
      ],
    );

    testWidgets('说明紧跟标题，输入框在整行竖直居中', (WidgetTester tester) async {
      await _pump(tester, row(value: '100'));
      final Rect title = tester.getRect(find.text('Delay'));
      final Rect note = tester.getRect(find.text('How long to wait'));
      final Rect field = tester.getRect(find.byType(EditableText));
      expect(note.top - title.bottom, lessThan(4));
      expect(
        field.center.dy,
        moreOrLessEquals((title.top + note.bottom) / 2, epsilon: 2),
      );
      expect(field.left, greaterThan(title.right));
      expect(tester.takeException(), isNull);
    });

    testWidgets('重置钮只在值不是默认值时出现', (WidgetTester tester) async {
      final Finder reset = find.byWidgetPredicate(
        (Widget w) => w is FushiIcon && w.icon == FushiIcons.restoreBackup,
      );
      await _pump(tester, row(value: '100'));
      expect(reset, findsNothing);
      await tester.enterText(find.byType(EditableText), '250');
      await tester.pump();
      expect(reset, findsNothing);
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      expect(reset, findsOneWidget);

      await _pump(tester, row(value: '300'));
      expect(reset, findsOneWidget);
    });
  });

  test('播放器不压暗画面，纯白画面上玻璃里的白字对比度不低于 4.5:1', () {
    final Color behind = Color.alphaBlend(kVideoAppleGlassFill, Colors.white);
    final double contrast = 1.05 / (behind.computeLuminance() + 0.05);
    expect(contrast, greaterThanOrEqualTo(4.5));
  });

  group('首页「继续」主卡', () {
    test('淡色封面不会被提成高饱和色块，白字仍读得清', () {
      for (final int seed in <int>[0xFFB98A9C, 0xFF6F86B8, 0xFFFF1744]) {
        final Color fill = homeContinueHeroFill(
          buildFushiColorScheme(
            seedColor: Color(seed),
            brightness: Brightness.dark,
          ),
        );
        expect(
          HSLColor.fromColor(fill).saturation,
          moreOrLessEquals(0.34, epsilon: 0.03),
        );
        final double contrast = 1.05 / (fill.computeLuminance() + 0.05);
        expect(contrast, greaterThanOrEqualTo(7));
      }
    });

    testWidgets('按封面定的宽度里，封面撑满内高且留得下信息列', (WidgetTester tester) async {
      late double width;
      await _pump(
        tester,
        Builder(
          builder: (BuildContext context) {
            width = homeContinueHeroPortraitWidth(
              context,
              height: 440,
              coverAspectRatio: 2 / 3,
            );
            return const SizedBox.shrink();
          },
        ),
      );
      expect(width, greaterThan(400 * 2 / 3 + 60 + 160));
    });
  });
}
