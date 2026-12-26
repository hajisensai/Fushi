/// 复习卡面的外观设置（「Fushi 卡片」模板的可视化定制）与它到卡面的注入形式。
///
/// 外观不改模板正文：全部变成宿主注入的 CSS 变量（`--fushi-srs-*`）与 `.card` 上的宿主类名
/// （`fushi-srs-*`），模板（packages/fushi_anki/templates/fushi_card/）按它们取值，没注入时
/// 用自己的默认值（导出到 Anki 也能看）。注入只走外壳的 `__fushiSrsSetTheme`：换外观不重跑
/// 卡片脚本、不重排卡片（见 srs_card_face.dart）。
///
/// 存储：一个 JSON 偏好 `srs_card_appearance`（按 profile，随 Profile 快照 / 备份走，不是
/// 设备本地键）。字体不在这里：卡面字体是统一字体库的「复习卡片」用途
/// （`FontTarget.srsCard`），导入 / 下载 / 系统字体 / 同步都走字体库。
library;

import 'dart:convert';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/models/cjk_font_families.dart'
    show kWindowsJaContentFontAlias;
import 'package:fushi/src/models/content_font_chain.dart'
    show contentFontFaceCss;
import 'package:fushi/src/reader/custom_font_file_serving.dart'
    show enabledFontFilePaths;

import 'package:fushi/src/reader/font_language_scope.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi/src/srs/kanji_strokes.dart';
import 'package:fushi/src/srs/srs_card_media.dart';
import 'package:fushi/src/srs/srs_card_tokens.dart';
import 'package:fushi/src/srs/srs_card_translation_blur.dart';

/// 卡面配色来源。
enum SrsCardColorSource {
  /// 跟随 app 主题（ColorScheme 原样注入）。
  app('app'),

  /// 自定义强调色：以它为种子生成一套 ColorScheme（明暗跟随 app）。
  custom('custom');

  const SrsCardColorSource(this.wire);

  final String wire;

  static SrsCardColorSource fromWire(Object? wire) => values.firstWhere(
    (SrsCardColorSource v) => v.wire == wire,
    orElse: () => SrsCardColorSource.app,
  );
}

/// 布局密度（间距与内边距的档位）。
enum SrsCardDensity {
  compact('compact'),
  standard('standard'),
  comfortable('comfortable');

  const SrsCardDensity(this.wire);

  final String wire;

  static SrsCardDensity fromWire(Object? wire) => values.firstWhere(
    (SrsCardDensity v) => v.wire == wire,
    orElse: () => SrsCardDensity.standard,
  );
}

/// 文字区块（例句 / 释义）的对齐方式。
enum SrsCardTextAlign {
  /// 模板默认：正面例句居中、背面例句与释义左对齐。
  auto('auto'),

  /// 一律左对齐（从书写方向起点排）。
  start('start'),

  /// 居中。
  center('center');

  const SrsCardTextAlign(this.wire);

  final String wire;

  static SrsCardTextAlign fromWire(Object? wire) => values.firstWhere(
    (SrsCardTextAlign v) => v.wire == wire,
    orElse: () => SrsCardTextAlign.auto,
  );
}

/// [SrsCardAppearance.rubyColor] 的「跟随弱化文字色」哨兵（全透明黑不是可选的注音色）。
const int kSrsCardRubyColorFollow = 0;

/// 卡面外观设置。默认值 = 模板默认外观（不注入任何覆盖时的样子）。
@immutable
class SrsCardAppearance {
  const SrsCardAppearance({
    this.textScale = 1.0,
    this.termScale = 1.0,
    this.lineSpacing = 1.0,
    this.colorSource = SrsCardColorSource.app,
    this.customAccent = 0xFF386A58,
    this.density = SrsCardDensity.standard,
    this.dictUnified = true,
    this.showPicture = true,
    this.showTranslation = true,
    this.blurTranslation = false,
    this.showFrequency = true,
    this.showSource = true,
    this.glossaryExpanded = true,
    this.frontReading = false,
    this.frontFrequency = false,
    this.compactPhone = true,
    this.designSkin = true,
    this.aggregateFrequency = true,
    this.glossaryDictLimit = 0,
    this.sentenceAlign = SrsCardTextAlign.auto,
    this.sentenceIndent = 0,
    this.glossaryAlign = SrsCardTextAlign.auto,
    this.glossaryIndent = 0,
    this.separateFrontSize = false,
    this.frontTextScale = 1.0,
    this.frontTermScale = 1.0,
    this.kanjiStrokeOrder = false,
    this.rubyColor = kSrsCardRubyColorFollow,
  });

  /// [glossaryDictLimit] 的上限（UI 只给 全部 / 前 2 本 / 前 3 本）。
  static const int maxGlossaryDictLimit = 9;

  /// 首行缩进的上限（字数，UI 只给 无 / 1 字 / 2 字）。
  static const int maxIndent = 4;

  /// 字号缩放的取值范围（正文 / 词条 / 行距共用夹取）。
  static const double minTextScale = 0.85;
  static const double maxTextScale = 1.4;
  static const double minTermScale = 0.75;
  static const double maxTermScale = 1.35;
  static const double minLineSpacing = 0.85;
  static const double maxLineSpacing = 1.3;

  /// 正文（例句、释义、读音）字号倍率。
  final double textScale;

  /// 词条（正反面大字）字号倍率。
  final double termScale;

  /// 行距倍率（乘在模板各区块的基准行高上）。
  final double lineSpacing;

  final SrsCardColorSource colorSource;

  /// 卡面是否自己铺底色：只有自定义配色时铺它的 surface（用户选的卡面底色）；跟随 app
  /// 主题时卡面透明，透出复习页背景（路由层的柔光 / 形状 / 图片背景）。原生卡面、WebView
  /// 外壳 html/body、模板的 `.card` 底色与复习页底栏共用这一条判据。
  bool get paintsOwnSurface => colorSource == SrsCardColorSource.custom;

  /// 自定义强调色（ARGB），[colorSource] 为 custom 时生效。
  final int customAccent;

  final SrsCardDensity density;

  /// 统一词典样式（M3E）：把各词典自带的颜色按语义换成卡面配色。
  final bool dictUnified;

  final bool showPicture;
  final bool showTranslation;

  /// 例句翻译默认模糊、点按才显示（只在 [showTranslation] 开时生效）。原生 Fushi 卡片视图与
  /// 模板卡面（宿主类 [kSrsCardBlurTranslationClass] + srs_card_translation_blur.dart 的样式 /
  /// 脚本，只认 Fushi 卡片模板的 `.fc-translation`）同一套规则。
  final bool blurTranslation;
  final bool showFrequency;
  final bool showSource;

  /// 「全部释义」默认展开（关 = 只展开主释义，其余收在「全部释义」里；混合渲染的释义页
  /// 改按查词设置的自动展开行数 / 折叠开关）。默认开（用户 2026-10-28 拍板）。
  final bool glossaryExpanded;

  /// 正面显示读音与音调。
  final bool frontReading;

  /// 正面显示词频序位。
  final bool frontFrequency;

  /// 手机精简背面：窄屏时长主释义收到约半屏（点「展开全文」看全）。关掉 = 主释义
  /// 全文。宽屏不受影响。「全部释义」里的词典两种都是与查词弹窗同形的逐部折叠卡。
  final bool compactPhone;

  /// 其它卡片类型（Anki 导入牌组、Lapis、用户自建）跟随设计系统：开 = 用当前设计系统
  /// （MD3 = M3E 色板与形状令牌，Apple = iOS 系统样式）覆盖模板的外观类样式（底色、边框、
  /// 圆角、文字 / 链接颜色、字体），布局与内容不动；关 = 模板原样渲染、零注入
  /// （见 srs_card_design_skin.dart）。内置 Fushi 卡片本身就按设计系统画，不受它影响。
  ///
  /// 默认开：判定只换中性色（纸底、灰框、黑灰字），承载语义的有彩色原样保留，绝大多数牌组
  /// 开着只会更协调；个别依赖整页配色的牌组可在外观页 / 复习页 ⋯ 里关掉。
  final bool designSkin;

  /// 词频按聚合（调和平均）显示，否则按词典列明细。**不是卡面自己的设置**：跟随查词的
  /// 「词频聚合」（偏好 `harmonic_frequency`，由 `AppModel.srsCardAppearance` 每次读时
  /// 叠上），所以不进 [toJson] / 不从 JSON 读，只参与相等判断（切换后卡面要重建）。
  final bool aggregateFrequency;

  /// 释义只显示前 N 本词典（含主词典；0 = 全部）。对齐 Lapis 的 `{glossary-first-N}`：
  /// 主词典（选中优先）算第一本，其余按「全部释义」里的原顺序补足。**只影响显示**——
  /// 制卡照旧把全部词典写进 Glossary 字段，改设置对已有的卡同样生效，调回「全部」不丢内容。
  final int glossaryDictLimit;

  /// 例句（正面例句、背面例句卡与翻译）的对齐。
  final SrsCardTextAlign sentenceAlign;

  /// 例句首行缩进（字数，0 = 不缩进）。
  final int sentenceIndent;

  /// 释义区的对齐。
  final SrsCardTextAlign glossaryAlign;

  /// 释义每条首行缩进（字数，0 = 不缩进）。
  final int glossaryIndent;

  /// 正面单独设置字号：开 = 正面用 [frontTextScale] / [frontTermScale]，[textScale] /
  /// [termScale] 只管背面；关 = 正反面共用一套（旧行为）。
  final bool separateFrontSize;

  /// 正面正文（例句、提示、读音）字号倍率，[separateFrontSize] 开时生效。
  final double frontTextScale;

  /// 正面词条字号倍率，[separateFrontSize] 开时生效。
  final double frontTermScale;

  /// 背面词条旁画汉字笔顺格（KanjiVG，逐笔动画带序号，复合词依次播，点格重播；拍板台
  /// MrB2IVwbj_）。默认关；开着时数据按需下载一次（`kanji_stroke_library.dart`）。原生卡面
  /// 与模板卡面（宿主类 `fushi-srs-kanji-strokes`）同一个开关；导出到 Anki 的模板改由词条
  /// 区块的 `strokes` 选项打开（模板里没有宿主注入）。
  final bool kanjiStrokeOrder;

  /// 注音（卡片自带的 ruby：词条与例句汉字头顶的读音）颜色，不透明 ARGB；
  /// [kSrsCardRubyColorFollow] = 跟随卡面的弱化文字色（`--fushi-srs-fg-muted`，默认）。
  /// 只改颜色，不碰读音来源。
  final int rubyColor;

  /// 注音颜色是否跟随弱化文字色。
  bool get followsRubyColor => rubyColor == kSrsCardRubyColorFollow;

  /// 正面实际用的正文倍率。
  double get effectiveFrontTextScale =>
      separateFrontSize ? frontTextScale : textScale;

  /// 正面实际用的词条倍率。
  double get effectiveFrontTermScale =>
      separateFrontSize ? frontTermScale : termScale;

  SrsCardAppearance copyWith({
    double? textScale,
    double? termScale,
    double? lineSpacing,
    SrsCardColorSource? colorSource,
    int? customAccent,
    SrsCardDensity? density,
    bool? dictUnified,
    bool? showPicture,
    bool? showTranslation,
    bool? blurTranslation,
    bool? showFrequency,
    bool? showSource,
    bool? glossaryExpanded,
    bool? frontReading,
    bool? frontFrequency,
    bool? compactPhone,
    bool? designSkin,
    bool? aggregateFrequency,
    int? glossaryDictLimit,
    SrsCardTextAlign? sentenceAlign,
    int? sentenceIndent,
    SrsCardTextAlign? glossaryAlign,
    int? glossaryIndent,
    bool? separateFrontSize,
    double? frontTextScale,
    double? frontTermScale,
    bool? kanjiStrokeOrder,
    int? rubyColor,
  }) => SrsCardAppearance(
    textScale: textScale ?? this.textScale,
    termScale: termScale ?? this.termScale,
    lineSpacing: lineSpacing ?? this.lineSpacing,
    colorSource: colorSource ?? this.colorSource,
    customAccent: customAccent ?? this.customAccent,
    density: density ?? this.density,
    dictUnified: dictUnified ?? this.dictUnified,
    showPicture: showPicture ?? this.showPicture,
    showTranslation: showTranslation ?? this.showTranslation,
    blurTranslation: blurTranslation ?? this.blurTranslation,
    showFrequency: showFrequency ?? this.showFrequency,
    showSource: showSource ?? this.showSource,
    glossaryExpanded: glossaryExpanded ?? this.glossaryExpanded,
    frontReading: frontReading ?? this.frontReading,
    frontFrequency: frontFrequency ?? this.frontFrequency,
    compactPhone: compactPhone ?? this.compactPhone,
    designSkin: designSkin ?? this.designSkin,
    aggregateFrequency: aggregateFrequency ?? this.aggregateFrequency,
    glossaryDictLimit: glossaryDictLimit ?? this.glossaryDictLimit,
    sentenceAlign: sentenceAlign ?? this.sentenceAlign,
    sentenceIndent: sentenceIndent ?? this.sentenceIndent,
    glossaryAlign: glossaryAlign ?? this.glossaryAlign,
    glossaryIndent: glossaryIndent ?? this.glossaryIndent,
    separateFrontSize: separateFrontSize ?? this.separateFrontSize,
    frontTextScale: frontTextScale ?? this.frontTextScale,
    frontTermScale: frontTermScale ?? this.frontTermScale,
    kanjiStrokeOrder: kanjiStrokeOrder ?? this.kanjiStrokeOrder,
    rubyColor: rubyColor ?? this.rubyColor,
  );

  static double _num(Object? v, double fallback, double min, double max) =>
      v is num && v.isFinite ? v.toDouble().clamp(min, max) : fallback;

  static bool _bool(Object? v, bool fallback) => v is bool ? v : fallback;

  static int _int(Object? v, int fallback, int max) =>
      v is int && v >= 0 && v <= max ? v : fallback;

  /// 注音颜色：只认「跟随」或不透明 ARGB（半透明 / 越界 / 非整数一律回到跟随）。
  static int _rubyColor(Object? v) =>
      v is int && (v == kSrsCardRubyColorFollow || (v >> 24) == 0xFF)
      ? v
      : kSrsCardRubyColorFollow;

  /// 从偏好 JSON 读；坏值 / 缺项一律按默认值，绝不抛。
  factory SrsCardAppearance.fromJson(Object? json) {
    if (json is! Map) return const SrsCardAppearance();
    const SrsCardAppearance d = SrsCardAppearance();
    final Object? accent = json['customAccent'];
    return SrsCardAppearance(
      textScale: _num(
        json['textScale'],
        d.textScale,
        minTextScale,
        maxTextScale,
      ),
      termScale: _num(
        json['termScale'],
        d.termScale,
        minTermScale,
        maxTermScale,
      ),
      lineSpacing: _num(
        json['lineSpacing'],
        d.lineSpacing,
        minLineSpacing,
        maxLineSpacing,
      ),
      colorSource: SrsCardColorSource.fromWire(json['colorSource']),
      customAccent: accent is int ? accent : d.customAccent,
      density: SrsCardDensity.fromWire(json['density']),
      dictUnified: _bool(json['dictUnified'], d.dictUnified),
      showPicture: _bool(json['showPicture'], d.showPicture),
      showTranslation: _bool(json['showTranslation'], d.showTranslation),
      blurTranslation: _bool(json['blurTranslation'], d.blurTranslation),
      showFrequency: _bool(json['showFrequency'], d.showFrequency),
      showSource: _bool(json['showSource'], d.showSource),
      glossaryExpanded: _bool(json['glossaryExpanded'], d.glossaryExpanded),
      frontReading: _bool(json['frontReading'], d.frontReading),
      frontFrequency: _bool(json['frontFrequency'], d.frontFrequency),
      compactPhone: _bool(json['compactPhone'], d.compactPhone),
      designSkin: _bool(json['designSkin'], d.designSkin),
      glossaryDictLimit: _int(
        json['glossaryDictLimit'],
        d.glossaryDictLimit,
        maxGlossaryDictLimit,
      ),
      sentenceAlign: SrsCardTextAlign.fromWire(json['sentenceAlign']),
      sentenceIndent: _int(json['sentenceIndent'], d.sentenceIndent, maxIndent),
      glossaryAlign: SrsCardTextAlign.fromWire(json['glossaryAlign']),
      glossaryIndent: _int(json['glossaryIndent'], d.glossaryIndent, maxIndent),
      separateFrontSize: _bool(json['separateFrontSize'], d.separateFrontSize),
      frontTextScale: _num(
        json['frontTextScale'],
        d.frontTextScale,
        minTextScale,
        maxTextScale,
      ),
      frontTermScale: _num(
        json['frontTermScale'],
        d.frontTermScale,
        minTermScale,
        maxTermScale,
      ),
      kanjiStrokeOrder: _bool(json['kanjiStrokeOrder'], d.kanjiStrokeOrder),
      rubyColor: _rubyColor(json['rubyColor']),
    );
  }

  /// 从偏好字符串读（空串 / 坏 JSON = 默认值）。
  static SrsCardAppearance decode(String raw) {
    if (raw.isEmpty) return const SrsCardAppearance();
    try {
      return SrsCardAppearance.fromJson(jsonDecode(raw));
    } on FormatException {
      return const SrsCardAppearance();
    }
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'textScale': textScale,
    'termScale': termScale,
    'lineSpacing': lineSpacing,
    'colorSource': colorSource.wire,
    'customAccent': customAccent,
    'density': density.wire,
    'dictUnified': dictUnified,
    'showPicture': showPicture,
    'showTranslation': showTranslation,
    'blurTranslation': blurTranslation,
    'showFrequency': showFrequency,
    'showSource': showSource,
    'glossaryExpanded': glossaryExpanded,
    'frontReading': frontReading,
    'frontFrequency': frontFrequency,
    'compactPhone': compactPhone,
    'designSkin': designSkin,
    'glossaryDictLimit': glossaryDictLimit,
    'sentenceAlign': sentenceAlign.wire,
    'sentenceIndent': sentenceIndent,
    'glossaryAlign': glossaryAlign.wire,
    'glossaryIndent': glossaryIndent,
    'separateFrontSize': separateFrontSize,
    'frontTextScale': frontTextScale,
    'frontTermScale': frontTermScale,
    'kanjiStrokeOrder': kanjiStrokeOrder,
    'rubyColor': rubyColor,
  };

  String encode() => jsonEncode(toJson());

  @override
  bool operator ==(Object other) =>
      other is SrsCardAppearance &&
      encode() == other.encode() &&
      aggregateFrequency == other.aggregateFrequency;

  @override
  int get hashCode => Object.hash(encode(), aggregateFrequency);
}

/// 卡面里由宿主按界面语言注入的标签文字。
@immutable
class SrsCardLabels {
  const SrsCardLabels({
    required this.allDefinitions,
    required this.frequency,
    required this.source,
    this.showMore = 'Show more',
    this.showHint = 'Show hint',
  });

  final String allDefinitions;
  final String frequency;
  final String source;

  /// 窄屏长释义收起后的「展开全文」按钮。
  final String showMore;

  /// 挖空卡上折叠的提示（点一下揭示）。
  final String showHint;
}

// ---------------------------------------------------------------- 注入形式

/// 卡面配色：由 ColorScheme 角色一一映射到 `--fushi-srs-*`（命名对齐模板的令牌表）；
/// 表面三档取当前设计系统的表面色阶（[SrsCardTokens.surface1] 等：MD3 = M3 表面容器、
/// Apple = 分组背景）。
@visibleForTesting
Map<String, Color> srsCardPaletteVars(
  ColorScheme s,
  SrsCardTokens tokens, {
  required bool dark,
}) => <String, Color>{
  '--fushi-srs-bg': s.surface,
  '--fushi-srs-fg': s.onSurface,
  '--fushi-srs-fg-muted': s.onSurfaceVariant,
  '--fushi-srs-accent': s.primary,
  '--fushi-srs-on-accent': s.onPrimary,
  '--fushi-srs-accent-container': s.primaryContainer,
  '--fushi-srs-on-accent-container': s.onPrimaryContainer,
  '--fushi-srs-secondary-container': s.secondaryContainer,
  '--fushi-srs-on-secondary-container': s.onSecondaryContainer,
  '--fushi-srs-surface-container': tokens.surface1(s),
  '--fushi-srs-surface-container-high': tokens.surface2(s),
  '--fushi-srs-surface-container-highest': tokens.surface3(s),
  '--fushi-srs-outline': s.outline,
  '--fushi-srs-outline-variant': s.outlineVariant,
  '--fushi-srs-highlight': s.primary.withValues(alpha: dark ? 0.34 : 0.26),
};

/// 注音实际用的颜色：跟随时 = 卡面弱化文字色（[scheme] 是 [srsCardColorScheme] 的结果，
/// 与 `--fushi-srs-fg-muted` 同一角色），否则是用户选的颜色。原生卡面与模板卡面共用。
Color srsCardRubyColor(SrsCardAppearance a, ColorScheme scheme) =>
    a.followsRubyColor ? scheme.onSurfaceVariant : Color(a.rubyColor);

/// 外观实际用的 ColorScheme：跟随 app 时就是 [appScheme]，自定义强调色时以它为种子生成。
ColorScheme srsCardColorScheme(SrsCardAppearance a, ColorScheme appScheme) =>
    a.colorSource == SrsCardColorSource.custom
    ? ColorScheme.fromSeed(
        seedColor: Color(a.customAccent),
        brightness: appScheme.brightness,
      )
    : appScheme;

/// 颜色 → CSS 值（不透明 `#rrggbb`，否则 `rgba()`）。
String srsCardCssColor(Color c) {
  final int argb = c.toARGB32();
  final int r = (argb >> 16) & 0xFF, g = (argb >> 8) & 0xFF, b = argb & 0xFF;
  final int alpha = (argb >> 24) & 0xFF;
  if (alpha == 0xFF) {
    return '#${(argb & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';
  }
  return 'rgba($r,$g,$b,${(alpha / 255).toStringAsFixed(3)})';
}

/// CSS 字符串字面量（双引号；转义反斜杠、引号与换行）。
String srsCssString(String s) =>
    '"${s.replaceAll(r'\', r'\\').replaceAll('"', r'\"').replaceAll('\n', r'\A ')}"';

String _fmt(double v) =>
    v.toStringAsFixed(3).replaceFirst(RegExp(r'\.?0+$'), '');

/// 模板默认字体链（与 styling.css 里 `--fc-font-*` 的默认值对应；注入用户字体时把它们
/// 接在后面，选的字体缺字时照常回落；Windows 上在系统兜底前优先 Noto Sans，未装 Noto
/// 时日语走全宽假名 Medium 映射别名、中文走正文版全宽黑体）。
const String kSrsCardDefaultFontJa =
    '"Hiragino Sans", "Hiragino Kaku Gothic ProN", '
    '"Noto Sans CJK JP", "Noto Sans JP", '
    '"$kWindowsJaContentFontAlias", "Yu Gothic", "Meiryo", '
    '"Yu Gothic UI", sans-serif';
const String kSrsCardDefaultFontZh =
    '"PingFang SC", "Heiti SC", "Noto Sans CJK SC", "Noto Sans SC", '
    '"Microsoft YaHei", "Microsoft YaHei UI", sans-serif';
const String kSrsCardDefaultFontZhHant =
    '"PingFang TC", "Heiti TC", "Noto Sans CJK TC", "Noto Sans TC", '
    '"Microsoft JhengHei", "Microsoft JhengHei UI", sans-serif';
const String kSrsCardDefaultFontKo =
    '"Apple SD Gothic Neo", "Noto Sans CJK KR", "Noto Sans KR", '
    '"Malgun Gothic", sans-serif';
const String kSrsCardDefaultFontUi =
    'system-ui, -apple-system, "Segoe UI", "Roboto", $kSrsCardDefaultFontJa';

/// 卡面字体文件的 URL 路径前缀（与媒体同源，地址由 `SrsCardOrigin.fontUrl` 拼）。
const String kSrsFontPath = '/fonts/';

/// 拦截到的 URL 是不是卡面字体请求；是则返回解码后的本机路径，否则 null。
String? srsFontPathFromUrl(Uri url) {
  if (url.host != kSrsMediaHost) return null;
  if (url.scheme != 'https' && url.scheme != kSrsMediaScheme) return null;
  if (!url.path.startsWith(kSrsFontPath)) return null;
  final String rest = url.path.substring(kSrsFontPath.length);
  if (rest.isEmpty) return null;
  try {
    return Uri.decodeComponent(rest);
  } on ArgumentError {
    return null;
  }
}

/// 拦截到的 URL 是不是笔顺数据请求；是则返回对应的字，否则 null。
String? srsKanjiVgCharFromUrl(Uri url) {
  if (url.host != kSrsMediaHost) return null;
  if (url.scheme != 'https' && url.scheme != kSrsMediaScheme) return null;
  if (!url.path.startsWith(kKanjiVgUrlPath)) return null;
  return kanjiVgCharOfFileName(url.path.substring(kKanjiVgUrlPath.length));
}

/// 卡面字体链里导入字体文件的路径（规范化；拦截器的白名单）。只认启用的、落在
/// [fontRoot]（字体库目录）内的文件。
Set<String> srsCardFontWhitelist(
  Iterable<Map<String, dynamic>> fonts, {
  required String? fontRoot,
}) {
  if (fontRoot == null) return const <String>{};
  // 启用谓词与其余用途同一份（enabledFontFilePaths）；目录门槛供给时再按 fontRoot 查。
  return <String>{
    for (final String path in enabledFontFilePaths(fonts))
      ?ReaderCustomFontCss.safeFontPath(path, allowedRoots: <String>[fontRoot]),
  };
}

/// 外观 → 注入外壳主题样式里的 CSS（`:root` 变量 + 字体库字体的 @font-face）。
///
/// [fonts] 是字体库里「复习卡片」用途（`FontTarget.srsCard`）的有序字体链
/// （`[{name, path, enabled}]`，与阅读器正文同一机制）：整链排在模板默认的日文 /
/// 中文 / 界面字体链之前，浏览器按字形逐个回落（西文字体放在前面就只作用于拉丁字母）。
/// [fontUrl] 把字体文件路径换成卡面虚拟域 URL；[fontRoot] 之外的文件不出 @font-face。
///
/// [tokens] 是当前设计系统的卡面令牌（[SrsCardTokens]）：表面色阶、圆角、字阶倍率与
/// 间距都从它生成，切换设计系统时卡面跟着变。
String srsCardAppearanceCss({
  required SrsCardAppearance appearance,
  required ColorScheme appScheme,
  required SrsCardTokens tokens,
  required bool dark,
  required SrsCardLabels labels,
  required String Function(String path) fontUrl,
  Iterable<Map<String, dynamic>> fonts = const <Map<String, dynamic>>[],
  String? fontRoot,
  String? kanjiVgBase,
}) {
  final SrsCardAppearance a = appearance;
  // 没有字体目录时只认系统字体（不带路径的条目）：build 在根为空时不做目录校验。
  final Iterable<Map<String, dynamic>> usable = fontRoot == null
      ? fonts.where((Map<String, dynamic> f) => f['path'] == null)
      : fonts;
  ReaderFontCss chainFor(FontChainLanguage language) =>
      ReaderCustomFontCss.build(
        usable,
        allowedDirectories: <String>[?fontRoot],
        fontUrlBuilder: fontUrl,
        language: language,
      );
  // 整链（不看语言范围）：出全部 @font-face，并给界面文字变量用（界面跟显示语言）。
  final ReaderFontCss chain = chainFor(FontChainLanguage.anyContent);
  // 分语言变量各按自己的语言取舍有语言范围的字体：限定给中文的字体不进日文变量。
  String withChain(FontChainLanguage language, String defaults) {
    final String families = language.filters
        ? chainFor(language).fontFamily
        : chain.fontFamily;
    return families.isEmpty ? defaults : '$families, $defaults';
  }

  final StringBuffer vars = StringBuffer(':root{');
  srsCardPaletteVars(
    srsCardColorScheme(a, appScheme),
    tokens,
    dark: dark,
  ).forEach(
    (String name, Color c) => vars.write('$name:${srsCardCssColor(c)};'),
  );
  srsCardShapeVars(
    tokens,
  ).forEach((String name, double px) => vars.write('$name:${_fmt(px)}px;'));
  final String aliasFaces = contentFontFaceCss(platform: defaultTargetPlatform);
  if (chain.fontFamily.isNotEmpty) {
    vars
      ..write(
        '--fushi-srs-font-ja:'
        '${withChain(const FontChainLanguage.content('ja'), kSrsCardDefaultFontJa)};',
      )
      ..write(
        '--fushi-srs-font-zh:'
        '${withChain(const FontChainLanguage.content('zh-Hans'), kSrsCardDefaultFontZh)};',
      )
      ..write(
        '--fushi-srs-font-zh-hant:'
        '${withChain(const FontChainLanguage.content('zh-Hant'), kSrsCardDefaultFontZhHant)};',
      )
      ..write(
        '--fushi-srs-font-ko:'
        '${withChain(const FontChainLanguage.content('ko'), kSrsCardDefaultFontKo)};',
      )
      ..write(
        '--fushi-srs-font-ui:'
        '${withChain(FontChainLanguage.anyContent, kSrsCardDefaultFontUi)};',
      );
  } else if (aliasFaces.isNotEmpty) {
    // Windows 未设自定义卡面字体时覆盖模板里的旧 --fc-font-*：
    // 优先 Noto Sans，未安装时回落全宽假名 Medium 映射别名 / 正文版雅黑与正黑；
    // 非 Windows 保持零注入。
    vars
      ..write('--fushi-srs-font-ja:$kSrsCardDefaultFontJa;')
      ..write('--fushi-srs-font-zh:$kSrsCardDefaultFontZh;')
      ..write('--fushi-srs-font-zh-hant:$kSrsCardDefaultFontZhHant;')
      ..write('--fushi-srs-font-ko:$kSrsCardDefaultFontKo;');
  }
  vars
    ..write(
      '--fushi-srs-text-scale:'
      '${_fmt(a.textScale * tokens.templateTextRatio)};',
    )
    ..write(
      '--fushi-srs-term-scale:'
      '${_fmt(a.termScale * tokens.templateTermRatio)};',
    )
    ..write('--fushi-srs-line-scale:${_fmt(a.lineSpacing)};')
    ..write('--fushi-srs-label-more:${srsCssString(labels.allDefinitions)};')
    ..write('--fushi-srs-label-frequency:${srsCssString(labels.frequency)};')
    ..write('--fushi-srs-label-source:${srsCssString(labels.source)};')
    ..write('--fushi-srs-label-show-more:${srsCssString(labels.showMore)};')
    ..write('--fushi-srs-label-show-hint:${srsCssString(labels.showHint)};');
  if (kanjiVgBase != null) {
    vars.write('--fushi-srs-kanjivg-base:${srsCssString(kanjiVgBase)};');
  }
  vars.write('}');
  // 区块间距 / 内边距按设计系统间距令牌与密度档生成。模板把它们写在 `.card` 与
  // `.card.fushi-srs-density-*` 上（不读宿主变量），这里用更高优先级的选择器覆盖。
  final String spacing =
      ':root .card.card{--fc-gap:${_fmt(tokens.gap(a.density))}px;'
      '--fc-pad:${_fmt(tokens.pad(a.density))}px;}';
  // 卡面底色：模板 `.card{background-color:var(--fc-bg)}` 把卡面铺成 --fushi-srs-bg（=
  // surface）。跟随 app 主题时那是一块与页面背景不同的实色——宽屏释义栏整块发暗、窄屏
  // 释义 WebView 末尾一条白带。这里把 `.card` 的底色清成透明（`--fc-bg` 照旧，表面三档 /
  // color-mix 推色不变）；只压模板那条 `.card`（特异度 0,1,0 → 0,2,0），用户在笔记类型
  // CSS 里用更具体的选择器写的底色仍然生效。
  final String surface = a.paintsOwnSurface
      ? ''
      : '.card.card{background-color:transparent;}';
  // 注音颜色：自定义时才下发（跟随 = 零注入，模板照旧用 --fc-fg-muted）。只管 Fushi 卡片
  // 模板里卡片自带的注音（词条 `.fc-term`、例句 `.fc-sentence`），释义区词典自带的注音
  // 不动。`:root` 前缀把特异度抬到模板 `.fc-term ruby rt`（0,1,2）之上，又低于用户在
  // 笔记类型 CSS 里写的更具体选择器。
  final String ruby = a.followsRubyColor
      ? ''
      : ':root{--fushi-srs-ruby:${srsCardCssColor(Color(a.rubyColor))};}'
            ':root .fc-term rt,:root .fc-sentence rt{color:var(--fushi-srs-ruby);}';
  // 翻译模糊：开着才下发（关 = 零注入）；规则本身也挂在宿主类名下。
  final String blur = a.showTranslation && a.blurTranslation
      ? kSrsCardTranslationBlurCss
      : '';
  final String facePrefix = aliasFaces.isEmpty ? '' : '$aliasFaces\n';
  return '$facePrefix${chain.fontFaces}$vars$spacing$surface$ruby$blur';
}

/// 卡面圆角：模板 `--fc-radius` / `--fc-radius-small` / `--fc-radius-inner` 由当前设计系统的
/// 形状令牌生成（MD3 = M3E 卡 / 小件档，Apple = inset grouped / 内嵌块）。
@visibleForTesting
Map<String, double> srsCardShapeVars(SrsCardTokens tokens) => <String, double>{
  '--fushi-srs-radius': tokens.radius,
  '--fushi-srs-radius-small': tokens.radiusSmall,
  '--fushi-srs-radius-inner': tokens.radiusInner,
};

/// 外观开了汉字笔顺时 `.card` 上的宿主类名（模板笔顺脚本认它）。
const String kSrsCardKanjiStrokesClass = 'fushi-srs-kanji-strokes';

/// 外观 → `.card` 上的宿主类名（空格分隔，不含 `card` 本身与夜间类名）。
String srsCardAppearanceClasses(SrsCardAppearance a) => <String>[
  if (a.frontReading) 'fushi-srs-front-reading',
  if (a.frontFrequency) 'fushi-srs-front-freq',
  if (a.glossaryExpanded) 'fushi-srs-gloss-expanded',
  if (a.dictUnified) 'fushi-srs-dict-unified',
  if (!a.showPicture) 'fushi-srs-hide-picture',
  if (!a.showTranslation) 'fushi-srs-hide-translation',
  if (a.showTranslation && a.blurTranslation) kSrsCardBlurTranslationClass,
  if (!a.showFrequency) 'fushi-srs-hide-frequency',
  if (a.aggregateFrequency) 'fushi-srs-freq-aggregate',
  if (!a.showSource) 'fushi-srs-hide-source',
  if (!a.compactPhone) 'fushi-srs-full-gloss',
  if (a.kanjiStrokeOrder) kSrsCardKanjiStrokesClass,
  if (a.density != SrsCardDensity.standard)
    'fushi-srs-density-${a.density.wire}',
].join(' ');
