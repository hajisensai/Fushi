import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';

/// M3 Expressive 字阶的统一入口（2026-10-05 排版统一为 M3E）：15 个基础角色 +
/// 15 个 Emphasized 变体 + 数字用的等宽数字（tabular figures）。
///
/// ```dart
/// final FushiTypography type = context.fushiType;
/// Text(title, style: type.titleLargeEmphasized);
/// Text('42%', style: type.displaySmallEmphasized.tabular);
/// ```
///
/// - 基础角色就是 `Theme.of(context).textTheme` 的同名槽位（字号 / 行高 / 字距
///   来自 [FushiTypeScale]，Apple 设计系统来自 [FushiAppleTypeScale]），带着
///   用户 UI 字体链与显示语言的 locale / 基线。
/// - Emphasized = 同字号同行高、加重字重（M3E：display / headline / titleLarge /
///   body → Medium，titleMedium / titleSmall / label → Bold；Apple = HIG
///   emphasized，升一档）。Windows / Linux 上 Medium 取整到 Semibold
///   （[fushiPlatformFontWeight]）。
/// - **只管 UI 字体排版**：阅读器正文、漫画 OCR 文字层、歌词、字幕等用户可配
///   字体的内容区各自有字体 / 字号设置，不从这里取。
@immutable
class FushiTypography {
  const FushiTypography._(this.textTheme, {required this.apple});

  /// 由主题字阶构建。[apple] 为 true 时 Emphasized 取 HIG 的加重档。
  factory FushiTypography.fromTextTheme(
    TextTheme textTheme, {
    required bool apple,
  }) => FushiTypography._(textTheme, apple: apple);

  /// 当前主题的字阶（按 TextTheme 身份缓存，主题不变时不重建）。
  static FushiTypography of(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final bool apple = theme.extension<FushiAppleColors>() != null;
    final FushiTypography? cached = _cached;
    if (cached != null &&
        identical(cached.textTheme, theme.textTheme) &&
        cached.apple == apple) {
      return cached;
    }
    return _cached = FushiTypography._(theme.textTheme, apple: apple);
  }

  static FushiTypography? _cached;

  final TextTheme textTheme;
  final bool apple;

  List<FushiTypeSpec> get _specs =>
      apple ? FushiAppleTypeScale.roles : FushiTypeScale.roles;

  TextStyle _role(TextStyle? style) => style ?? const TextStyle();

  /// 官方 `*Emphasized` 槽位（[fushiTextThemeFromRoles] 填、
  /// [fushiResolveTextTheme] 对齐到解析后的基础角色）；不是本仓字阶管线建的
  /// [TextTheme]（测试里的裸 `TextTheme()` 等）槽位为空时，按字阶的 emphasized
  /// 字重从基础角色现算。
  TextStyle _emphasized(TextStyle? official, TextStyle? style, int index) =>
      official ??
      _role(style).copyWith(
        fontWeight: fushiPlatformFontWeight(_specs[index].emphasizedWeight),
      );

  TextStyle get displayLarge => _role(textTheme.displayLarge);
  TextStyle get displayMedium => _role(textTheme.displayMedium);
  TextStyle get displaySmall => _role(textTheme.displaySmall);
  TextStyle get headlineLarge => _role(textTheme.headlineLarge);
  TextStyle get headlineMedium => _role(textTheme.headlineMedium);
  TextStyle get headlineSmall => _role(textTheme.headlineSmall);
  TextStyle get titleLarge => _role(textTheme.titleLarge);
  TextStyle get titleMedium => _role(textTheme.titleMedium);
  TextStyle get titleSmall => _role(textTheme.titleSmall);
  TextStyle get bodyLarge => _role(textTheme.bodyLarge);
  TextStyle get bodyMedium => _role(textTheme.bodyMedium);
  TextStyle get bodySmall => _role(textTheme.bodySmall);
  TextStyle get labelLarge => _role(textTheme.labelLarge);
  TextStyle get labelMedium => _role(textTheme.labelMedium);
  TextStyle get labelSmall => _role(textTheme.labelSmall);

  TextStyle get displayLargeEmphasized =>
      _emphasized(textTheme.displayLargeEmphasized, textTheme.displayLarge, 0);
  TextStyle get displayMediumEmphasized => _emphasized(
    textTheme.displayMediumEmphasized,
    textTheme.displayMedium,
    1,
  );
  TextStyle get displaySmallEmphasized =>
      _emphasized(textTheme.displaySmallEmphasized, textTheme.displaySmall, 2);
  TextStyle get headlineLargeEmphasized => _emphasized(
    textTheme.headlineLargeEmphasized,
    textTheme.headlineLarge,
    3,
  );
  TextStyle get headlineMediumEmphasized => _emphasized(
    textTheme.headlineMediumEmphasized,
    textTheme.headlineMedium,
    4,
  );
  TextStyle get headlineSmallEmphasized => _emphasized(
    textTheme.headlineSmallEmphasized,
    textTheme.headlineSmall,
    5,
  );
  TextStyle get titleLargeEmphasized =>
      _emphasized(textTheme.titleLargeEmphasized, textTheme.titleLarge, 6);
  TextStyle get titleMediumEmphasized =>
      _emphasized(textTheme.titleMediumEmphasized, textTheme.titleMedium, 7);
  TextStyle get titleSmallEmphasized =>
      _emphasized(textTheme.titleSmallEmphasized, textTheme.titleSmall, 8);
  TextStyle get bodyLargeEmphasized =>
      _emphasized(textTheme.bodyLargeEmphasized, textTheme.bodyLarge, 9);
  TextStyle get bodyMediumEmphasized =>
      _emphasized(textTheme.bodyMediumEmphasized, textTheme.bodyMedium, 10);
  TextStyle get bodySmallEmphasized =>
      _emphasized(textTheme.bodySmallEmphasized, textTheme.bodySmall, 11);
  TextStyle get labelLargeEmphasized =>
      _emphasized(textTheme.labelLargeEmphasized, textTheme.labelLarge, 12);
  TextStyle get labelMediumEmphasized =>
      _emphasized(textTheme.labelMediumEmphasized, textTheme.labelMedium, 13);
  TextStyle get labelSmallEmphasized =>
      _emphasized(textTheme.labelSmallEmphasized, textTheme.labelSmall, 14);

  /// 卡片 / 宫格里的条目名（媒体库卡片的库名）：Apple titleMedium emphasized，
  /// M3E titleSmall emphasized。
  TextStyle get cardLabel =>
      apple ? titleMediumEmphasized : titleSmallEmphasized;

  /// 行内摘要的强调字重（版本区画质摘要这类「比正文重一档」的短语）：Apple semibold
  /// （列表行标题口径），M3E medium。
  FontWeight get inlineEmphasisWeight =>
      apple ? FontWeight.w600 : FontWeight.w500;
}

/// `context.fushiType` 简写。
extension FushiTypographyContext on BuildContext {
  FushiTypography get fushiType => FushiTypography.of(this);
}

/// 数字排版。
extension FushiTextStyleFigures on TextStyle {
  /// 等宽数字（OpenType `tnum`）：时间、进度百分比、计数等会逐帧变化的数字用
  /// 它，变化时宽度不跳、列对齐。保留样式已有的其它 font feature（例如 UI 字体
  /// 关掉的 `liga`）。
  TextStyle get tabular {
    final List<FontFeature> features = <FontFeature>[
      for (final FontFeature f in fontFeatures ?? const <FontFeature>[])
        if (f.feature != 'tnum' && f.feature != 'pnum') f,
      const FontFeature.tabularFigures(),
    ];
    return copyWith(fontFeatures: features);
  }
}

/// 等宽字体链（代码 / 提示词模板 / 原始回复这类要按字符对齐的文字）：按平台给系统里一定有的
/// 等宽字体。裸写 `fontFamily: 'monospace'` 只在 Android / Linux 能解析（fontconfig 别名），
/// Windows / Apple 上按名字找不到就退回比例字体。
///
/// - Windows：Consolas（XP 起随系统）→ Cascadia Mono（Win 11 / Terminal）→ Courier New；
/// - macOS / iOS：Menlo → SF Mono → Courier；
/// - Android / Linux / Fuchsia：Roboto Mono（装了才有）→ `monospace` 别名 → DejaVu Sans Mono。
List<String> fushiMonospaceFamilies(TargetPlatform platform) =>
    switch (platform) {
      TargetPlatform.windows => const <String>[
        'Consolas',
        'Cascadia Mono',
        'Courier New',
      ],
      TargetPlatform.macOS ||
      TargetPlatform.iOS => const <String>['Menlo', 'SF Mono', 'Courier'],
      TargetPlatform.android ||
      TargetPlatform.linux ||
      TargetPlatform.fuchsia => const <String>[
        'Roboto Mono',
        'monospace',
        'DejaVu Sans Mono',
      ],
    };

/// 等宽排版（与设计系统无关：只换字体链，字号 / 颜色 / 行高照旧）。
extension FushiTextStyleMonospace on TextStyle {
  /// 换成当前平台的等宽字体链（[fushiMonospaceFamilies]）。原来的 UI 字体与它的回退链接在
  /// 等宽字体之后：等宽字体没有的字（日文 / 中文等）照旧走 UI 字体链，不落到系统随便挑的字体。
  TextStyle get monospace {
    final List<String> mono = fushiMonospaceFamilies(defaultTargetPlatform);
    final String? ui = fontFamily;
    return copyWith(
      fontFamily: mono.first,
      fontFamilyFallback: <String>[
        ...mono.skip(1),
        if (ui != null && !mono.contains(ui)) ui,
        for (final String f in fontFamilyFallback ?? const <String>[])
          if (!mono.contains(f) && f != ui) f,
      ],
    );
  }
}

/// 把应用字阶 [textTheme] 解析成**与 `Theme.of(context).textTheme` 同一基底**的
/// 完整 TextTheme：Typography.material2021 的颜色档（[scheme] 明暗对应 black /
/// white）+ 按 UI 语言取的几何档（CJK = dense，其余 = englishLike），再叠上
/// 应用字阶（字号 / 字重 / 行高 / 字体链）。
///
/// 为什么必须在主题工厂里先解析：ThemeData 工厂与 MaterialApp 的本地化会把
/// textTheme 依次 merge 进 Typography 的颜色档（inherit: true）与几何档
/// （inherit: false），所以 `Theme.of(context).textTheme` 全是 inherit: false；
/// 而工厂里各组件主题（导航栏标签、按钮、滑条气泡……）若直接用**未解析**的
/// 字阶（inherit: true），组件在主题样式与框架默认样式（取自 Theme.of）之间
/// 做 [TextStyle.lerp]、以及切换主题 / 明暗 / 设计系统时 AnimatedTheme 插值，
/// 都会撞上「Failed to interpolate TextStyles with different inherit values」。
/// 解析后的样式是 inherit: false 的完整样式；ThemeData 工厂与本地化对它再做
/// merge 是恒等的（merge 遇 inherit: false 直接返回它），全链路同一基底。
///
/// 幂等：传入已解析的（例如 `Theme.of(context).textTheme`）原样得到它。
TextTheme fushiResolveTextTheme(
  TextTheme textTheme, {
  required ColorScheme scheme,
  TargetPlatform? platform,
}) {
  final Typography typography = Typography.material2021(
    platform: platform ?? defaultTargetPlatform,
    colorScheme: scheme,
  );
  final TextTheme colors = scheme.brightness == Brightness.dark
      ? typography.white
      : typography.black;
  final TextStyle? probe = textTheme.bodyMedium;
  final bool cjk = probe != null && fushiTypeIsCjk(probe);
  final TextTheme geometry = typography.geometryThemeFor(
    cjk ? ScriptCategory.dense : ScriptCategory.englishLike,
  );
  final TextTheme resolved = geometry.merge(colors.merge(textTheme));
  // 官方 `*Emphasized` 槽位：Typography 2021 没有这 15 档，merge 后它们仍是
  // 调用方原样（inherit 与基础角色不一致，切主题时 TextStyle.lerp 会断言）。
  // 以解析后的基础角色为底、只换 emphasized 字重，保证与基础角色同基底。
  TextStyle? emphasized(TextStyle? base, TextStyle? official) =>
      official == null ? null : base?.copyWith(fontWeight: official.fontWeight);
  return resolved.copyWith(
    displayLargeEmphasized: emphasized(
      resolved.displayLarge,
      textTheme.displayLargeEmphasized,
    ),
    displayMediumEmphasized: emphasized(
      resolved.displayMedium,
      textTheme.displayMediumEmphasized,
    ),
    displaySmallEmphasized: emphasized(
      resolved.displaySmall,
      textTheme.displaySmallEmphasized,
    ),
    headlineLargeEmphasized: emphasized(
      resolved.headlineLarge,
      textTheme.headlineLargeEmphasized,
    ),
    headlineMediumEmphasized: emphasized(
      resolved.headlineMedium,
      textTheme.headlineMediumEmphasized,
    ),
    headlineSmallEmphasized: emphasized(
      resolved.headlineSmall,
      textTheme.headlineSmallEmphasized,
    ),
    titleLargeEmphasized: emphasized(
      resolved.titleLarge,
      textTheme.titleLargeEmphasized,
    ),
    titleMediumEmphasized: emphasized(
      resolved.titleMedium,
      textTheme.titleMediumEmphasized,
    ),
    titleSmallEmphasized: emphasized(
      resolved.titleSmall,
      textTheme.titleSmallEmphasized,
    ),
    bodyLargeEmphasized: emphasized(
      resolved.bodyLarge,
      textTheme.bodyLargeEmphasized,
    ),
    bodyMediumEmphasized: emphasized(
      resolved.bodyMedium,
      textTheme.bodyMediumEmphasized,
    ),
    bodySmallEmphasized: emphasized(
      resolved.bodySmall,
      textTheme.bodySmallEmphasized,
    ),
    labelLargeEmphasized: emphasized(
      resolved.labelLarge,
      textTheme.labelLargeEmphasized,
    ),
    labelMediumEmphasized: emphasized(
      resolved.labelMedium,
      textTheme.labelMediumEmphasized,
    ),
    labelSmallEmphasized: emphasized(
      resolved.labelSmall,
      textTheme.labelSmallEmphasized,
    ),
  );
}
