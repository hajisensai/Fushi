import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:material_ui/material_ui.dart';

/// BUG-6469：玻璃菜单压在正文 WebView 上时要改走系统模糊，判据是「此刻屏幕上有没有
/// 平台视图」。判错的两头都看得见：漏判成灰块，误判则没有平台视图也丢掉着色器玻璃。
void main() {
  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          SystemChannels.platform_views,
          (MethodCall call) async => null,
        );
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform_views, null);
  });

  const Widget webView = SizedBox(
    width: 200,
    height: 200,
    child: UiKitView(viewType: 'web'),
  );

  Future<bool> ask(
    WidgetTester tester,
    Widget body, {
    TargetPlatform platform = TargetPlatform.iOS,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: platform),
        home: Scaffold(body: body),
      ),
    );
    await tester.pumpAndSettle();
    return fushiPlatformViewOnScreen(
      tester.element(find.byType(Scaffold).last),
    );
  }

  testWidgets('看得见的平台视图算数，排除了语义的也算', (WidgetTester tester) async {
    expect(await ask(tester, webView), isTrue);
    expect(await ask(tester, const ExcludeSemantics(child: webView)), isTrue);
  });

  testWidgets('没有、没显示、滚出屏幕的都不算', (WidgetTester tester) async {
    expect(await ask(tester, const SizedBox()), isFalse);
    expect(await ask(tester, const Offstage(child: webView)), isFalse);
    expect(
      await ask(
        tester,
        const Stack(children: <Widget>[Positioned(left: 5000, child: webView)]),
      ),
      isFalse,
    );
  });

  testWidgets('被别的整页盖住的不算', (WidgetTester tester) async {
    expect(await ask(tester, webView), isTrue);
    tester
        .state<NavigatorState>(find.byType(Navigator))
        .push(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text('x')),
          ),
        );
    await tester.pumpAndSettle();
    expect(fushiPlatformViewOnScreen(tester.element(find.text('x'))), isFalse);
  });

  testWidgets('只有 iOS 引擎会替平台视图叠系统模糊', (WidgetTester tester) async {
    expect(await ask(tester, webView, platform: TargetPlatform.macOS), isFalse);
  });

  testWidgets('对话框弹在平台视图上时，玻璃改走系统模糊', (WidgetTester tester) async {
    bool? inDialog;
    bool? panel;
    for (final Widget page in const <Widget>[webView, SizedBox()]) {
      await tester.pumpWidget(
        MaterialApp(
          key: ValueKey<Widget>(page),
          theme: buildFushiThemeData(
            scheme: ColorScheme.fromSeed(seedColor: kFushiDefaultSeed),
            textTheme: const TextTheme(),
            glassDesign: true,
          ).copyWith(platform: TargetPlatform.iOS),
          home: Scaffold(body: page),
        ),
      );
      await tester.pumpAndSettle();
      unawaited(
        showAppDialog<void>(
          context: tester.element(find.byType(Scaffold)),
          builder: (BuildContext context) => FushiAppleDialogPanel(
            radius: 26,
            child: Builder(
              builder: (BuildContext context) {
                inDialog = FushiOverPlatformView.of(context);
                return const SizedBox(width: 100, height: 100);
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      panel = tester
          .widget<GlassContainer>(find.byType(GlassContainer).first)
          .platformViewBackdrop;
      expect(inDialog, page == webView);
      expect(panel, page == webView);
    }
  });
}
