import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/media/video/video_apple_chrome.dart';
import 'package:fushi/src/models/theme_notifier.dart'
    show buildFushiColorScheme;
import 'package:fushi/src/pages/implementations/home_continue_hero_card.dart';
import 'package:fushi/src/settings/settings_schema_fields.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/fushi_floating_toolbar.dart';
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

List<List<String>> _groups(
  List<List<FushiToolbarItem>> groups, {
  required bool hasOverflow,
}) => <List<String>>[
  for (final List<FushiToolbarItem> g in fushiAppleCapsuleGroups(
    groups,
    hasOverflow: hasOverflow,
  ))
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
    test('落单的按钮并进相邻组，不再是一串孤立圆钮', () {
      expect(
        _groups(<List<FushiToolbarItem>>[
          <FushiToolbarItem>[_item('nav')],
          <FushiToolbarItem>[_item('audio')],
          <FushiToolbarItem>[_item('settings')],
        ], hasOverflow: true),
        <List<String>>[
          <String>['nav', 'audio'],
          <String>['settings'],
        ],
      );
    });

    test('没有「⋯」时末尾落单的并进前一组', () {
      expect(
        _groups(<List<FushiToolbarItem>>[
          <FushiToolbarItem>[_item('a'), _item('b')],
          <FushiToolbarItem>[_item('c')],
        ], hasOverflow: false),
        <List<String>>[
          <String>['a', 'b', 'c'],
        ],
      );
    });

    test('成组的保持原样，强调动作单独成块', () {
      expect(
        _groups(<List<FushiToolbarItem>>[
          <FushiToolbarItem>[_item('a'), _item('b')],
          <FushiToolbarItem>[_item('c'), _item('d')],
          <FushiToolbarItem>[_item('go', emphasized: true)],
        ], hasOverflow: false),
        <List<String>>[
          <String>['a', 'b'],
          <String>['c', 'd'],
          <String>['go'],
        ],
      );
    });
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
      await _pump(tester, row(value: '100'));
      expect(find.byIcon(FushiIcons.restoreBackup), findsNothing);
      await tester.enterText(find.byType(EditableText), '250');
      await tester.pump();
      expect(find.byIcon(FushiIcons.restoreBackup), findsNothing);
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      expect(find.byIcon(FushiIcons.restoreBackup), findsOneWidget);

      await _pump(tester, row(value: '300'));
      expect(find.byIcon(FushiIcons.restoreBackup), findsOneWidget);
    });
  });

  test('播放器玻璃压暗后，纯白画面上白字对比度不低于 4.5:1', () {
    final Color behind = Color.alphaBlend(kVideoAppleGlassDim, Colors.white);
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
