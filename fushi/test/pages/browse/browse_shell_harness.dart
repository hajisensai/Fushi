import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';

import '../../helpers/shortcut_scope.dart';

/// 三种外观。
enum BrowseSkin { fushi, eink, apple }

const Size kBrowseWide = Size(1280, 800);
const Size kBrowseNarrow = Size(390, 844);

Future<void> pumpBrowseShell(
  WidgetTester tester,
  Widget child, {
  required BrowseSkin skin,
  required Size size,
  TargetPlatform? platform,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    TranslationProvider(
      child: MaterialApp(
        theme:
            buildFushiThemeData(
              scheme: skin == BrowseSkin.eink
                  ? const ColorScheme.highContrastLight()
                  : ColorScheme.fromSeed(seedColor: Colors.teal),
              textTheme: Typography.material2021().black,
              eink: skin == BrowseSkin.eink,
              glassDesign: skin == BrowseSkin.apple,
            ).copyWith(
              platform:
                  platform ??
                  (size.width > 600
                      ? TargetPlatform.windows
                      : TargetPlatform.android),
            ),
        // app 根部恒挂快捷键作用域，右键菜单从它取绑定。
        builder: (_, Widget? child) => withShortcutScope(child!),
        home: FushiGlassScope(
          child: Scaffold(body: SafeArea(bottom: false, child: child)),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
}
