// material_ui 1.11 升级：官方 M3E 新件接线（ElevatedButton 变体、IconButton
// 变体就近继承、官方弹簧 token）。
// material_ui 1.14 升级：Filled / Outlined / Text 按钮 M3E 变体与官方 toggle、
// 官方 LoadingIndicator、TextTheme 的 emphasized 槽位。
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_expressive_progress.dart';
import 'package:fushi/src/utils/components/fushi_fill_slot.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_expressive_controls.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:material_ui/material_ui.dart';

ThemeData _theme({bool eink = false, bool glassDesign = false}) =>
    buildFushiThemeData(
      scheme: ColorScheme.fromSeed(seedColor: Colors.blue),
      textTheme: const TextTheme(),
      eink: eink,
      glassDesign: glassDesign,
    );

void main() {
  group('ElevatedButton 走官方 M3E', () {
    test('MD3 主题打开 M3E 变体、不写死形状（保留官方按压 / 选中形变）', () {
      final ElevatedButtonThemeData data = _theme().elevatedButtonTheme;
      expect(data.variant, StyleVariant.material3Expressive);
      expect(data.style?.shape, isNull);
    });

    test('Apple 与墨水屏保持 M3 原件与全胶囊', () {
      for (final ThemeData theme in <ThemeData>[
        _theme(glassDesign: true),
        _theme(eink: true),
      ]) {
        expect(theme.elevatedButtonTheme.variant, isNull);
        expect(
          theme.elevatedButtonTheme.style?.shape?.resolve(<WidgetState>{}),
          isA<StadiumBorder>(),
        );
      }
    });
  });

  testWidgets('填充槽里的 IconButton 经 variantOf 继承祖先 M3E 变体', (
    WidgetTester tester,
  ) async {
    StyleVariant? resolved;
    await tester.pumpWidget(
      MaterialApp(
        theme: _theme(),
        home: Scaffold(
          body: FushiFillSlot.wrap(
            extent: const Size(40, 40),
            shape: const StadiumBorder(),
            child: Builder(
              builder: (BuildContext context) {
                resolved = IconButtonTheme.variantOf(context);
                return const SizedBox();
              },
            ),
          ),
        ),
      ),
    );
    expect(resolved, StyleVariant.material3Expressive);
  });

  test('FushiSprings 取官方 Springs 的 expressive 一族', () {
    void same(FushiSpringSpec spec, SpringDescription official) {
      expect(spec.stiffness, official.stiffness);
      expect(spec.description.damping, closeTo(official.damping, 1e-9));
    }

    same(FushiSprings.spatialFast, Springs.expressiveFastSpatial);
    same(FushiSprings.spatialDefault, Springs.expressiveDefaultSpatial);
    same(FushiSprings.spatialSlow, Springs.expressiveSlowSpatial);
    same(FushiSprings.effectsFast, Springs.expressiveFastEffects);
    same(FushiSprings.effectsDefault, Springs.expressiveDefaultEffects);
    same(FushiSprings.effectsSlow, Springs.expressiveSlowEffects);
  });

  group('Filled / Outlined / Text 走官方 M3E（material_ui 1.13 / 1.14）', () {
    test('MD3 主题打开 M3E 变体、不写死形状', () {
      final ThemeData theme = _theme();
      expect(theme.filledButtonTheme.variant, StyleVariant.material3Expressive);
      expect(
        theme.outlinedButtonTheme.variant,
        StyleVariant.material3Expressive,
      );
      expect(theme.textButtonTheme.variant, StyleVariant.material3Expressive);
      expect(theme.filledButtonTheme.style?.shape, isNull);
      expect(theme.outlinedButtonTheme.style?.shape, isNull);
      expect(theme.textButtonTheme.style?.shape, isNull);
    });

    test('Apple 与墨水屏保持 M3 原件与全胶囊', () {
      for (final ThemeData theme in <ThemeData>[
        _theme(glassDesign: true),
        _theme(eink: true),
      ]) {
        for (final (StyleVariant?, ButtonStyle?) entry
            in <(StyleVariant?, ButtonStyle?)>[
              (theme.filledButtonTheme.variant, theme.filledButtonTheme.style),
              (
                theme.outlinedButtonTheme.variant,
                theme.outlinedButtonTheme.style,
              ),
              (theme.textButtonTheme.variant, theme.textButtonTheme.style),
            ]) {
          expect(entry.$1, isNull);
          expect(
            entry.$2?.shape?.resolve(<WidgetState>{}),
            isA<StadiumBorder>(),
          );
        }
      }
    });

    test('主题配色 / 描边在 toggle 选中态让位给官方', () {
      final ThemeData theme = _theme();
      final ButtonStyle outlined = theme.outlinedButtonTheme.style!;
      expect(
        outlined.foregroundColor?.resolve(<WidgetState>{}),
        theme.colorScheme.onSurface,
      );
      expect(
        outlined.foregroundColor?.resolve(<WidgetState>{WidgetState.selected}),
        isNull,
      );
      expect(outlined.side?.resolve(<WidgetState>{}), isNotNull);
      expect(
        outlined.side?.resolve(<WidgetState>{WidgetState.selected}),
        isNull,
      );
      final ButtonStyle elevated = theme.elevatedButtonTheme.style!;
      expect(
        elevated.backgroundColor?.resolve(<WidgetState>{}),
        theme.colorScheme.surfaceContainerHigh,
      );
      expect(
        elevated.backgroundColor?.resolve(<WidgetState>{WidgetState.selected}),
        isNull,
      );
    });

    testWidgets('尺寸档 / 形状经 sizeVariant / shapeVariant 交给官方按钮', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: _theme(),
          home: Scaffold(
            body: Center(
              child: FushiFilledButton(
                size: FushiButtonSize.m,
                shape: FushiButtonShape.square,
                onPressed: () {},
                child: const Text('Go'),
              ),
            ),
          ),
        ),
      );
      final FilledButton button = tester.widget<FilledButton>(
        find.byType(FilledButton),
      );
      expect(button.style?.sizeVariant, ButtonSizeVariant.medium);
      expect(button.style?.shapeVariant, ButtonShapeVariant.square);
    });

    testWidgets('FushiToggleButton 本体是官方 toggle（isSelected），选中配色取官方', (
      WidgetTester tester,
    ) async {
      for (final (FushiToggleButtonVariant, Type) v
          in <(FushiToggleButtonVariant, Type)>[
            (FushiToggleButtonVariant.filled, FilledButton),
            (FushiToggleButtonVariant.outlined, OutlinedButton),
            (FushiToggleButtonVariant.elevated, ElevatedButton),
          ]) {
        await tester.pumpWidget(
          MaterialApp(
            theme: _theme(),
            home: Scaffold(
              body: Center(
                child: FushiToggleButton(
                  selected: true,
                  variant: v.$1,
                  onChanged: (_) {},
                  label: const Text('On'),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final ButtonStyleButton button = tester.widget<ButtonStyleButton>(
          find.byType(v.$2),
        );
        expect(button.isSelected, isTrue, reason: '${v.$1}');
        final Material material = tester.widget<Material>(
          find
              .descendant(
                of: find.byType(v.$2),
                matching: find.byType(Material),
              )
              .first,
        );
        final ColorScheme cs = _theme().colorScheme;
        expect(
          material.color,
          v.$1 == FushiToggleButtonVariant.outlined
              ? cs.inverseSurface
              : cs.primary,
          reason: '${v.$1}',
        );
      }
    });
  });

  group('LoadingIndicator 走官方（material_ui 1.14）', () {
    Future<void> pump(
      WidgetTester tester, {
      bool glassDesign = false,
      bool reduceMotion = false,
    }) => tester.pumpWidget(
      MaterialApp(
        theme: _theme(glassDesign: glassDesign),
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: reduceMotion),
          child: const Scaffold(
            body: Center(child: FushiExpressiveLoadingIndicator(size: 40)),
          ),
        ),
      ),
    );

    testWidgets('MD3：官方 LoadingIndicator，外框随 size', (
      WidgetTester tester,
    ) async {
      await pump(tester);
      expect(find.byType(LoadingIndicator), findsOneWidget);
      expect(tester.getSize(find.byType(LoadingIndicator)), const Size(40, 40));
      final TickerMode mode = tester.widget<TickerMode>(
        find
            .ancestor(
              of: find.byType(LoadingIndicator),
              matching: find.byType(TickerMode),
            )
            .first,
      );
      expect(mode.enabled, isTrue);
    });

    testWidgets('减少动态效果：停住官方 ticker', (WidgetTester tester) async {
      await pump(tester, reduceMotion: true);
      final TickerMode mode = tester.widget<TickerMode>(
        find
            .ancestor(
              of: find.byType(LoadingIndicator),
              matching: find.byType(TickerMode),
            )
            .first,
      );
      expect(mode.enabled, isFalse);
    });

    testWidgets('Apple：菊花，不出现官方 M3E 形变指示器', (WidgetTester tester) async {
      await pump(tester, glassDesign: true);
      await tester.pump();
      expect(find.byType(LoadingIndicator), findsNothing);
    });
  });

  group('TextTheme 的官方 emphasized 槽位（material_ui 1.14）', () {
    test('字阶管线填满 15 个 emphasized 槽位，字重取字阶 token', () {
      final TextTheme tt = FushiTypeScale.buildTextTheme(const TextStyle());
      expect(tt.titleMediumEmphasized?.fontWeight, FontWeight.w700);
      expect(tt.titleMediumEmphasized?.fontSize, tt.titleMedium?.fontSize);
      expect(tt.labelSmallEmphasized?.fontWeight, FontWeight.w700);
      expect(tt.displayLargeEmphasized, isNotNull);
      expect(tt.bodySmallEmphasized, isNotNull);
    });

    test('解析到主题基底后 emphasized 与基础角色同基底（inherit 一致）', () {
      final TextTheme resolved = fushiResolveTextTheme(
        FushiTypeScale.buildTextTheme(const TextStyle()),
        scheme: ColorScheme.fromSeed(seedColor: Colors.blue),
      );
      expect(
        resolved.titleMediumEmphasized?.inherit,
        resolved.titleMedium?.inherit,
      );
      expect(
        resolved.titleMediumEmphasized?.color,
        resolved.titleMedium?.color,
      );
      expect(
        resolved.titleMediumEmphasized?.fontWeight,
        isNot(resolved.titleMedium?.fontWeight),
      );
    });

    testWidgets('FushiTypography 读官方槽位', (WidgetTester tester) async {
      late FushiTypography type;
      late TextTheme theme;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildFushiThemeData(
            scheme: ColorScheme.fromSeed(seedColor: Colors.blue),
            textTheme: FushiTypeScale.buildTextTheme(const TextStyle()),
          ),
          home: Builder(
            builder: (BuildContext context) {
              type = FushiTypography.of(context);
              theme = Theme.of(context).textTheme;
              return const SizedBox();
            },
          ),
        ),
      );
      expect(theme.titleSmallEmphasized, isNotNull);
      expect(type.titleSmallEmphasized, theme.titleSmallEmphasized);
    });
  });
}
