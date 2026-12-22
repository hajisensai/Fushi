import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/components/fushi_solid_controls.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_expressive_progress.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart'
    show GlassSwitch;

// BUG-3309：`auto` 下五平台统一 MD3（M3E）。Fushi 包装层曾有直通 SDK `X.adaptive`
// 的 `.adaptive` 构造器，后者按 ThemeData.platform 选外观——iOS 上于是出绿色
// Cupertino 开关（不跟主题色）、菊花、Cupertino 对话框。隐藏的 Cupertino 设计
// 系统删掉后，开关 / 滑块 / 勾选 / 单选 / 对话框包装层已没有 `.adaptive` 构造器
// （写不出来）。2026-12-22 起选择类控件在 Fushi 设计下也用 Cupertino 形态，但颜色
// 始终跟主题、不分平台。

const Color _iosGreen = Color(0xFF34C759); // CupertinoColors.systemGreen（浅色）

ThemeData _theme({required TargetPlatform platform}) => buildFushiThemeData(
  scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
  textTheme: Typography.material2021().black,
  glass: FushiGlassMaterial.off,
  glassDesign: false,
).copyWith(platform: platform);

Future<void> _pump(WidgetTester tester, ThemeData theme, Widget child) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: theme,
      home: FushiGlassScope(
        child: Scaffold(
          body: Center(child: SizedBox(width: 360, child: child)),
        ),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  group('Fushi on iOS keeps its own palette', () {
    testWidgets('FushiSwitch does not paint the iOS green track', (
      WidgetTester tester,
    ) async {
      final ThemeData theme = _theme(platform: TargetPlatform.iOS);
      // 正对照：同一主题下裸 Switch.adaptive 确实画 iOS 绿，证明匹配器能区分。
      await _pump(
        tester,
        theme,
        Switch.adaptive(value: true, onChanged: (_) {}),
      );
      expect(find.byType(Switch), paints..rrect(color: _iosGreen));

      // Fushi 的开关是 Cupertino 形态（2026-12-22 起），但开态跟主题色，不是 iOS 绿。
      await _pump(tester, theme, FushiSwitch(value: true, onChanged: (_) {}));
      expect(find.byType(Switch), findsNothing);
      expect(
        find.byType(FushiSolidSwitch),
        paints..rrect(color: theme.colorScheme.primary),
      );
      expect(
        find.byType(FushiSolidSwitch),
        isNot(paints..rrect(color: _iosGreen)),
      );
    });

    testWidgets(
      'FushiCircularProgressIndicator.adaptive is the M3E wavy ring',
      (WidgetTester tester) async {
        await _pump(
          tester,
          _theme(platform: TargetPlatform.iOS),
          const FushiCircularProgressIndicator.adaptive(),
        );
        expect(find.byType(CupertinoActivityIndicator), findsNothing);
        expect(find.byType(FushiWavyCircularProgress), findsOneWidget);
        await tester.pump(const Duration(milliseconds: 300));
      },
    );
  });

  group('Fushi on macOS keeps its own palette', () {
    testWidgets('FushiSwitch / progress on macOS follow the theme', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        _theme(platform: TargetPlatform.macOS),
        Column(
          children: <Widget>[
            FushiSwitch(value: true, onChanged: (_) {}),
            const FushiCircularProgressIndicator.adaptive(),
          ],
        ),
      );
      expect(
        find.byType(FushiSolidSwitch),
        paints..rrect(
          color: _theme(platform: TargetPlatform.macOS).colorScheme.primary,
        ),
      );
      expect(find.byType(CupertinoActivityIndicator), findsNothing);
      await tester.pump(const Duration(milliseconds: 300));
    });
  });

  // 源码层的守卫（SDK `X.adaptive(` / `showAdaptiveDialog` 等平台分派入口、手写的
  // 平台 → Cupertino 分派，只减不增）在 sdk_platform_dispatch_ratchet_test.dart。
}
