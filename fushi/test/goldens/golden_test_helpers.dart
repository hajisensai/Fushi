import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

Widget buildGoldenApp(
  Widget child, {
  ThemeData? theme,
  Size size = const Size(400, 200),
}) {
  return MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: theme ?? ThemeData.light(useMaterial3: true),
    home: Scaffold(
      body: Center(
        child: SizedBox(
          width: size.width,
          height: size.height,
          child: Center(child: child),
        ),
      ),
    ),
  );
}

/// 断言屏上没有宿主机的真实路径（临时目录 / 当前目录）。它们的长短随机器而变，画进截图后
/// 基准图就只在路径长度碰巧相同的机器上通过。
void expectNoHostPathRendered(WidgetTester tester) {
  final List<String> hostPaths = <String>[
    Directory.systemTemp.path,
    Directory.current.path,
  ];
  for (final RichText text in tester.widgetList<RichText>(
    find.byType(RichText, skipOffstage: false),
  )) {
    final String shown = text.text.toPlainText();
    for (final String hostPath in hostPaths) {
      expect(
        shown,
        isNot(contains(hostPath)),
        reason: 'a golden must not render a path of the machine it runs on',
      );
    }
  }
}
