// 懒加载列表里的分组与跳转条（SettingsKitScaffold 的共用件）。跳转条只认已挂载的
// 分组时，刚好卡在加载边缘的分组会让它无休止地出现 / 消失：条一出现就把正文往下
// 推，分组被推出加载范围回收，条消失，正文回来，分组又建出来……
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/settings/settings_kit_core.dart';

const Size _window = Size(480, 900);

Widget _section(String title, double height) => SettingsSectionAnchor(
  key: ValueKey<String>(title),
  title: title,
  child: SizedBox(height: height, child: Text(title)),
);

/// 一页设置：[sections] 每次重建时现取，放进懒加载的 ListView 或（[lazy] 为 false）
/// 一次建完的 Column。
class _Page extends StatefulWidget {
  const _Page({required this.sections, this.lazy = true, super.key});

  final List<Widget> sections;
  final bool lazy;

  @override
  State<_Page> createState() => _PageState();
}

class _PageState extends State<_Page> {
  late List<Widget> sections = widget.sections;
  late ScrollController scroll;

  void show(List<Widget> next) => setState(() => sections = next);

  @override
  Widget build(BuildContext context) => MaterialApp(
    home: SettingsKitScaffold(
      title: 'Page',
      bodyConsumesTopPadding: true,
      bodyBuilder:
          (
            BuildContext context,
            ScrollController controller,
            SettingsSectionSpy spy,
          ) {
            scroll = controller;
            final EdgeInsets padding = EdgeInsets.only(
              top: MediaQuery.paddingOf(context).top,
            );
            return widget.lazy
                ? ListView(
                    controller: controller,
                    padding: padding,
                    children: sections,
                  )
                : SingleChildScrollView(
                    controller: controller,
                    padding: padding,
                    child: Column(children: sections),
                  );
          },
    ),
  );
}

Future<_PageState> _pump(
  WidgetTester tester,
  List<Widget> sections, {
  bool lazy = true,
}) async {
  tester.view.physicalSize = _window;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final GlobalKey<_PageState> key = GlobalKey<_PageState>();
  await tester.pumpWidget(_Page(key: key, sections: sections, lazy: lazy));
  return key.currentState!;
}

final Finder _bar = find.byType(SettingsSectionJumpBar);

List<String> _titles(WidgetTester tester) => <String>[
  for (final (String _, String title)
      in tester.widget<SettingsSectionJumpBar>(_bar).sections)
    title,
];

void main() {
  testWidgets('a section at the loading edge does not toggle the bar forever', (
    WidgetTester tester,
  ) async {
    // 第二个分组的顶边从「加载范围内」一路挪到「加载范围外」，必经过那条窄带。
    final double edge = _window.height + 250;
    bool shown = false;
    bool hidden = false;
    for (double height = edge - 200; height <= edge + 20; height += 10) {
      await tester.pumpWidget(const SizedBox());
      await _pump(tester, <Widget>[
        _section('First', height),
        _section('Second', 400),
      ]);
      // 循环时这里永远停不下来：超时即红。
      await tester.pumpAndSettle(
        const Duration(milliseconds: 50),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 10),
      );
      if (_bar.evaluate().isEmpty) {
        hidden = true;
      } else {
        shown = true;
      }
    }
    // 扫描确实跨过了边缘，否则上面什么也没验到。
    expect(shown, isTrue);
    expect(hidden, isTrue);
  });

  testWidgets('a section scrolled out of a lazy list stays in the bar and can '
      'be jumped to', (WidgetTester tester) async {
    final _PageState page = await _pump(tester, <Widget>[
      _section('First', 600),
      _section('Second', 3000),
      _section('Third', 1500),
    ]);
    await tester.pumpAndSettle();
    expect(_titles(tester), <String>['First', 'Second']);

    page.scroll.jumpTo(page.scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(_titles(tester), <String>['First', 'Second', 'Third']);
    expect(find.byKey(const ValueKey<String>('First')), findsNothing);

    tester
        .widget<SettingsSectionJumpBar>(_bar)
        .onSelected(tester.widget<SettingsSectionJumpBar>(_bar).sections[0].$1);
    await tester.pumpAndSettle();
    expect(page.scroll.offset, 0);
    expect(find.byKey(const ValueKey<String>('First')), findsOne);
    // 认回原来的分组，不是多出一个。
    expect(_titles(tester), <String>['First', 'Second', 'Third']);
  });

  testWidgets('a removed section leaves the bar', (WidgetTester tester) async {
    for (final bool lazy in <bool>[true, false]) {
      await tester.pumpWidget(const SizedBox());
      final _PageState page = await _pump(tester, <Widget>[
        _section('First', 200),
        _section('Second', 200),
        _section('Third', 200),
      ], lazy: lazy);
      await tester.pumpAndSettle();
      expect(_titles(tester), <String>['First', 'Second', 'Third']);

      page.show(<Widget>[_section('First', 200), _section('Third', 200)]);
      await tester.pumpAndSettle();
      expect(_titles(tester), <String>['First', 'Third'], reason: 'lazy $lazy');

      page.show(<Widget>[_section('First', 200)]);
      await tester.pumpAndSettle();
      expect(_bar, findsNothing, reason: 'lazy $lazy');
    }
  });

  testWidgets('a section removed while unloaded leaves the bar once its place '
      'is scrolled into view', (WidgetTester tester) async {
    final _PageState page = await _pump(tester, <Widget>[
      _section('First', 200),
      _section('Second', 200),
      _section('Third', 4000),
    ]);
    await tester.pumpAndSettle();
    page.scroll.jumpTo(3000);
    await tester.pumpAndSettle();
    page.show(<Widget>[_section('First', 200), _section('Third', 4000)]);
    page.scroll.jumpTo(0);
    await tester.pumpAndSettle();
    expect(_titles(tester), <String>['First', 'Third']);
  });
}
