import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/onboarding/recommended_pack_download_controller.dart';
import 'package:fushi/src/onboarding/recommended_pack_download_mini_bar.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/misc/toast_severity.dart';

/// 推荐包已下线：首页迷你条只给老用户盘上遗留的包一个删除入口，不再有导入 / 续传 /
/// 取消（拍板 pr5087-minibar-import）。
void main() {
  late Directory packDir;

  setUp(() {
    packDir = Directory.systemTemp.createTempSync('recommended_pack_bar');
  });

  tearDown(() {
    if (packDir.existsSync()) packDir.deleteSync(recursive: true);
  });

  Widget host(
    RecommendedPackDownloadController controller, {
    VoidCallback? onDelete,
  }) {
    return MaterialApp(
      home: Scaffold(
        body: Column(
          children: <Widget>[
            const Expanded(child: SizedBox.expand()),
            RecommendedPackDownloadMiniBarView(
              controller: controller,
              onDelete: onDelete ?? () {},
            ),
          ],
        ),
      ),
    );
  }

  // 迷你条出现走 M3E 弹簧：占位 AnimatedSize 从 0 高展开 + 交错入场，只 pump 一帧时
  // 条仍被裁在 0 高里点不到。
  Future<void> pumpEntrance(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
  }

  RecommendedPackDownloadController newController() {
    return RecommendedPackDownloadController(
      packDirectory: () => packDir,
      showOutcome: (String message, ToastSeverity severity) {},
    );
  }

  testWidgets('空闲时不渲染，也不占布局', (WidgetTester tester) async {
    final RecommendedPackDownloadController controller = newController();
    addTearDown(controller.dispose);

    await tester.pumpWidget(host(controller));
    await tester.pump();

    expect(find.text(t.onboarding_pack_status_paused), findsNothing);
    expect(find.text(t.onboarding_pack_status_ready), findsNothing);
    expect(find.text(t.onboarding_pack_delete_action), findsNothing);
  });

  testWidgets('遗留半截：报占用字节，只给「删除」，没有继续 / 导入', (WidgetTester tester) async {
    final RecommendedPackDownloadController controller = newController();
    addTearDown(controller.dispose);

    await tester.pumpWidget(host(controller));
    controller.stage.value = RecommendedPackDownloadStage.paused;
    controller.receivedBytes.value = 3 * 1024 * 1024 * 1024;
    await pumpEntrance(tester);

    expect(find.text(t.onboarding_pack_status_paused), findsOneWidget);
    expect(find.text('3.0 GB'), findsOneWidget);
    expect(find.text(t.onboarding_pack_delete_action), findsOneWidget);
    expect(find.byType(FilledButton), findsNothing, reason: '不再有「继续下载」');
  });

  testWidgets('遗留完整包：只给「删除」，没有「现在导入」', (WidgetTester tester) async {
    final RecommendedPackDownloadController controller = newController();
    addTearDown(controller.dispose);

    await tester.pumpWidget(host(controller));
    controller.stage.value = RecommendedPackDownloadStage.downloaded;
    await pumpEntrance(tester);

    expect(find.text(t.onboarding_pack_status_ready), findsOneWidget);
    expect(find.text(t.onboarding_pack_leftover_hint), findsOneWidget);
    expect(find.text(t.onboarding_pack_delete_action), findsOneWidget);
    expect(find.byType(FilledButton), findsNothing, reason: '不再有「现在导入」');
  });

  testWidgets('BUG-6406 减弱动态效果下出现与收起都不在布局途中标脏', (WidgetTester tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final RecommendedPackDownloadController controller = newController();
    addTearDown(controller.dispose);

    await tester.pumpWidget(host(controller));
    controller.stage.value = RecommendedPackDownloadStage.downloaded;
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text(t.onboarding_pack_status_ready), findsOneWidget);

    controller.stage.value = RecommendedPackDownloadStage.idle;
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text(t.onboarding_pack_status_ready), findsNothing);
  });

  testWidgets('点「删除」只回调宿主（确认框那一层），不直接动磁盘', (WidgetTester tester) async {
    final RecommendedPackDownloadController controller = newController();
    addTearDown(controller.dispose);
    int deletes = 0;

    await tester.pumpWidget(host(controller, onDelete: () => deletes += 1));
    controller.stage.value = RecommendedPackDownloadStage.downloaded;
    await pumpEntrance(tester);

    await tester.tap(find.text(t.onboarding_pack_delete_action));
    await tester.pump();
    expect(deletes, 1, reason: '删除必须经宿主的确认框，controller 的原语不能被按钮直连');
    expect(controller.stage.value, RecommendedPackDownloadStage.downloaded);
  });

  testWidgets('删除失败：错误原因取代副标题', (WidgetTester tester) async {
    final RecommendedPackDownloadController controller = newController();
    addTearDown(controller.dispose);

    await tester.pumpWidget(host(controller));
    controller.stage.value = RecommendedPackDownloadStage.downloaded;
    controller.error.value = t.onboarding_pack_discard_failed;
    await pumpEntrance(tester);

    expect(find.text(t.onboarding_pack_discard_failed), findsOneWidget);
    expect(find.text(t.onboarding_pack_leftover_hint), findsNothing);
  });

  testWidgets('收起只收这条，不动磁盘上的包', (WidgetTester tester) async {
    final RecommendedPackDownloadController controller = newController();
    addTearDown(controller.dispose);

    await tester.pumpWidget(host(controller));
    controller.stage.value = RecommendedPackDownloadStage.paused;
    await pumpEntrance(tester);
    expect(find.text(t.onboarding_pack_status_paused), findsOneWidget);

    await tester.tap(find.byIcon(FushiIcons.close));
    await tester.pump();

    expect(find.text(t.onboarding_pack_status_paused), findsNothing);
    expect(controller.stage.value, RecommendedPackDownloadStage.paused);
    expect(controller.isActive, isTrue);
  });
}
