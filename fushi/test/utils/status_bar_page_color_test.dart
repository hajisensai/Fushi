import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/components/fushi_desktop_title_bar.dart';
import 'package:fushi/src/utils/misc/system_overlay_style.dart';
import 'package:material_ui/material_ui.dart';

/// 状态栏图标的深浅跟页面最顶上一排像素走（BUG-6906，反馈 FNRzkvAuuD）：浅色主题下
/// 打开黑底页面（竖屏视频）时，根部按主题下发的深色图标压在黑底上看不清。
void main() {
  final GlobalKey<NavigatorState> navigator = GlobalKey<NavigatorState>();

  Future<void> pumpApp(WidgetTester tester, Widget home) async {
    tester.view.padding = const FakeViewPadding(top: 72, bottom: 48);
    tester.view.viewPadding = const FakeViewPadding(top: 72, bottom: 48);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        // 与 app_main.dart 的根部同款：按主题下发。
        builder: (BuildContext context, Widget? child) =>
            AnnotatedRegion<SystemUiOverlayStyle>(
              value: fushiSystemOverlayStyle(Brightness.light),
              child: child!,
            ),
        home: home,
      ),
    );
    await tester.pumpAndSettle();
  }

  Widget page(Color? top) => FushiTitleBarColorScope(
    colors: top == null ? null : fushiTitleBarColorsOn(top),
    child: Scaffold(backgroundColor: top),
  );

  Brightness? statusIcons() =>
      SystemChrome.latestStyle?.statusBarIconBrightness;

  testWidgets('浅色主题 + 黑底页：浅色状态栏图标，导航栏仍跟主题，退出后还原', (WidgetTester tester) async {
    await pumpApp(tester, const Scaffold());
    expect(statusIcons(), Brightness.dark);

    navigator.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => page(Colors.black)),
    );
    await tester.pumpAndSettle();
    expect(statusIcons(), Brightness.light);
    expect(SystemChrome.latestStyle?.statusBarBrightness, Brightness.dark);
    expect(
      SystemChrome.latestStyle?.systemNavigationBarIconBrightness,
      Brightness.dark,
    );

    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    expect(statusIcons(), Brightness.dark);
  });

  testWidgets('页顶颜色随状态变（视频加载完才变黑）：图标跟着变，子树不重挂', (WidgetTester tester) async {
    int mounts = 0;
    final ValueNotifier<Color?> top = ValueNotifier<Color?>(null);
    addTearDown(top.dispose);
    final Widget child = _MountProbe(onMount: () => mounts++);
    await pumpApp(
      tester,
      ValueListenableBuilder<Color?>(
        valueListenable: top,
        builder: (_, Color? color, __) => FushiTitleBarColorScope(
          colors: color == null ? null : fushiTitleBarColorsOn(color),
          child: child,
        ),
      ),
    );
    expect(statusIcons(), Brightness.dark, reason: '不表态 = 跟主题');
    top.value = Colors.black;
    await tester.pumpAndSettle();
    expect(statusIcons(), Brightness.light);
    top.value = Colors.white;
    await tester.pumpAndSettle();
    expect(statusIcons(), Brightness.dark);
    top.value = null;
    await tester.pumpAndSettle();
    expect(statusIcons(), Brightness.dark);
    expect(mounts, 1);
  });

  test('页面不自己一次性设状态栏样式（会被根部逐帧盖掉）', () {
    final List<String> hits = <String>[
      for (final File f
          in Directory('lib')
              .listSync(recursive: true)
              .whereType<File>()
              .where((File f) => f.path.endsWith('.dart')))
        if (f.readAsStringSync().contains(
          RegExp(r'SystemChrome\s*\.setSystemUIOverlayStyle\('),
        ))
          f.path.replaceAll(r'\', '/'),
    ];
    // 启动时根部还没建起来，只有那一次允许直接设。
    expect(hits, <String>['lib/app_main.dart']);
  });
}

class _MountProbe extends StatefulWidget {
  const _MountProbe({required this.onMount});

  final VoidCallback onMount;

  @override
  State<_MountProbe> createState() => _MountProbeState();
}

class _MountProbeState extends State<_MountProbe> {
  @override
  void initState() {
    super.initState();
    widget.onMount();
  }

  @override
  Widget build(BuildContext context) => const SizedBox.expand();
}
