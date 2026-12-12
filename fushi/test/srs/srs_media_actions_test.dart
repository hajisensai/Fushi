import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/gestures.dart'
    show PointerDeviceKind, kSecondaryMouseButton;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/pages/implementations/srs/srs_media_actions.dart';
import 'package:fushi/src/shortcuts/context_menu_trigger.dart';
import 'package:fushi/src/shortcuts/shortcut_registry.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/app_ui_scale.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  final MemoryImage image = MemoryImage(
    base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
    ),
  );

  testWidgets('复制图片解析原图并转成 PNG，不依赖缩略图大小', (WidgetTester tester) async {
    final Uint8List? bytes = await tester.runAsync<Uint8List?>(
      () => srsImagePng(image),
    );
    expect(bytes, isNotNull);
    expect(bytes!.take(8), <int>[137, 80, 78, 71, 13, 10, 26, 10]);
  });

  testWidgets('缩放界面右键封面提供复制和放大，链接只归左键', (WidgetTester tester) async {
    int links = 0;
    await tester.pumpWidget(
      ShortcutBindingScope(
        registry: FushiShortcutRegistry()..loadDefaults(TargetPlatform.windows),
        child: FushiAppUiScale(
          scale: 1.25,
          child: MaterialApp(
            theme: buildFushiThemeData(
              scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
              textTheme: Typography.material2021().black,
              glass: FushiGlassMaterial.off,
              glassDesign: false,
            ),
            builder: (BuildContext context, Widget? child) =>
                FushiGlassScope(child: child!),
            home: Scaffold(
              body: ProviderScope(
                child: Center(
                  child: SrsImageActions(
                    provider: image,
                    picture: () => const SizedBox.square(dimension: 200),
                    onLink: () => links++,
                    child: const SizedBox.square(dimension: 100),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    final Finder cover = find.byType(SrsImageActions);
    await tester.tap(cover);
    expect(links, 1);
    final TestGesture mouse = await tester.startGesture(
      tester.getCenter(cover),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await mouse.up();
    await tester.pumpAndSettle();
    expect(find.text(t.reader_copy_image), findsOneWidget);
    await tester.tap(find.text(t.srs_review_layout_image_large));
    await tester.pumpAndSettle();
    expect(links, 1);
    expect(find.byType(InteractiveViewer), findsOneWidget);
    // 复习库的作用域在页面内部，根导航器的看图路由也要沿用它。
    expect(
      ProviderScope.containerOf(
        tester.element(find.byType(InteractiveViewer)),
        listen: false,
      ),
      same(ProviderScope.containerOf(tester.element(cover), listen: false)),
    );
    await tester.tap(find.byType(InteractiveViewer));
    await tester.pumpAndSettle();
    expect(find.byType(InteractiveViewer), findsNothing);
  });
}
