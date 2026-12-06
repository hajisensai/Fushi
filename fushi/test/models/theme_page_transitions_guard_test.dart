// 页面转场矩阵守卫。
//
// 两件事各有代价，都必须钉住：
//
// 1. **Android 必须用 [FushiPredictiveBackPageTransitionsBuilder]**。换回 Flutter 自带的
//    预测性返回转场，就把「侧滑返回让整个 app 永久点不动」的缺陷放回来了（平台重发
//    起始事件 / 手势中途路由被 pop 都会让 navigator 的手势计数失配，而 `_ModalScope`
//    直接用它驱动 IgnorePointer）。根因与三条失配序列见
//    `test/utils/adaptive/predictive_back_gesture_accounting_test.dart`。
// 2. **六个平台必须逐个列出**。`PageTransitionsTheme.builders` 是全量替换而非合并：
//    漏掉的平台会回落到 `ZoomPageTransitionsBuilder`，iOS / macOS 因此静默丢掉
//    Cupertino 的边缘滑动返回——没有任何报错，只有用户发现「滑不回去了」。
import 'package:drift/drift.dart' hide isNotNull;
import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/adaptive/fushi_page_backdrop.dart';
import 'package:fushi/src/utils/adaptive/fushi_page_transitions.dart';
import 'package:fushi/src/utils/adaptive/predictive_back_page_transitions.dart';
import 'package:fushi_core/fushi_core.dart';

/// Material 主题每个 builder 外面套着 [FushiBackdropPageTransitionsBuilder]（每页
/// 垫形状背景）；真正负责转场 / 返回手势的是它包着的那个。
PageTransitionsBuilder? _transition(PageTransitionsBuilder? builder) =>
    builder is FushiBackdropPageTransitionsBuilder ? builder.inner : builder;

void main() {
  late FushiDatabase db;
  late ThemeNotifier notifier;

  setUp(() async {
    db = FushiDatabase.forTesting(DatabaseConnection(NativeDatabase.memory()));
    await db.prefsCore.load();
    notifier = ThemeNotifier(db, () => const TextTheme());
  });

  tearDown(() async {
    notifier.dispose();
    await db.close();
  });

  test('Android 走 Fushi 自带手势记账的预测性返回转场', () {
    for (final ThemeData theme in <ThemeData>[
      notifier.theme,
      notifier.darkTheme,
    ]) {
      expect(
        _transition(
          theme.pageTransitionsTheme.builders[TargetPlatform.android],
        ),
        isA<FushiPredictiveBackPageTransitionsBuilder>(),
      );
    }
  });

  test('六个平台全部显式配置，iOS/macOS 仍是 Cupertino 转场', () {
    final Map<TargetPlatform, PageTransitionsBuilder> builders =
        notifier.theme.pageTransitionsTheme.builders;
    for (final TargetPlatform platform in TargetPlatform.values) {
      expect(
        builders[platform],
        isNotNull,
        reason: '$platform 缺 builder 会静默回落到 ZoomPageTransitionsBuilder',
      );
    }
    // 原生 Cupertino 转场 + 被 PopScope 否决时侧滑转 maybePop（left3533），
    // 行为测试见 test/utils/adaptive/vetoed_back_swipe_test.dart。
    expect(
      _transition(builders[TargetPlatform.iOS]),
      isA<FushiNativeCupertinoPageTransitionsBuilder>(),
    );
    expect(
      _transition(builders[TargetPlatform.macOS]),
      isA<FushiNativeCupertinoPageTransitionsBuilder>(),
    );
  });

  test('桌面三平台走 Fushi 共享轴转场（2026-10 动效重做，取代 Zoom）', () {
    final Map<TargetPlatform, PageTransitionsBuilder> builders =
        notifier.theme.pageTransitionsTheme.builders;
    for (final TargetPlatform platform in <TargetPlatform>[
      TargetPlatform.windows,
      TargetPlatform.linux,
      TargetPlatform.fuchsia,
    ]) {
      expect(
        _transition(builders[platform]),
        isA<FushiSharedAxisPageTransitionsBuilder>(),
        reason: '$platform',
      );
    }
  });

  test('Apple 设计系统：六个平台全部 Cupertino 推入转场，墨水屏仍是墨水屏版', () {
    ThemeData build({required bool eink}) => buildFushiThemeData(
      scheme: ColorScheme.fromSeed(seedColor: const Color(0xFF1F4959)),
      textTheme: const TextTheme(),
      glassDesign: true,
      eink: eink,
    );
    final Map<TargetPlatform, PageTransitionsBuilder> apple = build(
      eink: false,
    ).pageTransitionsTheme.builders;
    for (final TargetPlatform platform in TargetPlatform.values) {
      // 裸 CupertinoPageTransitionsBuilder 不认系统「减弱动态效果」，开了它的
      // 用户也要看 500ms 推入视差；行为测试见
      // test/models/apple_page_transitions_reduce_motion_test.dart。
      expect(
        _transition(apple[platform]),
        isA<FushiCupertinoPageTransitionsBuilder>(),
        reason: '$platform',
      );
    }
    final Map<TargetPlatform, PageTransitionsBuilder> eink = build(
      eink: true,
    ).pageTransitionsTheme.builders;
    expect(eink[TargetPlatform.android], isA<EinkNoPageTransitionsBuilder>());
    expect(
      eink[TargetPlatform.iOS],
      isA<EinkCupertinoPageTransitionsBuilder>(),
    );
  });

  // Apple 也必须套：用户自选的背景图片在 Apple 设计下照画（形状预设在 Apple 下由
  // LibraryShapeBackdrop.enabledFor 判为不画）。此前 Apple 不套，选了图整个 app
  // 一页都是白底。墨水屏不画任何背景，仍不套。
  test('Material 与 Apple 主题每页垫背景层；墨水屏不套', () {
    ThemeData build({required bool glassDesign, required bool eink}) =>
        buildFushiThemeData(
          scheme: ColorScheme.fromSeed(seedColor: const Color(0xFF1F4959)),
          textTheme: const TextTheme(),
          glassDesign: glassDesign,
          eink: eink,
        );
    for (final ThemeData theme in <ThemeData>[
      notifier.theme,
      build(glassDesign: true, eink: false),
    ]) {
      for (final PageTransitionsBuilder b
          in theme.pageTransitionsTheme.builders.values) {
        expect(b, isA<FushiBackdropPageTransitionsBuilder>());
      }
    }
    for (final bool glassDesign in <bool>[false, true]) {
      for (final PageTransitionsBuilder b in build(
        glassDesign: glassDesign,
        eink: true,
      ).pageTransitionsTheme.builders.values) {
        expect(b, isNot(isA<FushiBackdropPageTransitionsBuilder>()));
      }
    }
  });
}
